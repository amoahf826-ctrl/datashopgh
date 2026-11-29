-- Agent AFA requests must be paid from the submitting agent's wallet and
-- created atomically with the debit. Existing customer request flow remains.
alter table public.afa_requests
  add column if not exists charged_amount numeric(10,2),
  add column if not exists payment_status text not null default 'unpaid',
  add column if not exists idempotency_key uuid;

alter table public.afa_requests drop constraint if exists afa_requests_payment_status_check;
alter table public.afa_requests add constraint afa_requests_payment_status_check
  check (payment_status in ('unpaid','paid','refunded'));
alter table public.afa_requests drop constraint if exists afa_requests_charged_amount_check;
alter table public.afa_requests add constraint afa_requests_charged_amount_check
  check (charged_amount is null or charged_amount >= 0);

create unique index if not exists afa_requests_user_idempotency_key_uidx
  on public.afa_requests(user_id,idempotency_key) where idempotency_key is not null;

-- Agents cannot bypass payment by inserting directly into the request table.
drop policy if exists "Customers submit pending AFA requests" on public.afa_requests;
create policy "Customers submit pending AFA requests" on public.afa_requests for insert to authenticated
  with check (
    user_id=(select auth.uid()) and status='pending' and handled_by is null and handled_at is null
    and payment_status='unpaid' and charged_amount is null and idempotency_key is null
    and not exists(select 1 from public.agent_accounts a where a.user_id=(select auth.uid()) and a.is_active and a.deleted_at is null)
    and length(trim(coalesce(id_card_number,''))) between 5 and 50
    and length(trim(coalesce(registration_location,''))) between 2 and 150
    and date_of_birth is not null and date_of_birth <= current_date
    and length(trim(coalesce(job,''))) between 2 and 120
    and exists(select 1 from public.afa_plans p where p.id=plan_id and p.is_active)
  );

