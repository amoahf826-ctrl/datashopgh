-- Hubnet can continue processing an order after an earlier response was
-- incorrectly classified as failed. Let only confirmed Hubnet syncs restore
-- those orders to processing, while retaining refund and delivered guards.
create or replace function public.update_live_order_delivery(
  p_reference text,
  p_delivery_status text,
  p_provider_transaction_id text default null
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_status text;
begin
  if p_delivery_status not in ('processing', 'delivered', 'failed', 'unknown') then
    raise exception 'Invalid delivery status';
  end if;

  select * into v_order
  from public.orders
  where delivery_reference = p_reference
  for update;
  if not found or v_order.payment_status <> 'successful' then
    raise exception 'Paid order not found';
  end if;

  if exists (
      select 1 from public.ledger
      where reference_type = 'order' and reference_id = v_order.id and kind = 'refund'
    ) or exists (
      select 1 from public.order_refunds
      where order_id = v_order.id and status in ('processing', 'completed')
    ) then
    return;
  end if;

  if v_order.delivery_status = 'delivered' and p_delivery_status <> 'delivered' then
    return;
  end if;
  if v_order.delivery_status = 'failed'
    and p_delivery_status in ('processing', 'unknown', 'failed')
    and not (lower(coalesce(v_order.delivery_provider, '')) = 'hubnet' and p_delivery_status = 'processing') then
    return;
  end if;

  v_status := case
    when p_delivery_status = 'delivered' then 'successful'
    when p_delivery_status = 'failed' then 'failed'
    else 'processing'
  end;

  update public.orders
  set delivery_status = p_delivery_status,
      status = v_status,
      provider_transaction_id = coalesce(p_provider_transaction_id, provider_transaction_id),
      delivery_updated_at = now()
  where id = v_order.id;

  insert into public.audit_log(actor_id, action, entity, entity_id, details)
  values (
    null,
    'provider_delivery_' || p_delivery_status,
    'order',
    v_order.id::text,
    jsonb_build_object(
      'delivery_reference', p_reference,
      'provider_transaction_id', p_provider_transaction_id
    )
  );
end;
$$;

revoke all on function public.update_live_order_delivery(text, text, text) from public, anon, authenticated;
grant execute on function public.update_live_order_delivery(text, text, text) to service_role;
