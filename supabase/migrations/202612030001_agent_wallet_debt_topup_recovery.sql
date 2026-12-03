-- Allow audited Agent wallet debt up to GHS 10,000. Verified Paystack
-- top-ups reduce the debt before any remaining value becomes spendable.
alter table public.wallets drop constraint if exists wallets_balance_check;
alter table public.wallets add constraint wallets_balance_check check (balance >= -10000);

create or replace function public.guard_agent_negative_wallet_balance()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.balance < -10000 then
    raise exception 'Agent wallet debt cannot exceed GHS 10,000';
  end if;
  if new.balance < 0 and not exists (
    select 1 from public.agent_accounts a where a.user_id=new.user_id
  ) then
    raise exception 'Only Agent wallets may have a negative balance';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_agent_negative_wallet_balance() from public,anon,authenticated;
drop trigger if exists guard_agent_negative_wallet_balance on public.wallets;
create trigger guard_agent_negative_wallet_balance
before insert or update of balance on public.wallets
for each row execute function public.guard_agent_negative_wallet_balance();

create or replace function public.admin_adjust_wallet(
  p_user_id uuid,p_amount numeric,p_reason text,p_request_id uuid
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_before numeric(12,2);
  v_after numeric(12,2);
  v_ledger_id uuid := gen_random_uuid();
  v_key text := 'admin-adjustment:' || p_request_id::text;
  v_existing public.ledger%rowtype;
  v_is_agent boolean;
begin
  if not public.is_admin() then raise exception 'Administrator access required' using errcode='42501'; end if;
  if p_user_id is null or p_request_id is null then raise exception 'Account and request ID are required'; end if;
  if p_amount is null or p_amount=0 or abs(p_amount)>10000 then
    raise exception 'Adjustment must be non-zero and no more than GHS 10,000';
  end if;
  if p_reason is null or length(trim(p_reason))<3 or length(trim(p_reason))>500 then
    raise exception 'Provide a reason between 3 and 500 characters';
  end if;

  select * into v_existing from public.ledger where idempotency_key=v_key;
  if found then
    if v_existing.user_id<>p_user_id or v_existing.amount<>p_amount then
      raise exception 'Request ID was already used for a different adjustment';
    end if;
    select balance into v_after from public.wallets where user_id=p_user_id;
    return jsonb_build_object('ledger_id',v_existing.id,'balance',v_after,'duplicate',true);
  end if;

  select balance into v_before from public.wallets where user_id=p_user_id for update;
  if not found then raise exception 'Customer wallet was not found'; end if;
  select exists(select 1 from public.agent_accounts a where a.user_id=p_user_id) into v_is_agent;
  v_after:=v_before+p_amount;
  if v_after < -10000 then raise exception 'Agent wallet debt cannot exceed GHS 10,000'; end if;
  if v_after < 0 and not v_is_agent then raise exception 'Only Agent accounts may be adjusted below zero'; end if;

  update public.wallets set balance=v_after,updated_at=now() where user_id=p_user_id;
  insert into public.ledger(id,user_id,kind,amount,reference_type,reference_id,idempotency_key,
      balance_before,balance_after,note)
    values(v_ledger_id,p_user_id,'adjustment',p_amount,'admin_adjustment',v_ledger_id,v_key,
      v_before,v_after,trim(p_reason));
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
    values(auth.uid(),'wallet_adjustment','wallets',p_user_id::text,jsonb_build_object(
      'ledger_id',v_ledger_id,'amount',p_amount,'reason',trim(p_reason),
      'balance_before',v_before,'balance_after',v_after,'request_id',p_request_id,
      'agent_debt',v_after<0,'debt_cap',10000
    ));
  return jsonb_build_object('ledger_id',v_ledger_id,'balance',v_after,'duplicate',false);
end;
$$;
revoke all on function public.admin_adjust_wallet(uuid,numeric,text,uuid) from public,anon;
grant execute on function public.admin_adjust_wallet(uuid,numeric,text,uuid) to authenticated;

alter table public.deposits add column if not exists debt_recovered_amount numeric(12,2) not null default 0;
alter table public.deposits drop constraint if exists deposits_debt_recovered_amount_check;
alter table public.deposits add constraint deposits_debt_recovered_amount_check
  check (debt_recovered_amount>=0 and debt_recovered_amount<=amount);

create or replace function public.claim_paystack_wallet_deposit(p_reference text,p_amount integer,p_currency text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_deposit public.deposits%rowtype;
  v_before numeric(12,2);
  v_after numeric(12,2);
  v_recovered numeric(12,2);
begin
  select * into v_deposit from public.deposits
    where provider='paystack' and provider_reference=p_reference for update;
  if not found then raise exception 'Wallet deposit reference not found'; end if;
  if upper(coalesce(p_currency,''))<>'GHS'
    or p_amount<>round(coalesce(v_deposit.charge_amount,v_deposit.amount)*100)::integer then
    raise exception 'Verified payment amount or currency does not match the wallet deposit charge';
  end if;

  select balance into v_before from public.wallets where user_id=v_deposit.user_id for update;
  if not found then raise exception 'Customer wallet was not found'; end if;
  if v_deposit.status='successful' then
    return jsonb_build_object('credited',false,'balance',v_before,'deposit_id',v_deposit.id,
      'amount_credited',v_deposit.amount,'debt_recovered_amount',v_deposit.debt_recovered_amount);
  end if;
  if v_deposit.status<>'pending' then raise exception 'Wallet deposit is not pending'; end if;

  v_recovered:=least(v_deposit.amount,greatest(-v_before,0));
  v_after:=v_before+v_deposit.amount;
  update public.deposits set status='successful',verified_at=now(),debt_recovered_amount=v_recovered
    where id=v_deposit.id;
  update public.wallets set balance=v_after,updated_at=now() where user_id=v_deposit.user_id;
  insert into public.ledger(user_id,kind,amount,reference_type,reference_id,idempotency_key,
      balance_before,balance_after,note)
    values(v_deposit.user_id,'deposit',v_deposit.amount,'deposit',v_deposit.id,
      'paystack-wallet:'||v_deposit.id::text,v_before,v_after,
      case when v_recovered>0 then 'Paystack top-up; '||
        to_char(v_recovered,'FM999999990.00')||' GHS applied to Agent wallet debt'
        else 'Verified Paystack wallet top-up' end)
    on conflict(idempotency_key) do nothing;
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
    values(null,'paystack_wallet_deposit_verified','deposit',v_deposit.id::text,
      jsonb_build_object('reference',p_reference,'wallet_amount',v_deposit.amount,
        'fee_amount',v_deposit.fee_amount,'charge_amount',v_deposit.charge_amount,
        'debt_recovered_amount',v_recovered,'balance_before',v_before,
        'balance_after',v_after,'currency','GHS'));
  return jsonb_build_object('credited',true,'balance',v_after,'deposit_id',v_deposit.id,
    'amount_credited',v_deposit.amount,'debt_recovered_amount',v_recovered);
end;
$$;
revoke all on function public.claim_paystack_wallet_deposit(text,integer,text) from public,anon,authenticated;
grant execute on function public.claim_paystack_wallet_deposit(text,integer,text) to service_role;
