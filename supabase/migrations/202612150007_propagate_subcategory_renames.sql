create or replace function public.propagate_bundle_subcategory_rename()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old_network text;
  v_old_category text;
  v_new_network text;
  v_new_category text;
begin
  if old.name is not distinct from new.name
     and old.category_id is not distinct from new.category_id then
    return new;
  end if;

  select c.network, c.name
    into v_old_network, v_old_category
  from public.bundle_categories c
  where c.id = old.category_id;

  select c.network, c.name
    into v_new_network, v_new_category
  from public.bundle_categories c
  where c.id = new.category_id;

  if v_old_network is not null and v_old_category is not null
     and v_new_network is not null and v_new_category is not null then
    update public.bundles b
    set network = v_new_network,
        category = v_new_category,
        subcategory = new.name
    where b.network = v_old_network
      and b.category = v_old_category
      and (
        lower(trim(coalesce(b.subcategory, ''))) = lower(trim(old.name))
        or (
          nullif(trim(coalesce(b.subcategory, '')), '') is null
          and lower(trim(old.name)) = lower(trim(b.network))
        )
      );
  end if;

  return new;
end;
$$;

drop trigger if exists propagate_bundle_subcategory_rename on public.bundle_subcategories;
create trigger propagate_bundle_subcategory_rename
after update of name, category_id on public.bundle_subcategories
for each row execute function public.propagate_bundle_subcategory_rename();
