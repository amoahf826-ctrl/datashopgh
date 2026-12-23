import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { defaultNetworkType, dataHubNetworkKey } from "../_shared/bundle-routing.ts";
import { dataHubOrderReference } from "../_shared/datahub-order-reference.ts";

function secret(legacy: string, collection: string): string | undefined {
  const direct = Deno.env.get(legacy)?.trim();
  if (direct) return direct;
  try {
    const values = JSON.parse(Deno.env.get(collection) ?? "{}") as Record<string, unknown>;
    return typeof values.default === "string" ? values.default :
      Object.values(values).find((v): v is string => typeof v === "string");
  } catch { return undefined; }
}
function authorized(actual: string, expected?: string): boolean {
  if (!expected || actual.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < expected.length; i++) diff |= actual.charCodeAt(i) ^ expected.charCodeAt(i);
  return diff === 0;
}
export function deliveryState(value: unknown): "delivered" | "failed" | "processing" | null {
  const s = String(value ?? "").trim().toUpperCase().replace(/[\s-]+/g, "_");
  if (["DELIVERED","SUCCESS","SUCCESSFUL","COMPLETED","COMPLETE","FULFILLED"].includes(s)) return "delivered";
  if (["FAILED","FAILURE","REJECTED","CANCELLED","CANCELED","REFUNDED"].includes(s)) return "failed";
  if (["PENDING","QUEUED","PROCESSING","IN_PROGRESS","ACCEPTED"].includes(s)) return "processing";
  return null;
}
const reply = (status: number, body: unknown) => new Response(JSON.stringify(body), {
  status, headers: { "Content-Type": "application/json" },
});

