-- Make Admin plan activation changes explicit and verify the target row exists.
create or replace function public.admin_set_afa_plan_active(
  p_plan_id uuid,
  p_is_active boolean
) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_admin() then
    raise exception 'Administrator access required' using errcode = '42501';
  end if;
  if p_plan_id is null or p_is_active is null then
    raise exception 'A plan and active state are required' using errcode = '22023';
  end if;

  update public.afa_plans
  set is_active = p_is_active
  where id = p_plan_id;
  if not found then
    raise exception 'AFA plan not found' using errcode = 'P0002';
  end if;
  return p_is_active;
end;
$$;

revoke all on function public.admin_set_afa_plan_active(uuid, boolean) from public, anon;
grant execute on function public.admin_set_afa_plan_active(uuid, boolean) to authenticated;
