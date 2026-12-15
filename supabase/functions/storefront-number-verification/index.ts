import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { verifyConfiguredNumber } from "../_shared/numberVerification.ts";
import { authenticateAgentPartnerKey } from "../_shared/agent-partner-auth.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-agent-api-key",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json",
};
const json = (status: number, body: Record<string, unknown>) =>
  new Response(JSON.stringify(body), { status, headers: corsHeaders });
function readKey(legacyName: string, collectionName: string): string | undefined {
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

  let stage = "environment";
  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = readKey("SUPABASE_ANON_KEY", "SUPABASE_PUBLISHABLE_KEYS");
    const serviceKey = readKey("SUPABASE_SERVICE_ROLE_KEY", "SUPABASE_SECRET_KEYS");
    if (!supabaseUrl || !anonKey || !serviceKey) return json(503, { error: "Number verification is not configured." });
    // The dedicated DataPlug publishable key is an accepted caller credential.
    // It is separate from the service-role key, which is only used server-side.
    const dataplugPublishableKey = Deno.env.get("DATAPLUG_NUMBER_VERIFICATION_API_KEY")?.trim();
    const suppliedApiKey = request.headers.get("apikey")?.trim() ?? "";
    const suppliedAgentKey = request.headers.get("x-agent-api-key")?.trim() ?? "";

    stage = "request body";
    let body: { phone?: unknown; agent_referral_code?: unknown };
    try { body = await request.json(); } catch { return json(400, { error: "Request body must be JSON." }); }
    stage = "database client";
    const service = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
    let partnerAgentId: string | null = null;
    if (suppliedAgentKey) {
      stage = "Agent API authentication";
      const authentication = await authenticateAgentPartnerKey(service, suppliedAgentKey);
      if ("error" in authentication) return json(authentication.status, { error: authentication.error });
      partnerAgentId = authentication.agentId;
    } else if (suppliedApiKey !== anonKey && (!dataplugPublishableKey || suppliedApiKey !== dataplugPublishableKey)) {
      return json(401, { error: "Invalid request." });
    }

    if (partnerAgentId && body.agent_referral_code != null) {
      return json(400, { error: "Do not send agent_referral_code when using an Agent API key; the key identifies your Agent account." });
    }
    const referralCode = typeof body.agent_referral_code === "string" ? body.agent_referral_code.trim().toUpperCase() : "";
    if (typeof body.phone !== "string" || !/^0\d{9}$/.test(body.phone) ||
        referralCode.length > 80) {
      return json(400, { error: "Enter a valid 10-digit Ghanaian phone number." });
    }

    if (partnerAgentId) {
      stage = "Agent account lookup";
      const { data: agent, error: agentError } = await service.from("agent_accounts")
        .select("referral_code").eq("user_id", partnerAgentId).eq("is_active", true).maybeSingle();
      if (agentError) return json(503, { error: "Could not verify this Agent account." });
      if (!agent?.referral_code) return json(403, { error: "This Agent account is not active." });
    } else if (referralCode) {
      stage = "storefront account lookup";
      const { data: agent, error: agentError } = await service.from("agent_accounts")
        .select("user_id").eq("is_active", true).eq("referral_code", referralCode).maybeSingle();
      if (agentError) return json(503, { error: "Could not verify this agent storefront." });
      if (!agent) return json(403, { error: "This agent storefront is not active." });
    }

    stage = "rate limit";
    const ip = request.headers.get("cf-connecting-ip") ?? request.headers.get("x-real-ip") ??
      request.headers.get("x-forwarded-for")?.split(",")[0]?.trim() ?? "unknown";
    const rateScope = partnerAgentId ? `agent:${partnerAgentId}` : `${ip}|${referralCode || "main-store"}`;
    const hash = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(rateScope));
    const rateKey = `number-verification:${Array.from(new Uint8Array(hash)).map(value => value.toString(16).padStart(2, "0")).join("")}`;
    const { data: allowed, error: rateError } = await service.rpc("consume_public_number_verification_rate_limit", {
      p_rate_key: rateKey, p_limit: 10,
    });
    if (rateError) return json(503, { error: "Number verification is temporarily unavailable." });
    if (allowed !== true) return json(429, { error: "Too many number checks. Please wait a few minutes and try again." });

    stage = "provider verification";
    const result = await verifyConfiguredNumber(service, body.phone);
    if ("error" in result) return json(502, { error: result.error });
    if (result.status === "not_required") return json(200, { success: true, phone: body.phone, status: result.status });
    return json(200, { success: true, ...(!partnerAgentId ? { provider: result.provider } : {}), phone: body.phone, status: result.status });
  } catch (error) {
    console.error("Storefront number verification failed unexpectedly", {
      stage,
      errorName: error instanceof Error ? error.name : "UnknownError",
    });
    return json(503, { error: "Number verification is temporarily unavailable. No payment was started." });
  }
});
