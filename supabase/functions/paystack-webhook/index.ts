import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { purchaseDataHubVouchers } from "../_shared/datahub-vouchers.ts";
import { dataHubNetworkKey, hubnetPath, resolveBundleRoute } from "../_shared/bundle-routing.ts";
import { hubnetReference } from "../_shared/hubnet-reference.ts";
import { dataHubOrderReference } from "../_shared/datahub-order-reference.ts";

const response = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

function normalizeDeliveryStatus(value: unknown): "delivered" | "failed" | "processing" | null {
  const status = String(value ?? "").trim().toUpperCase().replace(/[\s-]+/g, "_");
  if (["SUCCESS", "SUCCESSFUL", "DELIVERED", "COMPLETED", "COMPLETE"].includes(status)) return "delivered";
  if (["FAILED", "FAILURE", "CANCELLED", "CANCELED", "REJECTED", "REFUNDED"].includes(status)) return "failed";
  if (["PENDING", "QUEUED", "PROCESSING", "IN_PROGRESS", "ACCEPTED"].includes(status)) return "processing";
  return null;
}

function extractHubnetDeliveryStatus(payload: any): "delivered" | "failed" | "processing" | null {
  const queue = [{ value: payload, allowStatus: false }];
  const seen = new Set<object>();
  while (queue.length) {
    const { value, allowStatus } = queue.shift()!;
    if (!value || typeof value !== "object" || seen.has(value)) continue;
    seen.add(value);
    for (const key of ["delivery_status", "deliveryStatus", "order_status", "orderStatus"]) {
      const status = normalizeDeliveryStatus(value[key]);
      if (status) return status;
    }
    if (allowStatus) {
      const status = normalizeDeliveryStatus(value.status);
      if (status) return status;
    }
    for (const key of ["response", "data", "transaction", "order", "result", "details"]) {
      if (value[key] && typeof value[key] === "object") {
        queue.push({ value: value[key], allowStatus: key !== "response" });
      }
    }
  }
  return null;
}

async function getHubnetOrderStatus(base: string, token: string, reference: string) {
  const url = new URL(`${base}/live/api/context/business/transaction/check-transaction-status`);
  url.searchParams.set("reference", reference);
  const authHeader = /^Bearer\s+/i.test(token) ? token : `Bearer ${token}`;
  const statusResponse = await fetch(url, {
    headers: { token: authHeader, Accept: "application/json" },
    signal: AbortSignal.timeout(10000),
  });
  const payload = await statusResponse.json().catch(() => null);
  const envelope = payload?.response ?? payload;
  const confirmed = envelope?.status === true || envelope?.status === "success" ||
    payload?.status === true || payload?.status === "success";
  return statusResponse.ok && confirmed ? extractHubnetDeliveryStatus(payload) : null;
}

function hubnetExplicitlyRejected(payload: any): boolean {
  const envelope = payload?.response ?? payload;
  const status = String(envelope?.status ?? payload?.status ?? "").trim().toLowerCase();
  return envelope?.status === false || payload?.status === false || envelope?.success === false || payload?.success === false ||
    ["failed", "failure", "rejected", "error"].includes(status);
}

function dataHubExplicitlyRejected(payload: any): boolean {
  const envelope = payload?.response ?? payload;
  const status = String(envelope?.status ?? payload?.status ?? "").trim().toLowerCase();
  return envelope?.success === false || payload?.success === false || envelope?.status === false || payload?.status === false ||
    ["failed", "failure", "rejected", "error"].includes(status);
}

function readSupabaseServiceKey(): string | undefined {
  const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")?.trim();
  if (legacy) return legacy;
  try {
    const values = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}") as Record<string, unknown>;
    if (typeof values.default === "string") return values.default;
    const first = Object.values(values).find((value) => typeof value === "string");
    return typeof first === "string" ? first : undefined;
  } catch { return undefined; }
}

