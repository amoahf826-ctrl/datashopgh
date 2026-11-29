-- Allow signed-in administrators to read refund activity in the Admin panel.
-- Refund writes and Paystack operations remain restricted to service_role.
create or replace function public.can_admin_read_order_refunds()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles
    where id = (select auth.uid())
      and role in ('admin', 'super_admin')
  );
$$;

revoke all on function public.can_admin_read_order_refunds() from public, anon;
grant execute on function public.can_admin_read_order_refunds() to authenticated;

grant select on public.order_refunds to authenticated;
drop policy if exists "Admins read order refund activity" on public.order_refunds;
create policy "Admins read order refund activity"
  on public.order_refunds
  for select
  to authenticated
  using ((select public.can_admin_read_order_refunds()));
