-- Agent wallet cost is independent of the price an Agent sets for their own
-- storefront customers. Admin-set Agent prices may be below the main price.

create or replace function public.admin_save_general_agent_afa_prices(p_prices jsonb)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  item jsonb;
  v_plan_id uuid;
  v_raw text;
  v_price numeric(10,2);
  v_count integer := 0;
begin
  if not public.is_admin() then
    raise exception 'Administrator access required' using errcode = '42501';
  end if;
  if jsonb_typeof(p_prices) <> 'array' or jsonb_array_length(p_prices) > 100 then
    raise exception 'Submit a valid list of general Agent AFA prices' using errcode = '22023';
  end if;

  for item in select value from jsonb_array_elements(p_prices) loop
    begin
      v_plan_id := (item->>'plan_id')::uuid;
    exception when others then
      raise exception 'An AFA plan ID is invalid' using errcode = '22023';
    end;
    if not exists(select 1 from public.afa_plans plan where plan.id = v_plan_id and plan.is_active) then
      raise exception 'An AFA plan is inactive or no longer exists' using errcode = '22023';
    end if;

    v_raw := nullif(trim(item->>'price'), '');
    if v_raw is null then
      delete from public.agent_afa_default_prices where plan_id = v_plan_id;
    else
      begin
        v_price := v_raw::numeric(10,2);
      exception when others then
        raise exception 'Enter a valid general Agent price for each AFA plan' using errcode = '22023';
      end;
      if v_price <= 0 or v_price > 100000 then
        raise exception 'General Agent AFA prices must be greater than zero and no more than GHS 100000' using errcode = '22023';
      end if;
      insert into public.agent_afa_default_prices(plan_id, customer_price, updated_by, updated_at)
        values(v_plan_id, v_price, auth.uid(), now())
        on conflict(plan_id) do update
          set customer_price = excluded.customer_price,
              updated_by = excluded.updated_by,
              updated_at = now();
    end if;
    v_count := v_count + 1;
  end loop;

  insert into public.audit_log(actor_id, action, entity, entity_id, details)
    values(auth.uid(), 'admin_update_general_agent_afa_prices', 'agent_afa_default_prices', 'all',
      jsonb_build_object('updated_count', v_count));
  return v_count;
end;
$$;

create or replace function public.admin_save_agent_afa_prices(p_agent_id uuid,p_prices jsonb)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  item jsonb;
  v_plan_id uuid;
  v_raw_price text;
  v_price numeric(10,2);
  v_count integer := 0;
begin
  if not public.is_admin() then
    raise exception 'Administrator access required' using errcode = '42501';
  end if;
  if not exists(select 1 from public.agent_accounts where user_id=p_agent_id and is_active and deleted_at is null) then
    raise exception 'Choose an active agent account';
  end if;
  if jsonb_typeof(p_prices) <> 'array' or jsonb_array_length(p_prices) > 100 then
    raise exception 'Submit a valid list of agent AFA prices';
  end if;
  for item in select value from jsonb_array_elements(p_prices) loop
    begin
      v_plan_id := (item->>'plan_id')::uuid;
    exception when others then
      raise exception 'An AFA plan ID is invalid';
    end;
    if not exists(select 1 from public.afa_plans plan where plan.id=v_plan_id and plan.is_active) then
      raise exception 'An AFA plan is inactive or no longer exists';
    end if;

    v_raw_price := nullif(trim(item->>'price'),'');
    if v_raw_price is null then
      delete from public.agent_afa_plan_prices where agent_id=p_agent_id and plan_id=v_plan_id;
    else
      begin
        v_price := v_raw_price::numeric(10,2);
      exception when others then
        raise exception 'Enter a valid price for every AFA plan';
      end;
      if v_price <= 0 or v_price > 100000 then
        raise exception 'Agent AFA prices must be greater than zero and no more than GHS 100000';
      end if;
      insert into public.agent_afa_plan_prices(agent_id,plan_id,customer_price,updated_at)
      values(p_agent_id,v_plan_id,v_price,now())
      on conflict(agent_id,plan_id) do update
        set customer_price=excluded.customer_price,updated_at=now();
    end if;
    v_count := v_count + 1;
  end loop;
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
  values(auth.uid(),'admin_update_agent_afa_prices','agent_afa_plan_prices',p_agent_id::text,
    jsonb_build_object('updated_count',v_count));
  return v_count;
end;
$$;

-- This is the price shown on an Agent dashboard before the wallet purchase.
-- The Agent's public storefront price is deliberately excluded.
create or replace function public.get_my_agent_afa_purchase_prices()
returns table(plan_id uuid, customer_price numeric)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or not exists(
    select 1 from public.agent_accounts account
    where account.user_id=v_user and account.is_active and account.deleted_at is null
  ) then
    raise exception 'An active Agent account is required' using errcode='42501';
  end if;
  return query
    select plan.id,
      coalesce(agent_price.customer_price,super_price.override_price,
        default_price.customer_price,plan.price)::numeric
    from public.afa_plans plan
    left join public.agent_afa_plan_prices agent_price
      on agent_price.agent_id=v_user and agent_price.plan_id=plan.id
    left join public.super_agent_afa_plan_prices super_price
      on super_price.super_agent_id=v_user and super_price.plan_id=plan.id
    left join public.agent_afa_default_prices default_price
      on default_price.plan_id=plan.id
    where plan.is_active
    order by plan.created_at;
end;
$$;

revoke all on function public.get_my_agent_afa_purchase_prices() from public, anon;
grant execute on function public.get_my_agent_afa_purchase_prices() to authenticated;

-- Charge the Agent wholesale/admin-set amount, never their customer storefront
-- amount. Keep request validation, wallet debit, idempotency, and ledger atomic.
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

  select account.agent_type into v_agent_type from public.agent_accounts account
    where account.user_id=v_user and account.is_active and account.deleted_at is null for update;
  if not found then raise exception 'An active Agent account is required to submit an AFA purchase' using errcode='42501'; end if;

  select coalesce(agent_price.customer_price,super_price.override_price,
      default_price.customer_price,plan.price)::numeric(10,2)
    into v_amount
    from public.afa_plans plan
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
  select wallet.balance into v_before from public.wallets wallet where wallet.user_id=v_user for update;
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
