-- Public AFA requests are created only after Paystack confirms payment.
alter table public.afa_requests alter column user_id drop not null;
alter table public.afa_requests
  add column if not exists customer_email text,
  add column if not exists referred_by_agent_id uuid references public.agent_accounts(user_id) on delete set null,
  add column if not exists payment_method text not null default 'wallet',
  add column if not exists checkout_intent_id uuid;

alter table public.afa_requests drop constraint if exists afa_requests_payment_method_check;
alter table public.afa_requests add constraint afa_requests_payment_method_check
  check (payment_method in ('wallet','paystack'));
create unique index if not exists afa_requests_checkout_intent_uidx
  on public.afa_requests(checkout_intent_id) where checkout_intent_id is not null;

-- Rejected Paystack AFA requests are returned through Paystack handling, not credited to an Agent wallet.
create or replace function public.refund_rejected_agent_afa_request()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_balance numeric(12,2);
  v_ledger_key text := 'afa-wallet-refund:' || new.id::text;
begin
  if old.status is distinct from new.status and new.status='rejected'
    and new.payment_method='wallet' and new.payment_status='paid' and new.charged_amount > 0 then
    if not exists(select 1 from public.ledger where idempotency_key=v_ledger_key) then
      update public.wallets set balance=balance+new.charged_amount,updated_at=now()
        where user_id=new.user_id returning balance into v_balance;
      if not found then raise exception 'Could not refund the rejected AFA request to the Agent wallet'; end if;
      insert into public.ledger(user_id,kind,amount,reference_type,reference_id,idempotency_key,balance_before,balance_after,note)
        values(new.user_id,'refund',new.charged_amount,'afa_request',new.id,v_ledger_key,
          v_balance-new.charged_amount,v_balance,'Refund for rejected MTN AFA request');
      insert into public.audit_log(actor_id,action,entity,entity_id,details)
        values(null,'agent_afa_wallet_refund','afa_request',new.id::text,
          jsonb_build_object('amount',new.charged_amount,'reason','request rejected by administrator'));
    end if;
    update public.afa_requests set payment_status='refunded' where id=new.id;
  end if;
  return new;
end;
$$;

