// deno-lint-ignore no-import-prefix -- Supabase Edge Functions use this runtime URL import.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { dataHubOrderReference } from "../_shared/datahub-order-reference.ts";

const headers = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers });

function secret(legacy: string, collection: string): string | undefined {
  const direct = Deno.env.get(legacy)?.trim();
  if (direct) return direct;
  try {
    const values = JSON.parse(Deno.env.get(collection) ?? "{}") as Record<string, unknown>;
    if (typeof values.default === "string") return values.default;
    return Object.values(values).find((value): value is string => typeof value === "string");
  } catch { return undefined; }
}

function matchesCronSecret(supplied: string, expected: string | undefined): boolean {
  if (!expected || supplied.length !== expected.length) return false;
  let difference = 0;
  for (let index = 0; index < expected.length; index++) difference |= supplied.charCodeAt(index) ^ expected.charCodeAt(index);
  return difference === 0;
}

type DeliveryStatus = "delivered" | "failed" | "processing";
function normalizeStatus(value: unknown): DeliveryStatus | null {
  const status = String(value ?? "").trim().toUpperCase().replace(/[^A-Z0-9]+/g, "_").replace(/^_+|_+$/g, "");
  if (["SUCCESS", "SUCCESSFUL", "DELIVERED", "COMPLETED", "COMPLETE", "DONE", "FULFILLED", "SUCCESSFULLY", "SUCCESSFULLY_DELIVERED", "DELIVERED_SUCCESSFULLY", "COMPLETED_SUCCESSFULLY"].includes(status)) return "delivered";
  if (["FAILED", "FAILURE", "CANCELLED", "CANCELED", "REJECTED", "REFUNDED"].includes(status)) return "failed";
  if (["PENDING", "QUEUED", "PROCESSING", "IN_PROGRESS", "ACCEPTED"].includes(status)) return "processing";
  return null;
}

