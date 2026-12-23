import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: corsHeaders });

function readEnvKey(legacyName: string, collectionName: string): string | undefined {
  const legacy = Deno.env.get(legacyName)?.trim();
  if (legacy) return legacy;
  try {
    const values = JSON.parse(Deno.env.get(collectionName) ?? "{}") as Record<string, unknown>;
    if (typeof values.default === "string") return values.default;
    const first = Object.values(values).find((value) => typeof value === "string");
    return typeof first === "string" ? first : undefined;
  } catch { return undefined; }
}

Deno.serve(async (request: Request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return json(405, { error: "Method not allowed." });

  const supabaseUrl = Deno.env.get("SUPABASE_URL")?.replace(/\/+$/, "");
  const publicKey = readEnvKey("SUPABASE_ANON_KEY", "SUPABASE_PUBLISHABLE_KEYS");
  const serviceKey = readEnvKey("SUPABASE_SERVICE_ROLE_KEY", "SUPABASE_SECRET_KEYS");
  const paystackSecret = Deno.env.get("PAYSTACK_SECRET_KEY")?.trim();
  const receiptEmail = Deno.env.get("AFA_PAYSTACK_RECEIPT_EMAIL")?.trim().toLowerCase();
  const appBase = (Deno.env.get("APP_BASE_URL")?.trim() || "https://cheapdatabundle.com").replace(/\/+$/, "");
  if (!supabaseUrl || !publicKey || !serviceKey || !paystackSecret?.startsWith("sk_live_")) {
    return json(503, { error: "AFA Paystack checkout is not configured on the server." });
  }
  let appOrigin: string;
  try {
    const base = new URL(appBase);
    if (base.protocol !== "https:" || base.pathname !== "/" || base.username || base.password || base.search || base.hash) throw new Error();
    appOrigin = base.origin;
  } catch { return json(503, { error: "APP_BASE_URL must be a secure site origin." }); }

  if (!receiptEmail || !/^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$/i.test(receiptEmail)) {
    return json(503, { error: "AFA Paystack receipt email is not configured on the server." });
  }

  let body: Record<string, unknown>;
  try { body = await request.json(); } catch { return json(400, { error: "Request body must be JSON." }); }
  const requiredStrings = ["plan_id", "customer_name", "phone", "id_card_number", "registration_location", "date_of_birth", "job", "idempotency_key"];
  if (requiredStrings.some((key) => typeof body[key] !== "string") ||
      !/^[0-9a-f-]{36}$/i.test(String(body.idempotency_key)) ||
      !/^0\d{9}$/.test(String(body.phone)) ||
      (body.agent_referral_code != null && (typeof body.agent_referral_code !== "string" || body.agent_referral_code.length > 80))) {
    return json(400, { error: "Complete the AFA details and enter a valid Ghana phone number." });
  }

  let signedInUser: { id: string } | null = null;
  const authorization = request.headers.get("Authorization");
  if (authorization?.startsWith("Bearer ")) {
    const authClient = createClient(supabaseUrl, publicKey, { global: { headers: { Authorization: authorization } }, auth: { persistSession: false, autoRefreshToken: false } });
    const { data } = await authClient.auth.getUser();
    if (data.user) signedInUser = { id: data.user.id };
  }
  const referralCode = typeof body.agent_referral_code === "string" ? body.agent_referral_code.trim() : "";
  const email = receiptEmail;
  const service = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: liveSales, error: liveSalesError } = await service.from("platform_settings").select("value").eq("key", "storefront_live_sales").maybeSingle();
  if (liveSalesError || liveSales?.value?.enabled !== true) return json(503, { error: "Live Paystack checkout is not enabled yet." });
  const { data: feeSettings, error: feeError } = await service.from("platform_settings").select("value").eq("key", "paystack_fee_recovery").maybeSingle();
  if (feeError) return json(503, { error: "Could not load the Paystack fee settings. Please retry." });
  const feePercent = feeSettings?.value?.enabled === true ? Number(feeSettings.value.rate_percent) : 0;
  if (!Number.isFinite(feePercent) || feePercent < 0 || feePercent > 10) return json(503, { error: "The Paystack fee settings are invalid." });

  const callbackUrl = typeof body.callback_url === "string" ? body.callback_url : undefined;
  const reference = `AFA-${crypto.randomUUID().replaceAll("-", "")}`;
  const { data: intent, error: createError } = await service.rpc("create_afa_checkout_intent", {
    p_payment_reference: reference,
    p_idempotency_key: body.idempotency_key,
    p_plan_id: body.plan_id,
    p_customer_email: email,
    p_customer_name: body.customer_name,
    p_phone: body.phone,
    p_id_card_number: body.id_card_number,
    p_registration_location: body.registration_location,
    p_date_of_birth: body.date_of_birth,
    p_job: body.job,
    p_agent_referral_code: referralCode || null,
    p_user_id: referralCode ? null : (signedInUser?.id ?? null),
    p_fee_percent: feePercent,
  });
  if (createError || !intent) {
    console.error("afa-checkout: intent creation failed", { code: createError?.code ?? null });
    return json(400, { error: "Could not prepare AFA checkout. Please retry. No payment was taken." });
  }
  if (intent.status === "paid") return json(409, { error: "This AFA request has already been paid." });
  if (intent.checkout_url) return json(200, { success: true, authorization_url: intent.checkout_url, reference: intent.payment_reference, amount: Number(intent.amount), charge_amount: Number(intent.charge_amount), currency: "GHS" });

  const chargeCents = Math.round(Number(intent.charge_amount) * 100);
  if (!Number.isSafeInteger(chargeCents) || chargeCents < 100 || chargeCents > 1000000) return json(400, { error: "AFA price is outside Paystack's supported checkout limit." });
  let callback: URL;
  try {
    callback = callbackUrl == null ? new URL(appOrigin) : new URL(callbackUrl);
    if (callback.protocol !== "https:" || callback.origin !== appOrigin || callback.username || callback.password || callback.href.length > 1000) throw new Error();
    callback.hash = "";
  } catch { return json(400, { error: "AFA callback URL must point to the storefront." }); }
  callback.searchParams.set("afa_payment", "complete");
  callback.searchParams.set("reference", String(intent.payment_reference));
  try {
    const initialized = await fetch("https://api.paystack.co/transaction/initialize", {
      method: "POST",
      headers: { Authorization: `Bearer ${paystackSecret}`, "Content-Type": "application/json", Accept: "application/json" },
      body: JSON.stringify({
        email, amount: chargeCents, currency: "GHS", reference: intent.payment_reference,
        callback_url: callback.toString(),
        metadata: { type: "afa_request", checkout_intent_id: intent.id, plan_id: body.plan_id,
          amount: Number(intent.amount), fee_amount: Number(intent.fee_amount), charge_amount: Number(intent.charge_amount),
          ...(intent.referred_by_agent_id ? { referred_by_agent_id: intent.referred_by_agent_id } : {}) },
      }),
      signal: AbortSignal.timeout(20000),
    });
    const result = await initialized.json().catch(() => null);
    if (!initialized.ok || result?.status !== true || typeof result?.data?.authorization_url !== "string") {
      console.error("afa-checkout: Paystack initialization rejected", { httpStatus: initialized.status, accepted: result?.status === true });
      return json(502, { error: "Paystack could not start checkout. No payment was taken." });
    }
    const { error: saveError } = await service.rpc("save_afa_checkout_url", { p_intent_id: intent.id, p_url: result.data.authorization_url });
    if (saveError) {
      console.error("afa-checkout: checkout URL save failed", { code: saveError.code ?? null });
      return json(502, { error: "Checkout started but could not be saved. Contact support before trying again." });
    }
    return json(200, { success: true, authorization_url: result.data.authorization_url, reference: intent.payment_reference,
      amount: Number(intent.amount), charge_amount: Number(intent.charge_amount), currency: "GHS" });
  } catch (error) {
    console.error("afa-checkout: Paystack request failed", { name: error instanceof Error ? error.name : "UnknownError" });
    return json(502, { error: "Could not reach Paystack. No payment was taken." });
  }
});