create table if not exists public.afa_checkout_intents (
  id uuid primary key default gen_random_uuid(),
  payment_reference text not null unique check (payment_reference ~ '^AFA-[A-Fa-f0-9]{32}$'),
  idempotency_key uuid not null unique,
  plan_id uuid not null references public.afa_plans(id) on delete restrict,
  user_id uuid references auth.users(id) on delete set null,
  referred_by_agent_id uuid references public.agent_accounts(user_id) on delete set null,
  customer_email text not null,
  customer_name text not null,
  phone text not null,
  id_card_number text not null,
  registration_location text not null,
  date_of_birth date not null,
  job text not null,
  note text not null default '',
  amount numeric(10,2) not null check (amount > 0),
  fee_amount numeric(10,2) not null default 0 check (fee_amount >= 0),
  charge_amount numeric(10,2) not null check (charge_amount >= amount),
  status text not null default 'pending' check (status in ('pending','paid','expired')),
  checkout_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (length(trim(customer_name)) between 2 and 100),
  check (customer_email ~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$'),
  check (phone ~ '^0[0-9]{9}$'),
  check (length(trim(id_card_number)) between 5 and 50),
  check (length(trim(registration_location)) between 2 and 150),
  check (date_of_birth <= current_date),
  check (length(trim(job)) between 2 and 120),
  check (length(note) <= 500)
);
create index if not exists afa_checkout_intents_created_idx
  on public.afa_checkout_intents(created_at desc);
alter table public.afa_checkout_intents enable row level security;
revoke all on public.afa_checkout_intents from public, anon, authenticated;

create or replace function public.create_afa_checkout_intent(
  p_payment_reference text,
  p_idempotency_key uuid,
  p_plan_id uuid,
  p_customer_email text,
  p_customer_name text,
  p_phone text,
  p_id_card_number text,
  p_registration_location text,
  p_date_of_birth date,
  p_job text,
  p_agent_referral_code text,
  p_user_id uuid,
  p_fee_percent numeric
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_existing public.afa_checkout_intents%rowtype;
  v_plan public.afa_plans%rowtype;
  v_agent uuid;
  v_amount numeric(10,2);
  v_fee numeric(10,2);
  v_charge numeric(10,2);
begin
  if p_payment_reference !~ '^AFA-[A-Fa-f0-9]{32}$' or p_idempotency_key is null
    or p_customer_email !~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$'
    or length(trim(coalesce(p_customer_name,''))) not between 2 and 100
    or coalesce(p_phone,'') !~ '^0[0-9]{9}$'
    or length(trim(coalesce(p_id_card_number,''))) not between 5 and 50
    or length(trim(coalesce(p_registration_location,''))) not between 2 and 150
    or p_date_of_birth is null or p_date_of_birth > current_date
    or length(trim(coalesce(p_job,''))) not between 2 and 120
    or p_fee_percent is null or p_fee_percent < 0 or p_fee_percent > 10 then
    raise exception 'Complete the required AFA details and enter a valid email address' using errcode='22023';
  end if;

  select * into v_existing from public.afa_checkout_intents
    where idempotency_key=p_idempotency_key for update;
  if found then
    if v_existing.plan_id is distinct from p_plan_id
      or v_existing.customer_email is distinct from lower(trim(p_customer_email))
      or v_existing.customer_name is distinct from trim(p_customer_name)
      or v_existing.phone is distinct from p_phone
      or v_existing.id_card_number is distinct from trim(p_id_card_number)
      or v_existing.registration_location is distinct from trim(p_registration_location)
      or v_existing.date_of_birth is distinct from p_date_of_birth
      or v_existing.job is distinct from trim(p_job) then
      raise exception 'This checkout key was already used for different AFA details';
    end if;
    return jsonb_build_object('id',v_existing.id,'payment_reference',v_existing.payment_reference,
      'amount',v_existing.amount,'charge_amount',v_existing.charge_amount,'checkout_url',v_existing.checkout_url,'status',v_existing.status);
  end if;

  select * into v_plan from public.afa_plans where id=p_plan_id and is_active;
  if not found then raise exception 'This AFA plan is no longer available'; end if;
  if nullif(trim(coalesce(p_agent_referral_code,'')),'') is not null then
    select user_id into v_agent from public.agent_accounts
      where upper(referral_code)=upper(trim(p_agent_referral_code)) and is_active and deleted_at is null;
    if v_agent is null then raise exception 'This Agent store link is not active'; end if;
  end if;

  select coalesce(store_price.customer_price,agent_price.customer_price,super_price.override_price,
      default_price.customer_price,v_plan.price)::numeric(10,2)
    into v_amount
    from (select 1) seed
    left join public.agent_storefront_afa_plan_prices store_price
      on store_price.agent_id=v_agent and store_price.plan_id=p_plan_id
    left join public.agent_afa_plan_prices agent_price
      on agent_price.agent_id=v_agent and agent_price.plan_id=p_plan_id
    left join public.super_agent_afa_plan_prices super_price
      on super_price.super_agent_id=v_agent and super_price.plan_id=p_plan_id
    left join public.agent_afa_default_prices default_price
      on default_price.plan_id=p_plan_id;
  v_fee := round(v_amount * p_fee_percent / 100,2);
  v_charge := v_amount + v_fee;
  if v_amount < 1 or v_charge > 10000 then raise exception 'AFA price is outside the supported Paystack checkout limit'; end if;

  insert into public.afa_checkout_intents(
    payment_reference,idempotency_key,plan_id,user_id,referred_by_agent_id,customer_email,
    customer_name,phone,id_card_number,registration_location,date_of_birth,job,amount,fee_amount,charge_amount
  ) values (
    p_payment_reference,p_idempotency_key,p_plan_id,p_user_id,v_agent,lower(trim(p_customer_email)),
    trim(p_customer_name),p_phone,trim(p_id_card_number),trim(p_registration_location),p_date_of_birth,
    trim(p_job),v_amount,v_fee,v_charge
  ) returning * into v_existing;

  return jsonb_build_object('id',v_existing.id,'payment_reference',v_existing.payment_reference,
    'amount',v_existing.amount,'charge_amount',v_existing.charge_amount,'checkout_url',null,'status',v_existing.status);
end;
$$;

create or replace function public.save_afa_checkout_url(p_intent_id uuid,p_url text)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if p_url is null or p_url !~ '^https://checkout\.paystack\.com/' then
    raise exception 'Invalid Paystack checkout URL' using errcode='22023';
  end if;
  update public.afa_checkout_intents set checkout_url=p_url,updated_at=now()
    where id=p_intent_id and status='pending';
  if not found then return false; end if;
  return true;
end;
$$;

create or replace function public.finalize_paid_afa_checkout(
  p_reference text,
  p_amount integer,
  p_currency text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_intent public.afa_checkout_intents%rowtype;
  v_request public.afa_requests%rowtype;
begin
  select * into v_intent from public.afa_checkout_intents
    where payment_reference=p_reference for update;
  if not found then return jsonb_build_object('success',false,'reason','not_found'); end if;
  if v_intent.status='paid' then
    return jsonb_build_object('success',true,'already_processed',true);
  end if;
  if p_currency is distinct from 'GHS' or p_amount is distinct from round(v_intent.charge_amount*100)::integer then
    return jsonb_build_object('success',false,'reason','amount_mismatch');
  end if;
  if not exists(select 1 from public.afa_plans where id=v_intent.plan_id and is_active) then
    return jsonb_build_object('success',false,'reason','plan_inactive');
  end if;

  insert into public.afa_requests(
    user_id,plan_id,customer_name,phone,note,id_card_number,registration_location,date_of_birth,job,
    status,charged_amount,payment_status,customer_email,referred_by_agent_id,payment_method,checkout_intent_id
  ) values (
    v_intent.user_id,v_intent.plan_id,v_intent.customer_name,v_intent.phone,v_intent.note,
    v_intent.id_card_number,v_intent.registration_location,v_intent.date_of_birth,v_intent.job,
    'pending',v_intent.amount,'paid',v_intent.customer_email,v_intent.referred_by_agent_id,'paystack',v_intent.id
  ) on conflict(checkout_intent_id) where checkout_intent_id is not null do nothing
  returning * into v_request;

  update public.afa_checkout_intents set status='paid',updated_at=now() where id=v_intent.id;
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
    values(v_intent.user_id,'paystack_afa_checkout_paid','afa_request',coalesce(v_request.id::text,v_intent.id::text),
      jsonb_build_object('reference',p_reference,'amount',v_intent.amount,'charge_amount',v_intent.charge_amount,
        'fee_amount',v_intent.fee_amount,'agent_id',v_intent.referred_by_agent_id));
  return jsonb_build_object('success',true,'already_processed',false);
end;
$$;

revoke all on function public.create_afa_checkout_intent(text,uuid,uuid,text,text,text,text,text,date,text,text,uuid,numeric) from public,anon,authenticated;
revoke all on function public.save_afa_checkout_url(uuid,text) from public,anon,authenticated;
revoke all on function public.finalize_paid_afa_checkout(text,integer,text) from public,anon,authenticated;
grant execute on function public.create_afa_checkout_intent(text,uuid,uuid,text,text,text,text,text,date,text,text,uuid,numeric) to service_role;
grant execute on function public.save_afa_checkout_url(uuid,text) to service_role;
grant execute on function public.finalize_paid_afa_checkout(text,integer,text) to service_role;
