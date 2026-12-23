-- Admin managed Agent wallet prices. General prices are the default for every
-- Agent; an account-specific price takes precedence. Catalogue prices remain
-- the fallback when neither value is set.
create table if not exists public.agent_general_bundle_prices (
  bundle_id text primary key references public.bundles(id) on delete cascade,
  default_price numeric(10,2) not null check (default_price >= 0),
  updated_by uuid references auth.users(id),
  updated_at timestamptz not null default now()
);

create table if not exists public.agent_bundle_prices (
  agent_id uuid not null references public.agent_accounts(user_id) on delete cascade,
  bundle_id text not null references public.bundles(id) on delete cascade,
  price numeric(10,2) not null check (price >= 0),
  updated_by uuid references auth.users(id),
  updated_at timestamptz not null default now(),
  primary key (agent_id, bundle_id)
);

alter table public.agent_general_bundle_prices enable row level security;
alter table public.agent_bundle_prices enable row level security;
revoke all on public.agent_general_bundle_prices, public.agent_bundle_prices from public, anon, authenticated;
grant select on public.agent_general_bundle_prices, public.agent_bundle_prices to service_role;

create or replace function public.admin_save_agent_general_bundle_prices(p_prices jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare v_admin uuid := auth.uid(); v_item jsonb; v_bundle text; v_price numeric;
begin
  if v_admin is null or not exists(select 1 from public.profiles where id=v_admin and role='admin') then
    raise exception 'Admin access required';
  end if;
  if jsonb_typeof(p_prices) <> 'array' then raise exception 'Price list must be an array'; end if;
  for v_item in select value from jsonb_array_elements(p_prices) loop
    v_bundle := nullif(trim(v_item->>'bundle_id'),'');
    if v_bundle is null or not exists(select 1 from public.bundles where id=v_bundle) then
      raise exception 'Unknown data plan';
    end if;
    if nullif(trim(v_item->>'price'),'') is null then
      delete from public.agent_general_bundle_prices where bundle_id=v_bundle;
    else
      begin v_price := (v_item->>'price')::numeric;
      exception when others then raise exception 'Enter a valid Agent price'; end;
      if v_price < 0 or v_price > 100000 then raise exception 'Agent price is outside the allowed range'; end if;
      insert into public.agent_general_bundle_prices(bundle_id,default_price,updated_by,updated_at)
      values(v_bundle,v_price,v_admin,now())
      on conflict(bundle_id) do update set default_price=excluded.default_price,updated_by=v_admin,updated_at=now();
    end if;
  end loop;
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
  values(v_admin,'save_agent_general_bundle_prices','agent_general_bundle_prices','global',jsonb_build_object('updated_at',now()));
end;
$$;
revoke all on function public.admin_save_agent_general_bundle_prices(jsonb) from public, anon;
grant execute on function public.admin_save_agent_general_bundle_prices(jsonb) to authenticated;

create or replace function public.admin_get_agent_general_bundle_prices()
returns table(bundle_id text, default_price numeric(10,2)) language sql stable security definer set search_path = '' as $$
  select price.bundle_id,price.default_price
  from public.agent_general_bundle_prices price
  where auth.uid() is not null and exists(select 1 from public.profiles where id=auth.uid() and role='admin')
$$;
revoke all on function public.admin_get_agent_general_bundle_prices() from public, anon;
grant execute on function public.admin_get_agent_general_bundle_prices() to authenticated;

create or replace function public.admin_get_agent_bundle_prices(p_agent_id uuid)
returns table(bundle_id text, price numeric(10,2)) language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists(select 1 from public.profiles where id=auth.uid() and role='admin') then
    raise exception 'Admin access required';
  end if;
  if not exists(select 1 from public.agent_accounts where user_id=p_agent_id and is_active and deleted_at is null) then
    raise exception 'Active Agent not found';
  end if;
  return query select p.bundle_id,p.price from public.agent_bundle_prices p where p.agent_id=p_agent_id;
end;
$$;

create or replace function public.admin_save_agent_bundle_prices(p_agent_id uuid,p_prices jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare v_admin uuid := auth.uid(); v_item jsonb; v_bundle text; v_price numeric;
begin
  if v_admin is null or not exists(select 1 from public.profiles where id=v_admin and role='admin') then
    raise exception 'Admin access required';
  end if;
  if not exists(select 1 from public.agent_accounts where user_id=p_agent_id and is_active and deleted_at is null) then
    raise exception 'Active Agent not found';
  end if;
  if jsonb_typeof(p_prices) <> 'array' then raise exception 'Price list must be an array'; end if;
  for v_item in select value from jsonb_array_elements(p_prices) loop
    v_bundle := nullif(trim(v_item->>'bundle_id'),'');
    if v_bundle is null or not exists(select 1 from public.bundles where id=v_bundle) then raise exception 'Unknown data plan'; end if;
    if nullif(trim(v_item->>'price'),'') is null then
      delete from public.agent_bundle_prices where agent_id=p_agent_id and bundle_id=v_bundle;
    else
      begin v_price := (v_item->>'price')::numeric;
      exception when others then raise exception 'Enter a valid individual Agent price'; end;
      if v_price < 0 or v_price > 100000 then raise exception 'Agent price is outside the allowed range'; end if;
      insert into public.agent_bundle_prices(agent_id,bundle_id,price,updated_by,updated_at)
      values(p_agent_id,v_bundle,v_price,v_admin,now())
      on conflict(agent_id,bundle_id) do update set price=excluded.price,updated_by=v_admin,updated_at=now();
    end if;
  end loop;
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
  values(v_admin,'save_agent_bundle_prices','agent_accounts',p_agent_id::text,jsonb_build_object('updated_at',now()));
end;
$$;
revoke all on function public.admin_get_agent_bundle_prices(uuid) from public, anon;
revoke all on function public.admin_save_agent_bundle_prices(uuid,jsonb) from public, anon;
grant execute on function public.admin_get_agent_bundle_prices(uuid) to authenticated;
grant execute on function public.admin_save_agent_bundle_prices(uuid,jsonb) to authenticated;

create or replace function public.get_my_agent_bundle_prices()
returns table(bundle_id text, override_price numeric(10,2)) language sql stable security definer set search_path = '' as $$
  select b.id,coalesce(personal.price,individual_super.override_price,shared.default_price)::numeric(10,2)
  from public.agent_accounts a
  join public.bundles b on b.is_active and not b.is_demo
  left join public.agent_bundle_prices personal on personal.agent_id=a.user_id and personal.bundle_id=b.id
  left join public.super_agent_bundle_prices individual_super on individual_super.super_agent_id=a.user_id and individual_super.bundle_id=b.id
  left join public.agent_general_bundle_prices shared on shared.bundle_id=b.id
  where a.user_id=auth.uid() and a.is_active and a.deleted_at is null
    and (personal.price is not null or individual_super.override_price is not null or shared.default_price is not null)
$$;
revoke all on function public.get_my_agent_bundle_prices() from public, anon;
grant execute on function public.get_my_agent_bundle_prices() to authenticated;

create or replace function public.create_wallet_bundle_order(
  p_user_id uuid,p_bundle_id text,p_recipient_phone text,p_idempotency_key uuid,
  p_payment_reference text,p_delivery_reference text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_bundle public.bundles%rowtype; v_price numeric(10,2); v_personal numeric(10,2); v_super_personal numeric(10,2); v_general numeric(10,2); v_legacy_general numeric(10,2); v_balance numeric(12,2);
begin
  if p_user_id is null or p_idempotency_key is null then raise exception 'Account and request key are required'; end if;
  if p_recipient_phone !~ '^0[0-9]{9}$' then raise exception 'Enter a valid 10 digit Ghanaian phone number'; end if;
  if p_payment_reference !~ '^WALLET-[A-Fa-f0-9]{32}$' or p_delivery_reference !~ '^DS[A-Fa-f0-9]{23}$' then raise exception 'Invalid wallet order reference'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text||':'||p_idempotency_key::text,0));
  select * into v_order from public.orders where user_id=p_user_id and idempotency_key=p_idempotency_key for update;
  if found then
    if coalesce(v_order.payment_reference,'') not like 'WALLET-%' then raise exception 'This request key has already been used for another payment method'; end if;
    select balance into v_balance from public.wallets where user_id=p_user_id;
    return jsonb_build_object('created',false,'order_id',v_order.id,'price',v_order.price,'order_status',v_order.status,'delivery_status',v_order.delivery_status,'wallet_balance',coalesce(v_balance,0));
  end if;
  select * into v_bundle from public.bundles where id=p_bundle_id and is_active and not is_demo and exists(select 1 from public.networks n where n.id=network and n.is_active);
  if not found then raise exception 'This live bundle is not available'; end if;
  v_price:=v_bundle.price;
  select price into v_personal from public.agent_bundle_prices where agent_id=p_user_id and bundle_id=p_bundle_id;
  select default_price into v_general from public.agent_general_bundle_prices where bundle_id=p_bundle_id;
  if exists(select 1 from public.agent_accounts where user_id=p_user_id and agent_type='super_agent' and is_active and deleted_at is null) then
    select override_price into v_super_personal from public.super_agent_bundle_prices where super_agent_id=p_user_id and bundle_id=p_bundle_id;
    select default_price into v_legacy_general from public.super_agent_general_prices where price_type='bundle' and item_key=p_bundle_id;
  end if;
  v_price:=coalesce(v_personal,v_super_personal,v_general,v_legacy_general,v_price);
  insert into public.wallets(user_id,balance) values(p_user_id,0) on conflict(user_id) do nothing;
  select balance into v_balance from public.wallets where user_id=p_user_id for update;
  if v_balance is null then raise exception 'Wallet account was not found'; end if;
  if v_balance<v_price then raise exception 'Insufficient wallet balance. Add funds and try again'; end if;
  update public.wallets set balance=balance-v_price,updated_at=now() where user_id=p_user_id returning balance into v_balance;
  insert into public.orders(user_id,bundle_id,recipient_phone,price,status,is_demo,idempotency_key,payment_reference,delivery_reference,payment_status,delivery_status,payment_verified_at,delivery_updated_at)
    values(p_user_id,p_bundle_id,p_recipient_phone,v_price,'processing',false,p_idempotency_key,p_payment_reference,p_delivery_reference,'successful','queued',now(),now()) returning * into v_order;
  insert into public.ledger(user_id,kind,amount,reference_type,reference_id,idempotency_key) values(p_user_id,'purchase',-v_price,'order',v_order.id,'wallet-order:'||v_order.id::text);
  insert into public.audit_log(actor_id,action,entity,entity_id,details) values(p_user_id,'wallet_bundle_purchase_created','order',v_order.id::text,jsonb_build_object('bundle_id',p_bundle_id,'price',v_price,'recipient_phone',p_recipient_phone,'agent_individual_price',v_personal is not null or v_super_personal is not null,'agent_general_price',v_general is not null));
  return jsonb_build_object('created',true,'order_id',v_order.id,'price',v_order.price,'order_status',v_order.status,'delivery_status',v_order.delivery_status,'wallet_balance',v_balance,'network',v_bundle.network,'size',v_bundle.size,'delivery_reference',v_order.delivery_reference);
end;
$$;
revoke all on function public.create_wallet_bundle_order(uuid,text,text,uuid,text,text) from public,anon,authenticated;
grant execute on function public.create_wallet_bundle_order(uuid,text,text,uuid,text,text) to service_role;