async function validSignature(raw: string, signature: string, secret: string): Promise<boolean> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-512" }, false, ["sign"]);
  const bytes = new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(raw)));
  const expected = [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");
  if (signature.length !== expected.length) return false;
  let difference = 0;
  for (let i = 0; i < expected.length; i++) difference |= signature.charCodeAt(i) ^ expected.charCodeAt(i);
  return difference === 0;
}

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") return response(405, { error: "Method not allowed." });
  const secret = Deno.env.get("PAYSTACK_SECRET_KEY")?.trim();
  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceKey = readSupabaseServiceKey();
  const datahubKey = Deno.env.get("DATAHUB_API_KEY")?.trim();
  const appBase = (Deno.env.get("APP_BASE_URL")?.trim() || "https://cheapdatabundle.com").replace(/\/+$/, "");
  if (!secret || !supabaseUrl || !serviceKey) return response(503, { error: "Paystack webhook service is not configured." });

  const raw = await request.text();
  const signature = request.headers.get("x-paystack-signature") ?? "";
  if (!await validSignature(raw, signature, secret)) return response(401, { error: "Invalid webhook signature." });

  let event: any;
  try { event = JSON.parse(raw); } catch { return response(400, { error: "Invalid JSON." }); }
  const service = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const eventName = String(event?.event ?? "");
  const reference = typeof event?.data?.reference === "string" ? event.data.reference : "";
  if (["refund.processed", "refund.failed", "refund.needs-attention"].includes(eventName)) {
    const data = event?.data;
    const amount = Number(data?.amount);
    if (data?.currency !== "GHS" || !Number.isSafeInteger(amount) || amount <= 0 ||
        typeof data?.transaction_reference !== "string") return response(200, { received: true, ignored: true });
    const { error } = await service.rpc("record_bundle_paystack_refund", {
      p_transaction: data.transaction_reference, p_refund: typeof data.refund_reference === "string" ? data.refund_reference : null,
      p_amount: amount, p_state: eventName.slice("refund.".length),
    });
    if (error) return response(500, { error: "Could not record the refund status." });
    return response(200, { received: true });
  }
  if (["transfer.success", "transfer.failed", "transfer.reversed"].includes(eventName) && reference) {
    const transfer = event.data;
    const status = eventName === "transfer.success" ? "success" : eventName === "transfer.failed" ? "failed" : "reversed";
    const update: Record<string, unknown> = {
      paystack_transfer_status: status,
      paystack_transfer_code: transfer.transfer_code ?? null,
      paystack_error: status === "success" ? null : String(transfer.failures?.message ?? transfer.reason ?? `Paystack transfer ${status}.`).slice(0, 500),
      updated_at: new Date().toISOString(),
    };
    if (status === "success") {
      if (transfer.currency !== "GHS" || !Number.isSafeInteger(transfer.amount)) return response(400, { error: "Transfer amount or currency is invalid." });
      const { data: cashout } = await service.from("agent_cashout_requests")
        .select("id,amount,payout_amount,status").eq("paystack_transfer_reference", reference).maybeSingle();
      if (!cashout || Math.round(Number(cashout.payout_amount ?? cashout.amount) * 100) !== transfer.amount) return response(200, { received: true, ignored: true });
      Object.assign(update, { status: "paid", payout_reference: reference, processed_at: new Date().toISOString() });
    } else {
      if (status === "failed") {
        const { data: current } = await service.from("agent_cashout_requests")
          .select("paystack_transfer_status").eq("paystack_transfer_reference", reference).maybeSingle();
        if (current?.paystack_transfer_status === "success") return response(200, { received: true, ignored: true });
      }
      // A final Paystack failure or reversal releases the agent's reserved
      // profit so it becomes available for a new cashout request.
      Object.assign(update, status === "failed" || status === "reversed"
        ? {
          status: "rejected",
          admin_note: `Paystack transfer ${status}; the reserved profit is available again.`,
          processed_at: new Date().toISOString(),
        }
        : { status: "processing" });
    }
    const { error } = await service.from("agent_cashout_requests").update(update).eq("paystack_transfer_reference", reference);
    if (error) return response(500, { error: "Could not save the agent cashout transfer status." });
    return response(200, { received: true, agentCashoutTransfer: status });
  }
  if (eventName !== "charge.success" || !reference) return response(200, { received: true });

  if (reference.startsWith("AFA-")) {
    const { data: intent, error: intentError } = await service.from("afa_checkout_intents")
      .select("id,charge_amount,status").eq("payment_reference", reference).maybeSingle();
    if (intentError) return response(500, { error: "Could not load the AFA checkout; Paystack may retry." });
    if (!intent) return response(200, { received: true, ignored: true });
    if (intent.status === "paid") return response(200, { received: true, duplicate: true });
    try {
      const verified = await fetch(`https://api.paystack.co/transaction/verify/${encodeURIComponent(reference)}`, {
        headers: { Authorization: `Bearer ${secret}`, Accept: "application/json" }, signal: AbortSignal.timeout(10000),
      });
      const result = await verified.json().catch(() => null);
      const transaction = result?.data;
      if (!verified.ok || result?.status !== true || transaction?.status !== "success" ||
          transaction?.reference !== reference || transaction?.currency !== "GHS" ||
          !Number.isSafeInteger(transaction?.amount) || !Number.isSafeInteger(transaction?.requested_amount) ||
          transaction.amount < transaction.requested_amount ||
          transaction.requested_amount !== Math.round(Number(intent.charge_amount) * 100)) {
        return response(200, { received: true, verified: false });
      }
      const { data, error } = await service.rpc("finalize_paid_afa_checkout", {
        p_reference: reference, p_amount: transaction.requested_amount, p_currency: transaction.currency,
      });
      if (error || data?.success !== true) return response(500, { error: "Verified AFA payment could not be finalized; Paystack may retry." });
      return response(200, { received: true, afaRequest: "submitted", duplicate: data.already_processed === true });
    } catch { return response(500, { error: "Could not verify AFA payment; Paystack may retry." }); }
  }

  if (reference.startsWith("RCHK-")) {
    if (!datahubKey) return response(503, { error: "DataHub voucher delivery is not configured; Paystack may retry this webhook." });
    const { data: checker, error: checkerError } = await service.from("result_checker_orders")
      .select("id,voucher_type,recipient_phone,quantity,total_amount,charge_amount,status,payment_status,refund_status")
      .eq("payment_reference", reference).maybeSingle();
    if (checkerError) return response(500, { error: "Could not load the result checker purchase." });
    if (!checker) return response(200, { received: true, ignored: true });
    if (checker.status !== "pending_payment") return response(200, { received: true, duplicate: true, status: checker.status });
    let verification: any;
    try {
      const verified = await fetch(`https://api.paystack.co/transaction/verify/${encodeURIComponent(reference)}`, {
        headers: { Authorization: `Bearer ${secret}`, Accept: "application/json" }, signal: AbortSignal.timeout(10000),
      });
      verification = await verified.json().catch(() => null);
      const requested = verification?.data?.requested_amount;
      if (!verified.ok || verification?.status !== true || verification?.data?.status !== "success" ||
          verification.data.reference !== reference || verification.data.currency !== "GHS" ||
          !Number.isSafeInteger(verification.data.amount) || !Number.isSafeInteger(requested) ||
          verification.data.amount < requested || requested !== Math.round(Number(checker.charge_amount) * 100)) {
        return response(200, { received: true, verified: false });
      }
    } catch { return response(500, { error: "Could not verify checker payment; Paystack may retry this webhook." }); }
    const { data: claimed, error: claimError } = await service.from("result_checker_orders")
      .update({ payment_status: "successful", status: "processing", updated_at: new Date().toISOString() })
      .eq("id", checker.id).eq("status", "pending_payment").select("id").maybeSingle();
    if (claimError) return response(500, { error: "Could not claim the verified checker payment." });
    if (!claimed) return response(200, { received: true, duplicate: true });
    const origin = appBase;
    const purchased = await purchaseDataHubVouchers(datahubKey, checker.voucher_type, checker.recipient_phone, checker.quantity, origin);
    if (purchased.ok) {
      const { error } = await service.rpc("finish_result_checker_order", { p_order_id: checker.id, p_status: "completed",
        p_vouchers: purchased.result.vouchers, p_transactions: purchased.result.transactions, p_message: purchased.result.message });
      if (error) return response(500, { error: "Voucher purchase succeeded but could not be saved; reconcile the checker order." });
      return response(200, { received: true, resultChecker: "completed" });
    }
    if (purchased.definite) {
      await service.from("result_checker_orders").update({ status: "needs_review", refund_status: "none", provider_message: `${purchased.message} No refund was issued automatically. Administrator review is required.`, updated_at: new Date().toISOString() }).eq("id", checker.id);
      return response(200, { received: true, resultChecker: "needs_review" });
    }
    await service.from("result_checker_orders").update({ status: "needs_review", provider_message: purchased.message, updated_at: new Date().toISOString() }).eq("id", checker.id);
    return response(200, { received: true, resultChecker: "needs_review" });
  }

  const { data: deposit, error: depositError } = await service.from("deposits")
    .select("id,amount,fee_amount,charge_amount,status").eq("provider", "paystack").eq("provider_reference", reference).maybeSingle();
  if (depositError) return response(500, { error: "Could not load the wallet deposit." });
  if (deposit) {
    if (deposit.status === "successful") return response(200, { received: true, duplicate: true });
    if (deposit.status !== "pending") return response(200, { received: true, ignored: true });
    try {
      const verified = await fetch(`https://api.paystack.co/transaction/verify/${encodeURIComponent(reference)}`, {
        headers: { Authorization: `Bearer ${secret}`, Accept: "application/json" },
        signal: AbortSignal.timeout(10000),
      });
      const result = await verified.json().catch(() => null);
      const transaction = result?.data;
      const requestedAmount = transaction?.requested_amount;
      if (!verified.ok || result?.status !== true || transaction?.status !== "success" ||
          transaction?.reference !== reference || transaction?.currency !== "GHS" ||
          !Number.isSafeInteger(transaction?.amount) || !Number.isSafeInteger(requestedAmount) ||
          transaction.amount < requestedAmount || requestedAmount !== Math.round(Number(deposit.charge_amount ?? deposit.amount) * 100)) {
        return response(200, { received: true, verified: false });
      }
      const { error: claimError } = await service.rpc("claim_paystack_wallet_deposit", {
        p_reference: reference, p_amount: requestedAmount, p_currency: transaction.currency,
      });
      if (claimError) return response(500, { error: "Verified wallet payment could not be credited." });
      return response(200, { received: true, walletDeposit: true });
    } catch {
      return response(500, { error: "Could not verify the wallet payment; Paystack may retry this webhook." });
    }
  }

  const { data: existing, error: orderError } = await service.from("orders")
    .select("id,bundle_id,payment_reference,price,fee_amount,charge_amount,payment_status,delivery_status")
    .eq("payment_reference", reference).maybeSingle();
  if (orderError) return response(500, { error: "Could not load the order." });
  if (!existing) return response(200, { received: true });
  if (existing.payment_status === "successful") return response(200, { received: true, duplicate: true });
  const { data: providerSetting, error: providerSettingError } = await service.from("platform_settings")
    .select("value").eq("key", "active_bundle_provider").maybeSingle();
  if (providerSettingError) return response(503, { error: "Could not read the active bundle provider; Paystack may retry this webhook." });
  const fallbackProvider = providerSetting?.value?.provider === "hubnet" ? "hubnet" : "datahub";
  const enabledProviders = { datahub: providerSetting?.value?.enabled?.datahub !== false, hubnet: providerSetting?.value?.enabled?.hubnet !== false };
  const hubnetToken = Deno.env.get("HUBNET_BEARER_TOKEN")?.trim();
  const hubnetBase = (Deno.env.get("HUBNET_API_BASE_URL")?.trim() || "https://hubnet.app").replace(/\/+$/, "");
  const { data: plan } = await service.from("bundles").select("network,category,subcategory,size,delivery_provider,delivery_network_type").eq("id", existing.bundle_id).maybeSingle();
  if (!plan) return response(503, { error: "Could not load the selected bundle routing; Paystack may retry this webhook." });
  const route = resolveBundleRoute(plan, fallbackProvider);
  const activeProvider = route.provider;
  if (!enabledProviders[activeProvider]) return response(503, { error: `${activeProvider === "hubnet" ? "Hubnet" : "DataHub GH"} is disabled; enable it so Paystack can retry delivery.` });
  if (activeProvider === "datahub" && !datahubKey) return response(503, { error: "DataHub delivery is not configured; Paystack may retry this webhook." });
  if (activeProvider === "hubnet" && !hubnetToken) return response(503, { error: "Hubnet delivery is not configured; Paystack may retry this webhook." });
  if (activeProvider === "hubnet") {
    try { const base = new URL(hubnetBase); if (base.protocol !== "https:" || base.hostname !== "hubnet.app" || base.username || base.password) throw new Error(); }
    catch { return response(503, { error: "HUBNET_API_BASE_URL must use the verified Hubnet HTTPS origin." }); }
  }
  let networkKey: string;
  try { networkKey = activeProvider === "datahub" ? dataHubNetworkKey(route.networkType) : hubnetPath(route.networkType); }
  catch (error) { return response(503, { error: error instanceof Error ? error.message : "Invalid provider network mapping." }); }
  let appOrigin: string;
  try {
    const base = new URL(appBase);
    if (base.protocol !== "https:" || base.pathname !== "/" || base.username || base.password || base.search || base.hash) throw new Error();
    appOrigin = base.origin;
  } catch { return response(503, { error: "APP_BASE_URL must be a secure site origin." }); }

  let verification: any;
  let verifiedRequestedAmount = 0;
  try {
    const verified = await fetch(`https://api.paystack.co/transaction/verify/${encodeURIComponent(reference)}`, {
      headers: { Authorization: `Bearer ${secret}`, Accept: "application/json" },
      signal: AbortSignal.timeout(10000),
    });
    verification = await verified.json().catch(() => null);
    const requestedAmount = verification?.data?.requested_amount;
    if (!verified.ok || verification?.status !== true || verification?.data?.status !== "success" ||
        verification.data.reference !== reference || verification.data.currency !== "GHS" ||
        !Number.isSafeInteger(verification.data.amount) || !Number.isSafeInteger(requestedAmount) ||
        verification.data.amount < requestedAmount || requestedAmount !== Math.round(Number(existing.charge_amount ?? existing.price) * 100)) {
      return response(200, { received: true, verified: false });
    }
    verifiedRequestedAmount = requestedAmount;
  } catch {
    return response(500, { error: "Could not verify payment; Paystack may retry this webhook." });
  }

  const { data: claim, error: claimError } = await service.rpc("claim_paid_order", {
    p_reference: reference,
    p_amount: verifiedRequestedAmount,
    p_currency: verification.data.currency,
  });
  if (claimError) return response(500, { error: "Verified payment could not be reconciled." });
  if (!claim?.newly_paid) return response(200, { received: true, duplicate: true });
  const markPaidOrderFailed = async (reason: "ambiguous" | "rejected" | "invalid_plan", providerReference?: unknown, confirmed = false, direct = false) => {
    const deliveryStatus = reason === "ambiguous" ? "unknown" : "failed";
    await service.rpc("record_bundle_provider_result", { p_provider: activeProvider, p_confirmed: confirmed, p_direct_rejection: direct, p_reference: claim.delivery_reference, p_delivery_status: deliveryStatus,
      p_provider_transaction_id: direct ? null : typeof providerReference === "string" && providerReference.trim()
        ? providerReference.trim()
        : activeProvider === "hubnet" ? hubnetReference(claim.delivery_reference) : null });
    console.warn("Paid order provider outcome recorded.", { orderId: claim.order_id, reason, deliveryStatus });
  };
  await service.from("orders").update({ delivery_provider: activeProvider }).eq("id", claim.order_id);
  const size = String(claim.size ?? "").trim().match(/^(\d+(?:\.\d+)?)\s*(GB|MB)$/i);
  if (!networkKey || !size) {
    await markPaidOrderFailed("invalid_plan");
    return response(200, { received: true, delivered: false });
  }
  const capacity = String(Number((Number(size[1]) * (size[2].toUpperCase() === "GB" ? 1 : 0.001)).toFixed(3)));
  const webhook = `${supabaseUrl.replace(/\/+$/, "")}/functions/v1/hubnet-webhook`;
  try {
    let delivery: Response;
    if (activeProvider === "datahub") {
      delivery = await fetch("https://user.datahubgh.com/api/external/data-purchase", {
        method: "POST",
        headers: { "X-API-Key": datahubKey!, "Content-Type": "application/json", Accept: "application/json", Origin: appOrigin, Referer: `${appOrigin}/` },
        body: JSON.stringify({ networkKey, recipient: claim.phone, capacity }),
        signal: AbortSignal.timeout(15000),
      });
    } else {
      const volume = String(Math.round(Number(size[1]) * (size[2].toUpperCase() === "GB" ? 1000 : 1)));
      const endpoint = `${hubnetBase}/live/api/context/business/transaction/${networkKey}`;
      const authHeader = /^Bearer\s+/i.test(hubnetToken!) ? hubnetToken! : `Bearer ${hubnetToken}`;
      delivery = await fetch(endpoint, {
        method: "POST",
        headers: { token: authHeader, "Content-Type": "application/json", Accept: "application/json" },
        body: JSON.stringify({ phone: claim.phone, volume, reference: hubnetReference(claim.delivery_reference), webhook }),
        signal: AbortSignal.timeout(15000),
      });
    }
    const result = await delivery.json().catch(() => null);
    const envelope = activeProvider === "hubnet" ? (result?.response ?? result) : result;
    const resultData = envelope?.data ?? result?.data ?? {};
    const providerReference = activeProvider === "datahub"
      ? dataHubOrderReference(result)
      : resultData.reference ?? resultData.transaction_id ?? resultData.tracking_id ?? resultData.transactionReference;
    const accepted = activeProvider === "hubnet"
      ? (envelope?.status === true || envelope?.status === "success" || result?.success === true || result?.status === "success")
      : result?.success === true;
    const providerStatus = normalizeDeliveryStatus(resultData.status ?? resultData.delivery_status ?? resultData.orderStatus ?? resultData.order_status);
    if ((delivery.ok || [400, 422].includes(delivery.status)) && !accepted && (activeProvider === "hubnet" ? hubnetExplicitlyRejected(result) : dataHubExplicitlyRejected(result))) {
      const reason = String(envelope?.message ?? result?.message ?? result?.error ?? resultData?.message ?? "")
        .replace(/[<>\r\n]+/g, " ").trim().slice(0, 180);
      console.error(`${activeProvider} rejected paid delivery`, { reference: claim.delivery_reference, networkKey, httpStatus: delivery.status, reason });
      const direct = activeProvider === "hubnet" && !providerReference && !providerStatus;
      await markPaidOrderFailed(direct || activeProvider === "datahub" ? "rejected" : "ambiguous", providerReference, direct, direct);
    } else if (delivery.ok && accepted && providerStatus === "failed" && activeProvider === "hubnet") {
      let confirmedStatus: "delivered" | "failed" | "processing" | null = null;
      try {
        confirmedStatus = await getHubnetOrderStatus(hubnetBase, hubnetToken!,
          typeof providerReference === "string" && providerReference.trim()
            ? providerReference.trim() : hubnetReference(claim.delivery_reference));
      } catch { confirmedStatus = null; }
      if (!confirmedStatus) {
        await markPaidOrderFailed("ambiguous", providerReference);
      } else if (confirmedStatus === "failed") {
        await markPaidOrderFailed("rejected", providerReference, true);
      } else {
        await service.rpc("update_live_order_delivery", {
          p_reference: claim.delivery_reference,
          p_delivery_status: confirmedStatus,
          p_provider_transaction_id: typeof providerReference === "string" && providerReference.trim()
            ? providerReference.trim() : hubnetReference(claim.delivery_reference),
        });
      }
    } else if (delivery.ok && accepted && providerStatus === "failed") {
      await markPaidOrderFailed("rejected", providerReference);
    } else if (delivery.ok && accepted && providerReference && providerStatus) {
      await service.rpc("update_live_order_delivery", {
        p_reference: claim.delivery_reference,
        p_delivery_status: providerStatus ?? "processing",
        p_provider_transaction_id: typeof providerReference === "string" ? providerReference : (activeProvider === "hubnet" ? hubnetReference(claim.delivery_reference) : null),
      });
    } else if (delivery.ok && accepted) {
      await markPaidOrderFailed("ambiguous");
    } else if (delivery.status >= 400 && delivery.status < 500) {
      await markPaidOrderFailed("rejected");
    } else {
      console.error("Provider returned an ambiguous paid-delivery response", {
        provider: activeProvider,
        reference: claim.delivery_reference,
        httpStatus: delivery.status,
        accepted,
        hasProviderReference: typeof providerReference === "string",
        hasProviderStatus: providerStatus !== null,
      });
      await markPaidOrderFailed("ambiguous");
    }
  } catch (error) {
    // Ambiguous purchase outcomes require administrator review; no refund is automatic.
    console.error("Provider paid-delivery request failed ambiguously", {
      provider: activeProvider,
      reference: claim.delivery_reference,
      errorName: error instanceof Error ? error.name : "UnknownError",
    });
    await markPaidOrderFailed("ambiguous");
  }
  return response(200, { received: true });
});