/** Read the order's own status. Ignore the API envelope status, which is often "success" even while delivery is still processing. */
function extractDataHubStatus(payload: unknown): DeliveryStatus | null {
  const queue = [{ value: payload, allowStatus: false, envelope: true }];
  const seen = new Set<object>();
  while (queue.length) {
    const { value, allowStatus, envelope } = queue.shift()!;
    if (!value || typeof value !== "object" || seen.has(value)) continue;
    seen.add(value);
    const record = value as Record<string, unknown>;
    for (const key of ["delivery_status", "deliveryStatus", "order_status", "orderStatus", "state"]) {
      const status = normalizeStatus(record[key]);
      if (status) return status;
    }
    if (allowStatus) {
      const status = normalizeStatus(record.status);
      if (status) return status;
    } else if (envelope) {
      const envelopeStatus = String(record.status ?? "").trim().toUpperCase();
      if (!["SUCCESS", "SUCCESSFUL", "OK", "TRUE"].includes(envelopeStatus)) {
        const status = normalizeStatus(record.status);
        if (status) return status;
      }
    }
    for (const key of ["response", "data", "order", "result", "transaction", "transactions", "details"]) {
      const nested = record[key];
      const allowNestedStatus = key !== "response";
      if (Array.isArray(nested)) {
        for (const item of nested) queue.push({ value: item, allowStatus: allowNestedStatus, envelope: key === "response" });
      } else if (nested && typeof nested === "object") {
        queue.push({ value: nested, allowStatus: allowNestedStatus, envelope: key === "response" });
      }
    }
  }
  return null;
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers });
  if (request.method !== "POST") return json(405, { error: "Method not allowed." });
  const authorization = request.headers.get("Authorization");
  const cronAuthorized = matchesCronSecret(request.headers.get("x-provider-status-sync-secret") ?? "",
    Deno.env.get("PROVIDER_STATUS_SYNC_CRON_SECRET")?.trim());
  if (!cronAuthorized && !authorization?.startsWith("Bearer ")) return json(401, { error: "Sign in to refresh order status." });

  const url = Deno.env.get("SUPABASE_URL");
  const anonKey = secret("SUPABASE_ANON_KEY", "SUPABASE_PUBLISHABLE_KEYS");
  const serviceKey = secret("SUPABASE_SERVICE_ROLE_KEY", "SUPABASE_SECRET_KEYS");
  const dataHubKey = Deno.env.get("DATAHUB_API_KEY")?.trim();
  if (!url || !anonKey || !serviceKey || !dataHubKey) {
    return json(503, { error: "DataHub order status is not configured." });
  }

  const service = createClient(url, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  let profile: { role?: string | null } | null = null;
  let userId: string | null = null;
  if (!cronAuthorized) {
    const auth = createClient(url, anonKey, { global: { headers: { Authorization: authorization! } } });
    const { data: authData, error: authError } = await auth.auth.getUser();
    if (authError || !authData.user) return json(401, { error: "Your session expired. Sign in again." });
    userId = authData.user.id;
    const { data } = await service.from("profiles").select("role").eq("id", authData.user.id).maybeSingle();
    profile = data;
  }
  let query = service.from("orders")
    .select("id,delivery_reference,provider_transaction_id,payment_reference,delivery_status,last_provider_status_checked_at")
    .eq("is_demo", false).eq("payment_status", "successful").eq("delivery_provider", "datahub")
    .in("delivery_status", ["queued", "processing", "unknown"])
    .order("last_provider_status_checked_at", { ascending: true, nullsFirst: true }).limit(40);
  if (!cronAuthorized && profile?.role !== "admin") {
    if (!userId) return json(401, { error: "Your session expired. Sign in again." });
    query = query.or(`user_id.eq.${userId},referred_by_agent_id.eq.${userId}`);
  }
  const { data: orders, error } = await query;
  if (error) return json(500, { error: "Pending DataHub orders could not be loaded." });

  let updated = 0;
  let missingProviderReference = 0;
  let statusUnavailable = 0;
  let lookupErrors = 0;
  let updateErrors = 0;
  const checkedOrderIds = new Set<string>();
  const queue = [...(orders ?? [])];
  const workers = Array.from({ length: Math.min(8, queue.length) }, async () => {
    while (queue.length) {
      const order = queue.shift()!;
      checkedOrderIds.add(order.id);
      if (!order.delivery_reference) {
        statusUnavailable++;
        continue;
      }
      try {
        const providerReference = String(order.provider_transaction_id ?? "").trim();
        if (!providerReference) {
          missingProviderReference++;
          statusUnavailable++;
          console.warn("DataHub status check skipped because the order has no provider reference", {
            orderReference: order.delivery_reference,
          });
          continue;
        }
        const lookup = new URL("https://user.datahubgh.com/api/external/order-status");
        if (/^\d+$/.test(providerReference)) lookup.searchParams.set("orderNumber", providerReference);
        else lookup.searchParams.set("reference", providerReference);
        const response = await fetch(lookup, {
          headers: { "X-API-Key": dataHubKey, Accept: "application/json" },
          signal: AbortSignal.timeout(9000),
        });
        const payload = await response.json().catch(() => null);
        if (!response.ok || payload?.success === false || payload?.status === false) {
          lookupErrors++;
          console.warn("DataHub status lookup was not confirmed", {
            providerReference,
            httpStatus: response.status,
          });
          continue;
        }
        const status = extractDataHubStatus(payload);
        const resolvedReference = dataHubOrderReference(payload) ?? providerReference;
        if (!status) {
          statusUnavailable++;
          console.warn("DataHub returned no recognized delivery status", {
            providerReference,
            httpStatus: response.status,
          });
          continue;
        }
        if (status === order.delivery_status && resolvedReference === providerReference) continue;
        const { error: updateError } = await service.rpc("record_bundle_provider_result", {
        p_provider: "datahub", p_confirmed: true,
          p_reference: order.delivery_reference,
          p_delivery_status: status,
          p_provider_transaction_id: resolvedReference || null,
        });
        if (updateError) {
          updateErrors++;
          console.error("Could not save DataHub status lookup", {
            providerReference,
            error: updateError.message,
          });
          continue;
        }
        updated++;
      } catch (error) {
        lookupErrors++;
        console.error("DataHub status request failed", {
          providerReference: String(order.provider_transaction_id ?? "").trim() || null,
          errorName: error instanceof Error ? error.name : "UnknownError",
        });
      }
    }
  });
  await Promise.all(workers);
  if (checkedOrderIds.size) {
    const { error: checkedAtError } = await service.from("orders")
      .update({ last_provider_status_checked_at: new Date().toISOString() })
      .in("id", [...checkedOrderIds]);
    if (checkedAtError) console.error("Could not save DataHub status-check timestamps", { count: checkedOrderIds.size, error: checkedAtError.message });
  }
  return json(200, {
    success: true,
    checked: orders?.length ?? 0,
    updated,
    missing_provider_reference: missingProviderReference,
    status_unavailable: statusUnavailable,
    lookup_errors: lookupErrors,
    update_errors: updateErrors,
  });
});


