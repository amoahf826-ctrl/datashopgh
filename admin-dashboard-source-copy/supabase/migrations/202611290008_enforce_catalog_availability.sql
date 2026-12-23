-- Admin toggles return a checked result instead of allowing RLS to silently
-- turn an update into a successful no-op.
create or replace function public.admin_set_catalog_availability(
  p_kind text,
  p_id text,
  p_is_active boolean
) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_rows integer;
begin
  if not public.is_admin() then
    raise exception 'Administrator access required' using errcode = '42501';
  end if;
  if p_id is null or p_is_active is null then
    raise exception 'A catalog item and active state are required' using errcode = '22023';
  end if;

  case p_kind
    when 'bundle' then
      update public.bundles set is_active=p_is_active where id=p_id;
    when 'network' then
      update public.networks set is_active=p_is_active where id=p_id;
    when 'category' then
      update public.bundle_categories set is_active=p_is_active where id=p_id::uuid;
    when 'subcategory' then
      update public.bundle_subcategories set is_active=p_is_active where id=p_id::uuid;
    else
      raise exception 'Unsupported catalog item type' using errcode = '22023';
  end case;
  get diagnostics v_rows = row_count;
  if v_rows = 0 then
    raise exception 'Catalog item not found' using errcode = 'P0002';
  end if;
  return p_is_active;
end;
$$;

revoke all on function public.admin_set_catalog_availability(text,text,boolean) from public, anon;
grant execute on function public.admin_set_catalog_availability(text,text,boolean) to authenticated;

-- Recheck the full availability chain when an order is inserted. This blocks
-- stale pages and direct requests when a network, category, or subcategory is off.
create or replace function public.reject_orders_for_inactive_bundle_category()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if not exists (
    select 1
    from public.bundles b
    join public.networks n on n.id=b.network and n.is_active
    join public.bundle_categories c on c.network=b.network and c.name=b.category and c.is_active
    left join public.bundle_subcategories sc
      on sc.category_id=c.id and sc.name=b.subcategory
    where b.id=new.bundle_id
      and b.is_active
      and (
        nullif(trim(coalesce(b.subcategory,'')), '') is null
        or sc.is_active is true
      )
  ) then
    raise exception 'This data plan is not currently available';
  end if;
  return new;
end;
$$;
