export async function authenticateAgentPartnerKey(
  service: any,
  suppliedKey: string,
): Promise<{ agentId: string } | { error: string; status: number }> {
  const apiKey = suppliedKey.trim();
  if (!/^cdb_live_[0-9a-f]{64}$/i.test(apiKey)) {
    return { error: "A valid Agent API key is required.", status: 401 };
  }
  const keyHash = Array.from(
    new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(apiKey))),
  ).map((byte) => byte.toString(16).padStart(2, "0")).join("");
  const { data: keyRow, error: keyError } = await service.from("agent_partner_api_keys")
    .select("id,agent_id").eq("key_hash", keyHash).is("revoked_at", null).maybeSingle();
  if (keyError) return { error: "Could not validate the Agent API key right now.", status: 503 };
  if (!keyRow) return { error: "Invalid or revoked Agent API key.", status: 401 };
  const { data: account, error: accountError } = await service.from("agent_accounts")
    .select("user_id,is_active,deleted_at").eq("user_id", keyRow.agent_id).maybeSingle();
  if (accountError) return { error: "Could not validate the Agent account right now.", status: 503 };
  if (!account?.is_active || account.deleted_at) return { error: "This Agent account is inactive.", status: 403 };
  await service.from("agent_partner_api_keys").update({ last_used_at: new Date().toISOString() }).eq("id", keyRow.id);
  return { agentId: keyRow.agent_id };
}
