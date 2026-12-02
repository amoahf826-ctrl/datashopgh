-- Successful Agent Storefront orders allocate only the Agent's price margin.
-- The bundle provider cost stays with the platform/Admin. Failed/processing
-- orders never credit the Agent wallet.

create table if not exists public.agent_referral_cost_reversal_audit (
  original_ledger_id uuid primary key references public.ledger(id),
  reversal_ledger_id uuid references public.ledger(id),
  user_id uuid not null references public.profiles(id),
  order_id uuid not null references public.orders(id),
  original_amount numeric(12,2) not null check (original_amount > 0),
  reversed_amount numeric(12,2) not null default 0 check (reversed_amount >= 0),
  unrecovered_amount numeric(12,2) not null default 0 check (unrecovered_amount >= 0),
  period_start date not null,
  period_end date not null,
  created_at timestamptz not null default now(),
  check (reversed_amount + unrecovered_amount = original_amount)
);
alter table public.agent_referral_cost_reversal_audit enable row level security;
revoke all on public.agent_referral_cost_reversal_audit from public,anon,authenticated;
grant select,insert,update on public.agent_referral_cost_reversal_audit to service_role;

create or replace function public.admin_reverse_agent_referral_provider_costs(p_start date,p_end date)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_credit record;
  v_before numeric(12,2);
  v_after numeric(12,2);
  v_reverse numeric(12,2);
  v_reversal_id uuid;
  v_count integer := 0;
  v_total numeric(12,2) := 0;
  v_reversed numeric(12,2) := 0;
  v_unrecovered numeric(12,2) := 0;
begin
  if p_start is null or p_end is null or p_start>p_end or p_end>current_date then
    raise exception 'Provide a valid historical date range';
  end if;
  for v_credit in
    select l.id,l.user_id,l.reference_id,l.amount,l.created_at
    from public.ledger l
    join public.orders o on o.id=l.reference_id
    where l.kind='referral_credit' and l.reference_type='order'
      and l.note='Provider-cost portion credited after successful referred storefront delivery'
      and l.created_at >= p_start::timestamp at time zone 'UTC'
      and l.created_at < (p_end+1)::timestamp at time zone 'UTC'
      and o.payment_status='successful' and o.delivery_status='delivered'
    order by l.user_id,l.created_at,l.id
  loop
    perform pg_advisory_xact_lock(hashtextextended(v_credit.id::text,0));
    if exists(select 1 from public.agent_referral_cost_reversal_audit where original_ledger_id=v_credit.id) then
      continue;
    end if;
    insert into public.wallets(user_id,balance) values(v_credit.user_id,0)
      on conflict(user_id) do nothing;
    select balance into v_before from public.wallets where user_id=v_credit.user_id for update;
    v_reverse:=least(v_credit.amount,greatest(v_before,0));
    v_after:=v_before-v_reverse;
    if v_reverse>0 then
      update public.wallets set balance=v_after,updated_at=now() where user_id=v_credit.user_id;
      v_reversal_id:=gen_random_uuid();
      insert into public.ledger(id,user_id,kind,amount,reference_type,reference_id,idempotency_key,
        balance_before,balance_after,note)
      values(v_reversal_id,v_credit.user_id,'adjustment',-v_reverse,'order',v_credit.reference_id,
        'agent-referral-provider-cost-reversal:'||v_credit.id::text,v_before,v_after,
        'Reversal of provider-cost portion credited after successful referred storefront delivery');
    else
      v_reversal_id:=null;
    end if;
    insert into public.agent_referral_cost_reversal_audit(
      original_ledger_id,reversal_ledger_id,user_id,order_id,original_amount,reversed_amount,
      unrecovered_amount,period_start,period_end
    ) values(v_credit.id,v_reversal_id,v_credit.user_id,v_credit.reference_id,v_credit.amount,
      v_reverse,v_credit.amount-v_reverse,p_start,p_end);
    v_count:=v_count+1;
    v_total:=v_total+v_credit.amount;
    v_reversed:=v_reversed+v_reverse;
    v_unrecovered:=v_unrecovered+(v_credit.amount-v_reverse);
  end loop;
  return jsonb_build_object('credits_processed',v_count,'original_total',v_total,
    'reversed_total',v_reversed,'unrecovered_total',v_unrecovered,
    'period_start',p_start,'period_end',p_end);
end;
$$;
revoke all on function public.admin_reverse_agent_referral_provider_costs(date,date) from public,anon,authenticated;
grant execute on function public.admin_reverse_agent_referral_provider_costs(date,date) to service_role;

create or replace function public.apply_agent_referral_wallet_allocation(p_order_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_base_price numeric(12,2);
  v_margin numeric(12,2);
  v_before numeric(12,2);
  v_after numeric(12,2);
  v_key text;
begin
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or v_order.referred_by_agent_id is null or v_order.payment_status<>'successful'
    or v_order.delivery_status<>'delivered' or v_order.status<>'successful' then
    return false;
  end if;

  select coalesce(nullif(a.details->>'base_price','')::numeric,b.price)
    into v_base_price
    from public.bundles b
    left join lateral (
      select details from public.audit_log
      where entity='order' and entity_id=v_order.id::text
        and action in ('live_checkout_created','wallet_bundle_purchase_created')
        and details->>'agent_id'=v_order.referred_by_agent_id::text
      order by created_at desc limit 1
    ) a on true
    where b.id=v_order.bundle_id;
  v_margin:=greatest(0,round(v_order.price-coalesce(v_base_price,v_order.price),2));
  if v_margin<=0 then return false; end if;

  v_key:='referral-margin:'||v_order.id::text;
  if exists(select 1 from public.ledger where idempotency_key=v_key) then return true; end if;
  insert into public.wallets(user_id,balance) values(v_order.referred_by_agent_id,0)
    on conflict(user_id) do nothing;
  select balance into v_before from public.wallets where user_id=v_order.referred_by_agent_id for update;
  if not found then raise exception 'Agent wallet was not found for storefront margin credit'; end if;
  v_after:=v_before+v_margin;
  update public.wallets set balance=v_after,updated_at=now() where user_id=v_order.referred_by_agent_id;
  insert into public.ledger(user_id,kind,amount,reference_type,reference_id,idempotency_key,
    balance_before,balance_after,note)
  values(v_order.referred_by_agent_id,'referral_credit',v_margin,'order',v_order.id,v_key,
    v_before,v_after,'Agent storefront margin credited after successful referred storefront delivery');
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
  values(null,'agent_referral_margin_credited','order',v_order.id::text,jsonb_build_object(
    'agent_id',v_order.referred_by_agent_id,'credited_amount',v_margin,'sale_price',v_order.price,
    'provider_cost',coalesce(v_base_price,v_order.price),'delivery_status',v_order.delivery_status,
    'wallet_balance_before',v_before,'wallet_balance_after',v_after));
  return true;
end;
$$;
revoke all on function public.apply_agent_referral_wallet_allocation(uuid) from public,anon,authenticated;
grant execute on function public.apply_agent_referral_wallet_allocation(uuid) to service_role;

create or replace function public.trigger_agent_referral_wallet_allocation()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform public.apply_agent_referral_wallet_allocation(new.id);
  return new;
end;
$$;
drop trigger if exists allocate_agent_referral_order_wallet on public.orders;
create trigger allocate_agent_referral_order_wallet
  after update of payment_status,delivery_status,referred_by_agent_id,status on public.orders
  for each row execute function public.trigger_agent_referral_wallet_allocation();