Deno.serve(async (request) => {
  if (request.method !== "POST") return reply(405, { error: "Use POST." });
  if (!authorized(request.headers.get("x-provider-status-sync-secret") ?? "", Deno.env.get("PROVIDER_STATUS_SYNC_CRON_SECRET")?.trim()))
    return reply(401, { error: "Unauthorized." });
  const url = Deno.env.get("SUPABASE_URL");
  const key = secret("SUPABASE_SERVICE_ROLE_KEY", "SUPABASE_SECRET_KEYS");
  const datahub = Deno.env.get("DATAHUB_API_KEY")?.trim();
  const paystack = Deno.env.get("PAYSTACK_SECRET_KEY")?.trim();
  const origin = (Deno.env.get("APP_BASE_URL")?.trim() || "https://cheapdatabundle.com").replace(/\/+$/, "");
  try {
    const parsed = new URL(origin);
    if (parsed.protocol !== "https:" || parsed.origin !== origin) throw new Error();
  } catch { return reply(503, { error: "Invalid site origin." }); }
  if (!url || !key || !datahub || !paystack) return reply(503, { error: "Recovery is not configured." });
  const db = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: setting, error: settingError } = await db.from("platform_settings").select("value")
    .eq("key", "active_bundle_provider").maybeSingle();
  if (settingError) return reply(503, { error: "Provider settings unavailable." });
  let handled = 0;
  for (let i = 0; i < 10; i++) {
    const { data: job, error } = await db.rpc("claim_bundle_recovery");
    if (error) return reply(500, { error: "Recovery claim failed.", handled });
    if (!job) break;
    if (job.skip) continue;
    const mark = async (stage: string, note: string) => {
      const { error } = await db.rpc("mark_bundle_recovery", { p_order_id: job.order_id, p_stage: stage, p_note: note });
      if (error) throw new Error("Recovery state could not be saved.");
    };
    if (job.action === "verify") {
      if (setting?.value?.enabled?.datahub === false) {
        await mark("review", "DataHub is disabled. No fallback submitted.");
        continue;
      }
      if (!job.direct_rejection) {
        const token = Deno.env.get("HUBNET_BEARER_TOKEN")?.trim();
        const base = (Deno.env.get("HUBNET_API_BASE_URL")?.trim() || "https://hubnet.app").replace(/\/+$/, "");
        let state: ReturnType<typeof deliveryState> = null;
        try {
          const parsed = new URL(base);
          if (!token || parsed.protocol !== "https:" || parsed.hostname !== "hubnet.app" || parsed.username || parsed.password) throw new Error();
          const lookup = new URL(base + "/live/api/context/business/transaction/check-transaction-status");
          lookup.searchParams.set("reference", job.hubnet_reference || String(job.reference).slice(0, 12));
          const result = await fetch(lookup, { headers: { token: /^Bearer\s+/i.test(token) ? token : "Bearer " + token, Accept: "application/json" }, signal: AbortSignal.timeout(10000) });
          const payload = await result.json().catch(() => null);
          const envelope = payload?.response ?? payload;
          if (result.ok && (envelope?.status === true || envelope?.status === "success" || payload?.status === true || payload?.status === "success")) {
            const data = envelope?.data ?? payload?.data ?? {};
            state = deliveryState(data.delivery_status ?? data.order_status ?? data.orderStatus ?? data.status);
          }
        } catch { /* An uncertain lookup never permits a second purchase. */ }
        if (state !== "failed") {
          if (state === "processing" || state === "delivered") {
            await db.rpc("record_bundle_provider_result", { p_reference: job.reference, p_provider: "hubnet",
              p_delivery_status: state, p_confirmed: false });
            await mark("done", "Hubnet is no longer failed.");
          } else {
            await mark("queued", "Hubnet status could not be confirmed again.");
          }
          continue;
        }
      }
      const size = String(job.size ?? "").trim().match(/^(\d+(?:\.\d+)?)\s*(GB|MB)$/i);
      let networkKey: string;
      try {
        if (!size || Number(size[1]) <= 0 || !["mtn", "telecel", "at"].includes(String(job.network).toLowerCase())) throw new Error();
        networkKey = dataHubNetworkKey(defaultNetworkType("datahub", job.network, job.category ?? "", job.subcategory ?? "", job.size ?? ""));
      } catch {
        await mark("review", "Plan cannot be mapped to DataHub. No fallback submitted.");
        continue;
      }
      const { data: started, error: startError } = await db.rpc("start_bundle_fallback", { p_order_id: job.order_id });
      if (startError || !started) {
        await mark("review", "Order changed before fallback could start.");
        continue;
      }
      try {
        const capacity = String(Number((Number(size![1]) * (size![2].toUpperCase() === "GB" ? 1 : 0.001)).toFixed(3)));
        const response = await fetch("https://user.datahubgh.com/api/external/data-purchase", {
          method: "POST", headers: { "X-API-Key": datahub, "Content-Type": "application/json", Accept: "application/json", Origin: origin, Referer: origin + "/" },
          body: JSON.stringify({ networkKey, recipient: job.phone, capacity }), signal: AbortSignal.timeout(15000),
        });
        const payload = await response.json().catch(() => null);
        const reference = dataHubOrderReference(payload);
        const data = payload?.data ?? payload?.response?.data ?? {};
        const status = deliveryState(data.delivery_status ?? data.order_status ?? data.orderStatus ?? data.status);
        const rejected = !reference && !status && payload?.success === false && (response.ok || [400,422].includes(response.status));
        const confirmedFailure = response.ok && !!reference && status === "failed" || rejected;
        if (confirmedFailure) {
          const { error } = await db.rpc("record_bundle_provider_result", {
            p_reference: job.reference, p_provider: "datahub", p_delivery_status: "failed",
            p_provider_transaction_id: reference, p_confirmed: true,
          });
          if (error) throw new Error("Failure recording failed.");
        } else if (response.ok && payload?.success === true && reference) {
          const { error } = await db.rpc("record_bundle_provider_result", {
            p_reference: job.reference, p_provider: "datahub", p_delivery_status: status ?? "processing",
            p_provider_transaction_id: reference, p_confirmed: false,
          });
          if (error) throw new Error("Status recording failed.");
          await mark("waiting", "DataHub accepted fallback.");
        } else {
          await mark("review", "DataHub submission outcome uncertain. Reconcile before retrying.");
        }
      } catch {
        await mark("review", "DataHub submission outcome uncertain. Reconcile before retrying.");
      }
    } else if (job.action === "refund") {
      const { data: refund, error } = await db.rpc("reserve_bundle_recovery_refund", { p_order_id: job.order_id });
      if (error || !refund) {
        await mark("review", "Refund reservation requires review.");
        continue;
      }
      if (refund.method === "paystack") {
        try {
          const response = await fetch("https://api.paystack.co/refund", {
            method: "POST", headers: { Authorization: "Bearer " + paystack, "Content-Type": "application/json" },
            body: JSON.stringify({ transaction: refund.payment_reference, amount: Math.round(Number(refund.amount) * 100),
              currency: "GHS", reference: refund.refund_reference, customer_note: "Refund for undelivered data bundle." }),
            signal: AbortSignal.timeout(20000),
          });
          const result = await response.json().catch(() => null);
          const status = String(result?.data?.status ?? "").toLowerCase();
          const completed = response.ok && result?.status === true && ["processed","success","successful","completed"].includes(status);
          if (completed) {
            const { error } = await db.rpc("record_bundle_paystack_refund", {
              p_transaction: refund.payment_reference, p_refund: refund.refund_reference,
              p_amount: Math.round(Number(refund.amount) * 100), p_state: "processed",
            });
            if (error) throw new Error("Refund status could not be saved.");
          } else await db.from("order_refunds").update({
            provider_message: response.ok && result?.status === true
              ? "Paystack accepted refund (" + (status || "pending") + ")."
              : "Paystack refund not confirmed; reconcile before retrying.",
            updated_at: new Date().toISOString(),
          }).eq("order_id", job.order_id).eq("status", "processing");
        } catch {
          await db.from("order_refunds").update({ provider_message: "Paystack refund outcome uncertain; reconcile before retrying." }).eq("order_id", job.order_id);
        }
      }
    }
    handled++;
  }
  return reply(200, { handled });
});
