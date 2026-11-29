-- Keep common customer, storefront tracking, and Admin order queries fast as
-- paid order history grows. Partial indexes omit demo and unpaid checkouts.
create index if not exists orders_user_paid_recent_idx
  on public.orders (user_id, created_at desc)
  where is_demo = false and payment_status = 'successful';

create index if not exists orders_paid_recent_idx
  on public.orders (created_at desc)
  where is_demo = false and payment_status = 'successful';

create index if not exists orders_phone_paid_recent_idx
  on public.orders (recipient_phone, created_at desc)
  where is_demo = false and payment_status = 'successful';

create index if not exists ledger_order_refunds_recent_idx
  on public.ledger (created_at desc)
  where kind = 'refund' and reference_type = 'order';

create index if not exists ledger_user_order_refunds_recent_idx
  on public.ledger (user_id, created_at desc)
  where kind = 'refund' and reference_type = 'order';

create index if not exists order_refunds_recent_idx
  on public.order_refunds (created_at desc);

create index if not exists audit_order_attribution_recent_idx
  on public.audit_log (entity_id, created_at desc)
  where entity = 'order' and action in ('live_checkout_created', 'wallet_bundle_purchase_created');
