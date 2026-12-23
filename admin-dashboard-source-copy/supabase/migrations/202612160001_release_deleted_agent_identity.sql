-- Remove deleted agents from account pickers and release their sign-up identity.
-- Financial rows stay linked to the old UUID for reconciliation.
create or replace function public.admin_remove_agent_account(p_user_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_email text;
begin
  if not public.is_admin() then
    raise exception 'Administrator access required' using errcode='42501';
  end if;
  if not exists (
    select 1 from public.agent_accounts a
    join public.profiles p on p.id=a.user_id
    where a.user_id=p_user_id and a.deleted_at is null and p.role='customer'
  ) then
    raise exception 'Active customer agent account not found';
  end if;

  select email into v_email from public.profiles where id=p_user_id;
  update public.agent_accounts set
    is_active=false, deleted_at=coalesce(deleted_at,now()), updated_at=now(),
    username='', business_name='', phone='', referral_code='',
    store_name='', store_logo_url='', api_access_enabled=false,
    cashout_momo_phone=null, cashout_momo_network=null
  where user_id=p_user_id and deleted_at is null;

  -- Scrub the public profile while preserving its UUID for financial foreign keys.
  update public.profiles set email=null, full_name='', phone='' where id=p_user_id;

  -- Free the original email/phone for a new auth.users row. Invalidate credentials
  -- on the removed identity; historical ledger/order rows remain untouched.
  update auth.users set
    email='deleted+'||p_user_id::text||'@account.invalid',
    phone=null,
    raw_user_meta_data='{}'::jsonb,
    encrypted_password=crypt(gen_random_uuid()::text,gen_salt('bf')),
    banned_until='infinity'::timestamptz,
    updated_at=now()
  where id=p_user_id;
  return true;
end;
$$;
revoke all on function public.admin_remove_agent_account(uuid) from public,anon;
grant execute on function public.admin_remove_agent_account(uuid) to authenticated;
