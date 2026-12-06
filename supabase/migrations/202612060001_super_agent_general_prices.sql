-- Shared Super Agent prices are fallbacks; per-account overrides always win.
create table if not exists public.super_agent_general_prices (
  price_type text not null check (price_type in ('bundle','afa','result_checker')),
  item_key text not null,
  default_price numeric(10,2) not null check (default_price >= 0),
  updated_by uuid not null references auth.users(id),
  updated_at timestamptz not null default now(),
  primary key (price_type,item_key)
);
alter table public.super_agent_general_prices enable row level security;
revoke all on public.super_agent_general_prices from public,anon,authenticated;
grant select on public.super_agent_general_prices to authenticated;
create policy "Admins read general Super Agent prices" on public.super_agent_general_prices
  for select to authenticated using (public.is_admin());

create or replace function public.admin_save_super_agent_general_prices(
  p_bundle_prices jsonb,p_afa_prices jsonb,p_checker_prices jsonb
) returns void language plpgsql security definer set search_path = '' as $$
declare v_admin uuid:=auth.uid(); v_item jsonb; v_key text; v_price numeric(10,2); v_group jsonb; v_type text; v_count integer;
begin
  if v_admin is null or not public.is_admin() then raise exception 'Administrator access required' using errcode='42501'; end if;
  for v_group,v_type in select * from (values (coalesce(p_bundle_prices,'[]'::jsonb),'bundle'),(coalesce(p_afa_prices,'[]'::jsonb),'afa'),(coalesce(p_checker_prices,'[]'::jsonb),'result_checker')) x(payload,kind) loop
    if jsonb_typeof(v_group)<>'array' or jsonb_array_length(v_group)>2000 then raise exception 'Invalid % price list',v_type; end if;
    for v_item in select value from jsonb_array_elements(v_group) loop
      v_key:=trim(coalesce(v_item->>'id',v_item->>'bundle_id',v_item->>'plan_id',v_item->>'voucher_type',''));
      if v_type='result_checker' then v_key:=upper(v_key); end if;
      if v_key='' then raise exception 'A % price item is missing its ID',v_type; end if;
      if nullif(trim(coalesce(v_item->>'price','')),'') is null then
        delete from public.super_agent_general_prices where price_type=v_type and item_key=v_key;
        continue;
      end if;
      begin v_price:=(v_item->>'price')::numeric; exception when others then raise exception 'Enter a valid % price',v_type; end;
      if v_price<0 or v_price>10000 or (v_type='result_checker' and v_price=0) then raise exception 'Invalid % price for %',v_type,v_key; end if;
      if v_type='bundle' and not exists(select 1 from public.bundles where id=v_key) then raise exception 'Unknown bundle: %',v_key; end if;
      if v_type='afa' and not exists(select 1 from public.afa_plans where id=v_key::uuid) then raise exception 'Unknown AFA plan: %',v_key; end if;
      if v_type='result_checker' and v_key not in ('BECE','WASSCE') then raise exception 'Unknown result checker type: %',v_key; end if;
      insert into public.super_agent_general_prices(price_type,item_key,default_price,updated_by,updated_at)
        values(v_type,v_key,v_price,v_admin,now()) on conflict(price_type,item_key) do update
        set default_price=excluded.default_price,updated_by=excluded.updated_by,updated_at=excluded.updated_at;
    end loop;
  end loop;
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
    values(v_admin,'save_super_agent_general_prices','super_agent_general_prices','global',jsonb_build_object(
      'bundles',jsonb_array_length(coalesce(p_bundle_prices,'[]'::jsonb)),
      'afa',jsonb_array_length(coalesce(p_afa_prices,'[]'::jsonb)),
      'result_checkers',jsonb_array_length(coalesce(p_checker_prices,'[]'::jsonb))));
end;
$$;
revoke all on function public.admin_save_super_agent_general_prices(jsonb,jsonb,jsonb) from public,anon;
grant execute on function public.admin_save_super_agent_general_prices(jsonb,jsonb,jsonb) to authenticated;

