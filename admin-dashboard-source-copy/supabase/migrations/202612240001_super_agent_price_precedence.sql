-- Prefer an individual Super Agent override to the shared Agent price.
create or replace function public.get_my_agent_bundle_prices()
returns table(bundle_id text, override_price numeric(10,2))
language sql stable security definer set search_path = '' as $$
  select b.id,
    case when a.agent_type='super_agent'
      then coalesce(personal.price,individual_super.override_price,shared.default_price)
      else coalesce(personal.price,shared.default_price,individual_super.override_price)
    end::numeric(10,2)
  from public.agent_accounts a
  join public.bundles b on b.is_active and not b.is_demo
    and exists(select 1 from public.networks n where n.id=b.network and n.is_active)
  left join public.agent_bundle_prices personal
    on personal.agent_id=a.user_id and personal.bundle_id=b.id
  left join public.agent_general_bundle_prices shared on shared.bundle_id=b.id
  left join public.super_agent_bundle_prices individual_super
    on individual_super.super_agent_id=a.user_id and individual_super.bundle_id=b.id
  where a.user_id=auth.uid() and a.is_active and a.deleted_at is null
    and (personal.price is not null or shared.default_price is not null or individual_super.override_price is not null)
$$;
revoke all on function public.get_my_agent_bundle_prices() from public,anon;
grant execute on function public.get_my_agent_bundle_prices() to authenticated;
