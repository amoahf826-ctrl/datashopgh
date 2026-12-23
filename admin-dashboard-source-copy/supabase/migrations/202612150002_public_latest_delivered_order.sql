-- Public storefront social proof: expose only non-identifying details from
-- the most recently delivered, paid, live bundle order.
create or replace function public.get_latest_public_delivered_order()
returns table(network text, bundle text, delivery_status text, created_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select b.network, b.size, o.delivery_status, o.created_at
  from public.orders o
  join public.bundles b on b.id = o.bundle_id
  where o.is_demo = false
    and o.payment_status = 'successful'
    and o.delivery_status = 'delivered'
    and o.status = 'successful'
  order by o.delivery_updated_at desc nulls last, o.created_at desc
  limit 1;
$$;

revoke all on function public.get_latest_public_delivered_order() from public, anon, authenticated;
grant execute on function public.get_latest_public_delivered_order() to anon, authenticated;