create or replace function public.get_my_super_agent_bundle_prices()
returns table(bundle_id text,override_price numeric(10,2)) language sql stable security definer set search_path = '' as $$
  select b.id,coalesce(personal.override_price,shared.default_price)::numeric(10,2)
  from public.agent_accounts a join public.bundles b on b.is_active and not b.is_demo
  left join public.super_agent_bundle_prices personal on personal.super_agent_id=a.user_id and personal.bundle_id=b.id
  left join public.super_agent_general_prices shared on shared.price_type='bundle' and shared.item_key=b.id
  where a.user_id=auth.uid() and a.agent_type='super_agent' and a.is_active and a.deleted_at is null
    and (personal.override_price is not null or shared.default_price is not null)
$$;
revoke all on function public.get_my_super_agent_bundle_prices() from public,anon;
grant execute on function public.get_my_super_agent_bundle_prices() to authenticated;

create or replace function public.get_my_super_agent_afa_prices()
returns table(plan_id uuid,override_price numeric(10,2)) language sql stable security definer set search_path = '' as $$
  select p.id,coalesce(personal.override_price,shared.default_price)::numeric(10,2)
  from public.agent_accounts a join public.afa_plans p on p.is_active
  left join public.super_agent_afa_plan_prices personal on personal.super_agent_id=a.user_id and personal.plan_id=p.id
  left join public.super_agent_general_prices shared on shared.price_type='afa' and shared.item_key=p.id::text
  where a.user_id=auth.uid() and a.agent_type='super_agent' and a.is_active and a.deleted_at is null
    and (personal.override_price is not null or shared.default_price is not null)
$$;
revoke all on function public.get_my_super_agent_afa_prices() from public,anon;
grant execute on function public.get_my_super_agent_afa_prices() to authenticated;

create or replace function public.get_my_agent_afa_purchase_prices()
returns table(plan_id uuid,customer_price numeric) language plpgsql stable security definer set search_path = '' as $$
declare v_user uuid:=auth.uid(); v_super boolean;
begin
  if v_user is null or not exists(select 1 from public.agent_accounts where user_id=v_user and is_active and deleted_at is null) then raise exception 'An active Agent account is required' using errcode='42501'; end if;
  select agent_type='super_agent' into v_super from public.agent_accounts where user_id=v_user;
  return query select plan.id,case when v_super then coalesce(personal.override_price,shared.default_price,agent_price.customer_price,default_price.customer_price,plan.price)
      else coalesce(agent_price.customer_price,default_price.customer_price,plan.price) end::numeric
    from public.afa_plans plan
    left join public.agent_afa_plan_prices agent_price on agent_price.agent_id=v_user and agent_price.plan_id=plan.id
    left join public.super_agent_afa_plan_prices personal on personal.super_agent_id=v_user and personal.plan_id=plan.id
    left join public.super_agent_general_prices shared on shared.price_type='afa' and shared.item_key=plan.id::text
    left join public.agent_afa_default_prices default_price on default_price.plan_id=plan.id where plan.is_active order by plan.created_at;
end;
$$;
revoke all on function public.get_my_agent_afa_purchase_prices() from public,anon;
grant execute on function public.get_my_agent_afa_purchase_prices() to authenticated;

