-- Bundles without an explicit subcategory belong to the network-named default
-- subcategory when one exists. This keeps a paused default group from leaking
-- its unassigned plans into public or Agent purchase flows.
create or replace function public.reject_orders_for_inactive_bundle_category()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if not exists (
    select 1
    from public.bundles b
    join public.networks n on n.id=b.network and n.is_active
    join public.bundle_categories c on c.network=b.network and c.name=b.category and c.is_active
    where b.id=new.bundle_id
      and b.is_active
      and case
        when nullif(trim(coalesce(b.subcategory,'')), '') is not null then exists (
          select 1 from public.bundle_subcategories sc
          where sc.category_id=c.id
            and lower(trim(sc.name))=lower(trim(b.subcategory))
            and sc.is_active
        )
        else exists (
          select 1 from public.bundle_subcategories sc
          where sc.category_id=c.id
            and lower(trim(sc.name))=lower(trim(b.network))
            and sc.is_active
        )
      end
  ) then
    raise exception 'This data plan is not currently available';
  end if;
  return new;
end;
$$;
