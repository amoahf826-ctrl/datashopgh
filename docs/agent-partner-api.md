# CheapDataBundle Agent API

This API lets an active Agent or Super Agent connect their own website to CheapDataBundle. The API key is scoped to the account that created it. It does not expose the upstream provider credentials.

Keep the API key on your server. Do not put it in browser code, mobile apps, or public repositories. Revoke it from the Agent API page if it is exposed.

## Authentication

Send this header with every request:

```http
x-agent-api-key: YOUR_AGENT_API_KEY
Accept: application/json
Content-Type: application/json
```

Requests return JSON. Use Ghana phone numbers in local format: `0` followed by nine digits, for example `0241234567`.

## Data bundle orders

Use the `wallet-bundle-purchase` endpoint shown on your Agent API page.

List active plans:

```http
GET ENDPOINT?action=plans
```

Place an order using a plan `id` from the plans response:

```http
POST ENDPOINT
Content-Type: application/json
x-agent-api-key: YOUR_AGENT_API_KEY

{
  "bundle_id": "PLAN_ID",
  "recipient_phone": "0241234567",
  "idempotency_key": "UUID"
}
```

Use a new UUID for each new order. Reuse the same key only when retrying that same request. Orders debit the Agent wallet.

Check an order by its order ID, delivery reference, or provider transaction ID:

```http
GET ENDPOINT?action=status&reference=ORDER_REFERENCE
```

## Number verification

Endpoint:

```text
SUPABASE_URL/functions/v1/storefront-number-verification
```

Request:

```http
POST SUPABASE_URL/functions/v1/storefront-number-verification
Content-Type: application/json
x-agent-api-key: YOUR_AGENT_API_KEY

{
  "phone": "0241234567"
}
```

Example response:

```json
{
  "success": true,
  "phone": "0241234567",
  "status": "verified"
}
```

The status can be `verified`, `unverified`, `queued`, or `invalid`. The currently configured verification service checks MTN eligibility. This request does not create an order or use wallet funds. Checks are rate limited per Agent account; wait before retrying after HTTP `429`.

## BECE and WASSCE vouchers

Endpoint:

```text
SUPABASE_URL/functions/v1/result-checker-api
```

List products and Agent wallet prices:

```http
POST SUPABASE_URL/functions/v1/result-checker-api
Content-Type: application/json
x-agent-api-key: YOUR_AGENT_API_KEY

{
  "action": "catalog"
}
```

Buy vouchers using the Agent wallet. Quantity must be from 1 to 100:

```http
POST SUPABASE_URL/functions/v1/result-checker-api
Content-Type: application/json
x-agent-api-key: YOUR_AGENT_API_KEY

{
  "action": "wallet_purchase",
  "voucher_type": "WASSCE",
  "recipient_phone": "0241234567",
  "quantity": 1,
  "idempotency_key": "UUID"
}
```

Use a new UUID for each new purchase. Reuse the same key to safely retry that exact request. Reusing it with different purchase details is rejected. Successful responses include the order ID and voucher serial/PIN; treat those values as private customer data.

An HTTP `202` with `needs_review` means the provider result could not be confirmed. Do not create a new request to retry it. Check the order in the Agent dashboard and contact support first. A definite failure returns HTTP `400` and the wallet charge is returned automatically.

## Common errors

- `400`: invalid request, unavailable product, or insufficient voucher wallet funds.
- `401`: missing, invalid, or revoked Agent API key.
- `403`: Agent account is inactive.
- `404`: requested bundle order reference was not found for this account.
- `422`: the phone did not pass number verification; no bundle order wallet debit is made.
- `429`: number verification rate limit reached; wait before trying again.
- `5xx`: temporary service or configuration problem.

The Agent API page in the dashboard contains the live endpoint base URL and the current interactive guide.