create or replace function public.agent_submit_paid_afa_request(
  p_plan_id uuid,
  p_idempotency_key uuid,
  p_customer_name text,
  p_phone text,
  p_note text,
  p_id_card_number text,
  p_registration_location text,
  p_date_of_birth date,
  p_job text
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_agent_type text;
  v_existing public.afa_requests%rowtype;
  v_amount numeric(10,2);
  v_before numeric(12,2);
  v_after numeric(12,2);
  v_request public.afa_requests%rowtype;
  v_ledger_key text;
begin
  if v_user is null then raise exception 'Sign in with an Agent account to submit an AFA request' using errcode='42501'; end if;
  if p_plan_id is null or p_idempotency_key is null
    or length(trim(coalesce(p_customer_name,''))) not between 2 and 100
    or coalesce(p_phone,'') !~ '^0[0-9]{9}$'
    or length(coalesce(p_note,'')) > 500
    or length(trim(coalesce(p_id_card_number,''))) not between 5 and 50
    or length(trim(coalesce(p_registration_location,''))) not between 2 and 150
    or p_date_of_birth is null or p_date_of_birth > current_date
    or length(trim(coalesce(p_job,''))) not between 2 and 120 then
    raise exception 'Complete all required AFA customer details before payment' using errcode='22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended(v_user::text || ':' || p_idempotency_key::text,0));
  select * into v_existing from public.afa_requests
    where user_id=v_user and idempotency_key=p_idempotency_key for update;
  if found then
    if v_existing.plan_id is distinct from p_plan_id
      or v_existing.customer_name is distinct from trim(p_customer_name)
      or v_existing.phone is distinct from p_phone
      or v_existing.note is distinct from trim(p_note)
      or v_existing.id_card_number is distinct from trim(p_id_card_number)
      or v_existing.registration_location is distinct from trim(p_registration_location)
      or v_existing.date_of_birth is distinct from p_date_of_birth
      or v_existing.job is distinct from trim(p_job) then
      raise exception 'This request key was already used for different AFA details';
    end if;
    select balance into v_after from public.wallets where user_id=v_user;
    return jsonb_build_object('request_id',v_existing.id,'charged_amount',v_existing.charged_amount,
      'wallet_balance',coalesce(v_after,0),'payment_status',v_existing.payment_status,'duplicate',true);
  end if;

  select a.agent_type into v_agent_type from public.agent_accounts a
    where a.user_id=v_user and a.is_active and a.deleted_at is null for update;
  if not found then raise exception 'An active Agent account is required to submit an AFA purchase' using errcode='42501'; end if;

  select coalesce(store_price.customer_price,agent_price.customer_price,super_price.override_price,
      default_price.customer_price,plan.price)::numeric(10,2)
    into v_amount
    from public.afa_plans plan
    left join public.agent_storefront_afa_plan_prices store_price
      on store_price.agent_id=v_user and store_price.plan_id=plan.id
    left join public.agent_afa_plan_prices agent_price
      on agent_price.agent_id=v_user and agent_price.plan_id=plan.id
    left join public.super_agent_afa_plan_prices super_price
      on super_price.super_agent_id=v_user and super_price.plan_id=plan.id
    left join public.agent_afa_default_prices default_price
      on default_price.plan_id=plan.id
    where plan.id=p_plan_id and plan.is_active;
  if not found then raise exception 'This AFA plan is unavailable'; end if;
  if coalesce(v_amount,0)<=0 then raise exception 'This AFA plan does not have a payable Agent price'; end if;

  insert into public.wallets(user_id,balance) values(v_user,0) on conflict(user_id) do nothing;
  select w.balance into v_before from public.wallets w where w.user_id=v_user for update;
  if coalesce(v_before,0)<v_amount then raise exception 'Insufficient wallet balance'; end if;
  update public.wallets set balance=balance-v_amount,updated_at=now()
    where user_id=v_user returning balance into v_after;

  insert into public.afa_requests(user_id,plan_id,customer_name,phone,note,id_card_number,
      registration_location,date_of_birth,job,status,charged_amount,payment_status,idempotency_key)
    values(v_user,p_plan_id,trim(p_customer_name),p_phone,trim(p_note),trim(p_id_card_number),
      trim(p_registration_location),p_date_of_birth,trim(p_job),'pending',v_amount,'paid',p_idempotency_key)
    returning * into v_request;

  v_ledger_key:='afa-wallet-purchase:' || v_user::text || ':' || p_idempotency_key::text;
  insert into public.ledger(user_id,kind,amount,reference_type,reference_id,idempotency_key,balance_before,balance_after,note)
    values(v_user,'purchase',-v_amount,'afa_request',v_request.id,v_ledger_key,v_before,v_after,
      'MTN AFA registration wallet purchase');
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
    values(v_user,'agent_afa_wallet_purchase','afa_request',v_request.id::text,
      jsonb_build_object('plan_id',p_plan_id,'amount',v_amount,'payment_method','wallet','agent_type',v_agent_type));

  return jsonb_build_object('request_id',v_request.id,'charged_amount',v_amount,
    'wallet_balance',v_after,'payment_status','paid','duplicate',false);
end;
$$;

revoke all on function public.agent_submit_paid_afa_request(uuid,uuid,text,text,text,text,text,date,text) from public,anon;
grant execute on function public.agent_submit_paid_afa_request(uuid,uuid,text,text,text,text,text,date,text) to authenticated;

-- Return a paid AFA request to the Agent wallet if an administrator rejects it.
create or replace function public.refund_rejected_agent_afa_request()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_balance numeric(12,2);
  v_ledger_key text := 'afa-wallet-refund:' || new.id::text;
begin
  if old.status is distinct from new.status and new.status='rejected'
    and new.payment_status='paid' and new.charged_amount > 0 then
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
drop trigger if exists refund_rejected_agent_afa_request on public.afa_requests;
create trigger refund_rejected_agent_afa_request after update of status on public.afa_requests
  for each row execute function public.refund_rejected_agent_afa_request();