-- Paystack AFA checkout uses the shared Super Agent price only for purchases
-- made by the Super Agent account itself. Agent storefront referrals retain
-- their own customer price and earnings behavior.
create or replace function public.create_afa_checkout_intent(
  p_payment_reference text,p_idempotency_key uuid,p_plan_id uuid,p_customer_email text,
  p_customer_name text,p_phone text,p_id_card_number text,p_registration_location text,
  p_date_of_birth date,p_job text,p_agent_referral_code text,p_user_id uuid,p_fee_percent numeric
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_existing public.afa_checkout_intents%rowtype; v_plan public.afa_plans%rowtype; v_agent uuid;
  v_amount numeric(10,2); v_fee numeric(10,2); v_charge numeric(10,2); v_agent_type text;
begin
  if p_payment_reference !~ '^AFA-[A-Fa-f0-9]{32}$' or p_idempotency_key is null
    or p_customer_email !~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$'
    or length(trim(coalesce(p_customer_name,''))) not between 2 and 100 or coalesce(p_phone,'') !~ '^0[0-9]{9}$'
    or length(trim(coalesce(p_id_card_number,''))) not between 5 and 50
    or length(trim(coalesce(p_registration_location,''))) not between 2 and 150
    or p_date_of_birth is null or p_date_of_birth>current_date or length(trim(coalesce(p_job,''))) not between 2 and 120
    or p_fee_percent is null or p_fee_percent<0 or p_fee_percent>10 then raise exception 'Complete the required AFA details and enter a valid email address' using errcode='22023'; end if;
  select * into v_existing from public.afa_checkout_intents where idempotency_key=p_idempotency_key for update;
  if found then
    if v_existing.plan_id is distinct from p_plan_id or v_existing.customer_email is distinct from lower(trim(p_customer_email))
      or v_existing.customer_name is distinct from trim(p_customer_name) or v_existing.phone is distinct from p_phone
      or v_existing.id_card_number is distinct from trim(p_id_card_number)
      or v_existing.registration_location is distinct from trim(p_registration_location)
      or v_existing.date_of_birth is distinct from p_date_of_birth or v_existing.job is distinct from trim(p_job)
      then raise exception 'This checkout key was already used for different AFA details'; end if;
    return jsonb_build_object('id',v_existing.id,'payment_reference',v_existing.payment_reference,'amount',v_existing.amount,'charge_amount',v_existing.charge_amount,'checkout_url',v_existing.checkout_url,'status',v_existing.status);
  end if;
  select * into v_plan from public.afa_plans where id=p_plan_id and is_active;
  if not found then raise exception 'This AFA plan is no longer available'; end if;
  if nullif(trim(coalesce(p_agent_referral_code,'')),'') is not null then
    select user_id into v_agent from public.agent_accounts where upper(referral_code)=upper(trim(p_agent_referral_code)) and is_active and deleted_at is null;
    if v_agent is null then raise exception 'This Agent store link is not active'; end if;
  end if;
  select agent_type into v_agent_type from public.agent_accounts where user_id=v_agent and is_active;
  select coalesce(store_price.customer_price,
      case when v_agent_type='super_agent' then coalesce(personal.override_price,shared.default_price) end,
      agent_price.customer_price,
      default_price.customer_price,v_plan.price)::numeric(10,2)
    into v_amount from (select 1) seed
    left join public.agent_storefront_afa_plan_prices store_price on store_price.agent_id=v_agent and store_price.plan_id=p_plan_id
    left join public.agent_afa_plan_prices agent_price on agent_price.agent_id=v_agent and agent_price.plan_id=p_plan_id
    left join public.super_agent_afa_plan_prices personal on personal.super_agent_id=v_agent and personal.plan_id=p_plan_id
    left join public.super_agent_general_prices shared on shared.price_type='afa' and shared.item_key=p_plan_id::text
    left join public.agent_afa_default_prices default_price on default_price.plan_id=p_plan_id;
  v_fee:=round(v_amount*p_fee_percent/100,2); v_charge:=v_amount+v_fee;
  if v_amount<1 or v_charge>10000 then raise exception 'AFA price is outside the supported Paystack checkout limit'; end if;
  insert into public.afa_checkout_intents(payment_reference,idempotency_key,plan_id,user_id,referred_by_agent_id,customer_email,customer_name,phone,id_card_number,registration_location,date_of_birth,job,amount,fee_amount,charge_amount)
    values(p_payment_reference,p_idempotency_key,p_plan_id,p_user_id,v_agent,lower(trim(p_customer_email)),trim(p_customer_name),p_phone,trim(p_id_card_number),trim(p_registration_location),p_date_of_birth,trim(p_job),v_amount,v_fee,v_charge)
    returning * into v_existing;
  return jsonb_build_object('id',v_existing.id,'payment_reference',v_existing.payment_reference,'amount',v_existing.amount,'charge_amount',v_existing.charge_amount,'checkout_url',null,'status',v_existing.status);
end;
$$;
revoke all on function public.create_afa_checkout_intent(text,uuid,uuid,text,text,text,text,text,date,text,text,uuid,numeric) from public,anon,authenticated;
grant execute on function public.create_afa_checkout_intent(text,uuid,uuid,text,text,text,text,text,date,text,text,uuid,numeric) to service_role;

create or replace function public.get_public_agent_afa_prices(p_referral_code text)
returns table(plan_id uuid,customer_price numeric) language sql stable security definer set search_path = '' as $$
  select plan.id,coalesce(super_personal.override_price,super_shared.default_price,agent_price.customer_price)::numeric
  from public.agent_accounts account join public.afa_plans plan on plan.is_active
  left join public.agent_afa_plan_prices agent_price on agent_price.agent_id=account.user_id and agent_price.plan_id=plan.id
  left join public.super_agent_afa_plan_prices super_personal on super_personal.super_agent_id=account.user_id and super_personal.plan_id=plan.id
  left join public.super_agent_general_prices super_shared on super_shared.price_type='afa' and super_shared.item_key=plan.id::text
  where account.is_active and upper(account.referral_code)=upper(trim(p_referral_code))
    and (super_personal.override_price is not null or super_shared.default_price is not null or agent_price.customer_price is not null)
$$;
revoke all on function public.get_public_agent_afa_prices(text) from public;
grant execute on function public.get_public_agent_afa_prices(text) to anon,authenticated;

-- Server authoritative bundle price used by Paystack checkout and demo orders.
create or replace function public.create_live_checkout_order(
  p_user_id uuid,p_bundle_id text,p_recipient_phone text,p_idempotency_key uuid,
  p_payment_reference text,p_delivery_reference text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_bundle public.bundles%rowtype; v_price numeric(10,2); v_personal numeric(10,2); v_shared numeric(10,2);
begin
  if p_user_id is null or p_idempotency_key is null then raise exception 'Account and request key are required'; end if;
  if p_recipient_phone !~ '^0[0-9]{9}$' then raise exception 'Enter a valid Ghana phone number'; end if;
  select * into v_order from public.orders where user_id=p_user_id and idempotency_key=p_idempotency_key for update;
  if found then return jsonb_build_object('id',v_order.id,'price',v_order.price,'status',v_order.status,'payment_reference',v_order.payment_reference,'checkout_url',v_order.checkout_url); end if;
  select * into v_bundle from public.bundles where id=p_bundle_id and is_active and not is_demo and exists(select 1 from public.networks n where n.id=network and n.is_active);
  if not found then raise exception 'This live bundle is not available'; end if;
  v_price:=v_bundle.price;
  if exists(select 1 from public.agent_accounts where user_id=p_user_id and agent_type='super_agent' and is_active and deleted_at is null) then
    select override_price into v_personal from public.super_agent_bundle_prices where super_agent_id=p_user_id and bundle_id=p_bundle_id;
    select default_price into v_shared from public.super_agent_general_prices where price_type='bundle' and item_key=p_bundle_id;
    v_price:=coalesce(v_personal,v_shared,v_price);
  end if;
  insert into public.orders(user_id,bundle_id,recipient_phone,price,status,is_demo,idempotency_key,payment_reference,delivery_reference,payment_status,delivery_status)
    values(p_user_id,p_bundle_id,p_recipient_phone,v_price,'pending',false,p_idempotency_key,p_payment_reference,p_delivery_reference,'unpaid','not_started') returning * into v_order;
  insert into public.audit_log(actor_id,action,entity,entity_id,details) values(p_user_id,'live_checkout_created','order',v_order.id::text,jsonb_build_object('bundle_id',p_bundle_id,'price',v_price,'super_agent_override',v_personal is not null,'super_agent_general_price',v_shared is not null));
  return jsonb_build_object('id',v_order.id,'price',v_order.price,'status',v_order.status,'payment_reference',v_order.payment_reference,'checkout_url',v_order.checkout_url);
end;
$$;
revoke all on function public.create_live_checkout_order(uuid,text,text,uuid,text,text) from public,anon,authenticated;
grant execute on function public.create_live_checkout_order(uuid,text,text,uuid,text,text) to service_role;

create or replace function public.create_demo_order(p_bundle_id text,p_recipient_phone text,p_idempotency_key uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_user uuid:=auth.uid(); v_order uuid:=gen_random_uuid(); v_price numeric(10,2); v_personal numeric(10,2); v_shared numeric(10,2); v_inserted integer;
begin
  if v_user is null then raise exception 'Please sign in to place an order'; end if;
  if p_idempotency_key is null then raise exception 'Order key is required'; end if;
  if p_recipient_phone !~ '^0[0-9]{9}$' then raise exception 'Enter a valid 10 digit Ghanaian phone number'; end if;
  select b.price into v_price from public.bundles b join public.networks n on n.id=b.network where b.id=p_bundle_id and b.is_active and b.is_demo and n.is_active;
  if v_price is null then raise exception 'This demonstration bundle is unavailable'; end if;
  if exists(select 1 from public.agent_accounts where user_id=v_user and agent_type='super_agent' and is_active and deleted_at is null) then
    select override_price into v_personal from public.super_agent_bundle_prices where super_agent_id=v_user and bundle_id=p_bundle_id;
    select default_price into v_shared from public.super_agent_general_prices where price_type='bundle' and item_key=p_bundle_id;
    v_price:=coalesce(v_personal,v_shared,v_price);
  end if;
  insert into public.orders(id,user_id,bundle_id,recipient_phone,price,status,is_demo,idempotency_key) values(v_order,v_user,p_bundle_id,p_recipient_phone,v_price,'pending',true,p_idempotency_key) on conflict(user_id,idempotency_key) do nothing;
  get diagnostics v_inserted=row_count;
  if v_inserted=0 then select id into v_order from public.orders where user_id=v_user and idempotency_key=p_idempotency_key;
  else insert into public.audit_log(actor_id,action,entity,entity_id,details) values(v_user,'demo_order_created','order',v_order::text,jsonb_build_object('bundle_id',p_bundle_id,'demo',true,'price',v_price,'super_agent_override',v_personal is not null,'super_agent_general_price',v_shared is not null)); end if;
  return v_order;
end;
$$;
revoke all on function public.create_demo_order(text,text,uuid) from public,anon;
grant execute on function public.create_demo_order(text,text,uuid) to authenticated;

-- The wallet debit and recorded purchase use the same effective shared price.
create or replace function public.create_wallet_bundle_order(
  p_user_id uuid,p_bundle_id text,p_recipient_phone text,p_idempotency_key uuid,p_payment_reference text,p_delivery_reference text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_bundle public.bundles%rowtype; v_price numeric(10,2); v_personal numeric(10,2); v_shared numeric(10,2); v_balance numeric(12,2);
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
  if exists(select 1 from public.agent_accounts where user_id=p_user_id and agent_type='super_agent' and is_active and deleted_at is null) then
    select override_price into v_personal from public.super_agent_bundle_prices where super_agent_id=p_user_id and bundle_id=p_bundle_id;
    select default_price into v_shared from public.super_agent_general_prices where price_type='bundle' and item_key=p_bundle_id;
    v_price:=coalesce(v_personal,v_shared,v_price);
  end if;
  insert into public.wallets(user_id,balance) values(p_user_id,0) on conflict(user_id) do nothing;
  select balance into v_balance from public.wallets where user_id=p_user_id for update;
  if v_balance is null then raise exception 'Wallet account was not found'; end if;
  if v_balance<v_price then raise exception 'Insufficient wallet balance. Add funds and try again'; end if;
  update public.wallets set balance=balance-v_price,updated_at=now() where user_id=p_user_id returning balance into v_balance;
  insert into public.orders(user_id,bundle_id,recipient_phone,price,status,is_demo,idempotency_key,payment_reference,delivery_reference,payment_status,delivery_status,payment_verified_at,delivery_updated_at)
    values(p_user_id,p_bundle_id,p_recipient_phone,v_price,'processing',false,p_idempotency_key,p_payment_reference,p_delivery_reference,'successful','queued',now(),now()) returning * into v_order;
  insert into public.ledger(user_id,kind,amount,reference_type,reference_id,idempotency_key) values(p_user_id,'purchase',-v_price,'order',v_order.id,'wallet-order:'||v_order.id::text);
  insert into public.audit_log(actor_id,action,entity,entity_id,details) values(p_user_id,'wallet_bundle_purchase_created','order',v_order.id::text,jsonb_build_object('bundle_id',p_bundle_id,'price',v_price,'recipient_phone',p_recipient_phone,'super_agent_override',v_personal is not null,'super_agent_general_price',v_shared is not null));
  return jsonb_build_object('created',true,'order_id',v_order.id,'price',v_order.price,'order_status',v_order.status,'delivery_status',v_order.delivery_status,'wallet_balance',v_balance,'network',v_bundle.network,'size',v_bundle.size,'delivery_reference',v_order.delivery_reference);
end;
$$;
revoke all on function public.create_wallet_bundle_order(uuid,text,text,uuid,text,text) from public,anon,authenticated;
grant execute on function public.create_wallet_bundle_order(uuid,text,text,uuid,text,text) to service_role;

-- A Super Agent's own checkout must not be repriced as a regular storefront order.
create or replace function public.create_live_checkout_order(
  p_user_id uuid,p_bundle_id text,p_recipient_phone text,p_idempotency_key uuid,
  p_payment_reference text,p_delivery_reference text,p_agent_referral_code text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_result jsonb; v_agent uuid; v_price numeric(10,2); v_base numeric(10,2); v_order public.orders%rowtype;
begin
  v_result:=public.create_live_checkout_order(p_user_id,p_bundle_id,p_recipient_phone,p_idempotency_key,p_payment_reference,p_delivery_reference);
  select * into v_order from public.orders where id=(v_result->>'id')::uuid for update;
  if v_order.checkout_url is not null or v_order.payment_status<>'unpaid' then return v_result; end if;
  select price into v_base from public.bundles where id=p_bundle_id;
  if coalesce(trim(p_agent_referral_code),'')='' then
    if exists(select 1 from public.agent_accounts where user_id=p_user_id and agent_type='super_agent' and is_active and deleted_at is null) then return v_result; end if;
    select customer_price into v_price from public.main_storefront_bundle_prices where bundle_id=p_bundle_id;
    v_price:=coalesce(v_price,v_base); update public.orders set price=v_price where id=v_order.id;
    update public.audit_log set details=coalesce(details,'{}'::jsonb)||jsonb_build_object('price',v_price,'base_price',v_base,'main_storefront_price',v_price) where entity='order' and entity_id=v_order.id::text and action='live_checkout_created';
    return v_result||jsonb_build_object('price',v_price);
  end if;
  select user_id into v_agent from public.agent_accounts where upper(referral_code)=upper(trim(p_agent_referral_code)) and is_active;
  if v_agent is null then raise exception 'Agent referral link is invalid'; end if;
  select coalesce(store.customer_price,admin.customer_price) into v_price from (select 1) seed
    left join public.agent_storefront_bundle_prices store on store.agent_id=v_agent and store.bundle_id=p_bundle_id
    left join public.agent_customer_bundle_prices admin on admin.agent_id=v_agent and admin.bundle_id=p_bundle_id;
  v_price:=coalesce(v_price,v_base); update public.orders set price=v_price,referred_by_agent_id=v_agent where id=v_order.id;
  update public.audit_log set details=coalesce(details,'{}'::jsonb)||jsonb_build_object('agent_id',v_agent,'customer_price',v_price,'base_price',v_base,'agent_profit',greatest(v_price-v_base,0)) where entity='order' and entity_id=v_order.id::text and action='live_checkout_created';
  return v_result||jsonb_build_object('price',v_price);
end;
$$;
revoke all on function public.create_live_checkout_order(uuid,text,text,uuid,text,text,text) from public,anon,authenticated;
grant execute on function public.create_live_checkout_order(uuid,text,text,uuid,text,text,text) to service_role;

-- Wallet AFA checkout enforces the shared price in the same transaction as debit and ledger.
create or replace function public.agent_submit_paid_afa_request(
  p_plan_id uuid,p_idempotency_key uuid,p_customer_name text,p_phone text,p_note text,
  p_id_card_number text,p_registration_location text,p_date_of_birth date,p_job text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid:=auth.uid(); v_agent_type text; v_existing public.afa_requests%rowtype;
  v_amount numeric(10,2); v_before numeric(12,2); v_after numeric(12,2);
  v_request public.afa_requests%rowtype; v_ledger_key text;
begin
  if v_user is null then raise exception 'Sign in with an Agent account to submit an AFA request' using errcode='42501'; end if;
  if p_plan_id is null or p_idempotency_key is null or length(trim(coalesce(p_customer_name,''))) not between 2 and 100
    or coalesce(p_phone,'') !~ '^0[0-9]{9}$' or length(coalesce(p_note,''))>500
    or length(trim(coalesce(p_id_card_number,''))) not between 5 and 50
    or length(trim(coalesce(p_registration_location,''))) not between 2 and 150
    or p_date_of_birth is null or p_date_of_birth>current_date
    or length(trim(coalesce(p_job,''))) not between 2 and 120 then raise exception 'Complete all required AFA customer details before payment' using errcode='22023'; end if;
  perform pg_advisory_xact_lock(hashtextextended(v_user::text||':'||p_idempotency_key::text,0));
  select * into v_existing from public.afa_requests where user_id=v_user and idempotency_key=p_idempotency_key for update;
  if found then
    if v_existing.plan_id is distinct from p_plan_id or v_existing.customer_name is distinct from trim(p_customer_name)
      or v_existing.phone is distinct from p_phone or v_existing.note is distinct from trim(p_note)
      or v_existing.id_card_number is distinct from trim(p_id_card_number)
      or v_existing.registration_location is distinct from trim(p_registration_location)
      or v_existing.date_of_birth is distinct from p_date_of_birth or v_existing.job is distinct from trim(p_job)
      then raise exception 'This request key was already used for different AFA details'; end if;
    select balance into v_after from public.wallets where user_id=v_user;
    return jsonb_build_object('request_id',v_existing.id,'charged_amount',v_existing.charged_amount,'wallet_balance',coalesce(v_after,0),'payment_status',v_existing.payment_status,'duplicate',true);
  end if;
  select account.agent_type into v_agent_type from public.agent_accounts account where account.user_id=v_user and account.is_active and account.deleted_at is null for update;
  if not found then raise exception 'An active Agent account is required to submit an AFA purchase' using errcode='42501'; end if;
  select case when v_agent_type='super_agent' then coalesce(personal.override_price,shared.default_price,agent_price.customer_price,default_price.customer_price,plan.price)
              else coalesce(agent_price.customer_price,default_price.customer_price,plan.price) end::numeric(10,2)
    into v_amount from public.afa_plans plan
    left join public.agent_afa_plan_prices agent_price on agent_price.agent_id=v_user and agent_price.plan_id=plan.id
    left join public.super_agent_afa_plan_prices personal on personal.super_agent_id=v_user and personal.plan_id=plan.id
    left join public.super_agent_general_prices shared on shared.price_type='afa' and shared.item_key=plan.id::text
    left join public.agent_afa_default_prices default_price on default_price.plan_id=plan.id
    where plan.id=p_plan_id and plan.is_active;
  if not found then raise exception 'This AFA plan is unavailable'; end if;
  if coalesce(v_amount,0)<=0 then raise exception 'This AFA plan does not have a payable Agent price'; end if;
  insert into public.wallets(user_id,balance) values(v_user,0) on conflict(user_id) do nothing;
  select wallet.balance into v_before from public.wallets wallet where wallet.user_id=v_user for update;
  if coalesce(v_before,0)<v_amount then raise exception 'Insufficient wallet balance'; end if;
  update public.wallets set balance=balance-v_amount,updated_at=now() where user_id=v_user returning balance into v_after;
  insert into public.afa_requests(user_id,plan_id,customer_name,phone,note,id_card_number,registration_location,date_of_birth,job,status,charged_amount,payment_status,idempotency_key)
    values(v_user,p_plan_id,trim(p_customer_name),p_phone,trim(p_note),trim(p_id_card_number),trim(p_registration_location),p_date_of_birth,trim(p_job),'pending',v_amount,'paid',p_idempotency_key) returning * into v_request;
  v_ledger_key:='afa-wallet-purchase:'||v_user::text||':'||p_idempotency_key::text;
  insert into public.ledger(user_id,kind,amount,reference_type,reference_id,idempotency_key,balance_before,balance_after,note)
    values(v_user,'purchase',-v_amount,'afa_request',v_request.id,v_ledger_key,v_before,v_after,'MTN AFA registration wallet purchase');
  insert into public.audit_log(actor_id,action,entity,entity_id,details) values(v_user,'agent_afa_wallet_purchase','afa_request',v_request.id::text,jsonb_build_object('plan_id',p_plan_id,'amount',v_amount,'payment_method','wallet','agent_type',v_agent_type));
  return jsonb_build_object('request_id',v_request.id,'charged_amount',v_amount,'wallet_balance',v_after,'payment_status','paid','duplicate',false);
end;
$$;
revoke all on function public.agent_submit_paid_afa_request(uuid,uuid,text,text,text,text,text,date,text) from public,anon;
grant execute on function public.agent_submit_paid_afa_request(uuid,uuid,text,text,text,text,text,date,text) to authenticated;

-- Result-checker Super Agent price precedence is individual, shared, then existing Agent price.
create or replace function public.create_result_checker_wallet_order(
  p_user_id uuid,p_voucher_type text,p_phone text,p_quantity integer,p_reference text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.result_checker_orders%rowtype; v_wallet_price numeric(12,2); v_personal numeric(12,2); v_shared numeric(12,2); v_balance numeric(12,2); v_enabled boolean; v_total numeric(12,2); v_super boolean;
begin
  if p_user_id is null or upper(p_voucher_type) not in ('BECE','WASSCE') or p_phone !~ '^0[0-9]{9}$' or p_quantity not between 1 and 100 or p_reference !~ '^RCW-[A-Fa-f0-9]{32}$' then raise exception 'Enter a valid voucher type, recipient, and quantity'; end if;
  select agent_type='super_agent' into v_super from public.agent_accounts where user_id=p_user_id and is_active;
  if not found then raise exception 'An active agent account is required to use wallet checkout'; end if;
  select coalesce((s.value->>'enabled')::boolean,false),coalesce((s.value->'agent_prices'->>upper(p_voucher_type))::numeric,0) into v_enabled,v_wallet_price from public.platform_settings s where s.key='result_checker_pricing';
  if not coalesce(v_enabled,false) or coalesce(v_wallet_price,0)<=0 then raise exception 'This result checker is currently unavailable'; end if;
  if v_super then
    select override_price into v_personal from public.super_agent_result_checker_prices where super_agent_id=p_user_id and voucher_type=upper(p_voucher_type);
    select default_price into v_shared from public.super_agent_general_prices where price_type='result_checker' and item_key=upper(p_voucher_type);
    v_wallet_price:=coalesce(v_personal,v_shared,v_wallet_price);
  end if;
  v_total:=round(v_wallet_price*p_quantity,2);
  insert into public.wallets(user_id,balance) values(p_user_id,0) on conflict(user_id) do nothing;
  select balance into v_balance from public.wallets where user_id=p_user_id for update;
  if coalesce(v_balance,0)<v_total then raise exception 'Insufficient wallet balance'; end if;
  update public.wallets set balance=balance-v_total,updated_at=now() where user_id=p_user_id returning balance into v_balance;
  insert into public.result_checker_orders(user_id,voucher_type,recipient_phone,quantity,unit_price,total_amount,charge_amount,payment_method,payment_reference,payment_status,status)
    values(p_user_id,upper(p_voucher_type),p_phone,p_quantity,v_wallet_price,v_total,v_total,'wallet',p_reference,'successful','processing') returning * into v_order;
  insert into public.ledger(user_id,kind,amount,reference_type,reference_id,idempotency_key) values(p_user_id,'purchase',-v_total,'result_checker_order',v_order.id,'result-checker-wallet:'||v_order.id::text);
  insert into public.audit_log(actor_id,action,entity,entity_id,details) values(p_user_id,'result_checker_wallet_purchase_created','result_checker_order',v_order.id::text,jsonb_build_object('type',v_order.voucher_type,'quantity',p_quantity,'amount',v_total,'super_agent_override',v_personal is not null,'super_agent_general_price',v_shared is not null));
  return jsonb_build_object('order_id',v_order.id,'wallet_balance',v_balance,'total_amount',v_total);
end;
$$;
revoke all on function public.create_result_checker_wallet_order(uuid,text,text,integer,text) from public,anon,authenticated;
grant execute on function public.create_result_checker_wallet_order(uuid,text,text,integer,text) to service_role;
