-- Give Agent partner API voucher purchases request-level idempotency so a
-- retried request cannot debit twice or submit the same voucher purchase twice.
create table if not exists public.agent_partner_voucher_api_requests (
  agent_id uuid not null references public.agent_accounts(user_id) on delete cascade,
  idempotency_key uuid not null,
  request_hash text not null,
  order_id uuid not null unique references public.result_checker_orders(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(agent_id,idempotency_key)
);
alter table public.agent_partner_voucher_api_requests enable row level security;
revoke all on public.agent_partner_voucher_api_requests from public,anon,authenticated;
grant all on public.agent_partner_voucher_api_requests to service_role;

create or replace function public.agent_partner_create_voucher_order(
  p_agent_id uuid,p_voucher_type text,p_phone text,p_quantity integer,p_idempotency_key uuid
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_hash text;
  v_existing public.agent_partner_voucher_api_requests%rowtype;
  v_order public.result_checker_orders%rowtype;
  v_created jsonb;
  v_wallet_balance numeric(12,2);
  v_reference text;
begin
  if p_agent_id is null or p_idempotency_key is null or p_voucher_type is null
    or p_phone is null or p_quantity is null
    or upper(coalesce(p_voucher_type,'')) not in ('BECE','WASSCE')
    or p_phone !~ '^0[0-9]{9}$' or p_quantity not between 1 and 100 then
    raise exception 'Enter a valid voucher type, phone, quantity, and idempotency key';
  end if;
  if not exists(select 1 from public.agent_accounts a where a.user_id=p_agent_id and a.is_active and a.deleted_at is null) then
    raise exception 'An active Agent account is required';
  end if;
  v_hash:=upper(p_voucher_type)||'|'||p_phone||'|'||p_quantity::text;
  perform pg_advisory_xact_lock(hashtextextended(p_agent_id::text||':'||p_idempotency_key::text,0));

  select * into v_existing from public.agent_partner_voucher_api_requests
    where agent_id=p_agent_id and idempotency_key=p_idempotency_key;
  if found then
    if v_existing.request_hash<>v_hash then
      raise exception 'This idempotency key was already used for a different voucher request';
    end if;
    select * into v_order from public.result_checker_orders where id=v_existing.order_id;
    select balance into v_wallet_balance from public.wallets where user_id=p_agent_id;
    return jsonb_build_object('order_id',v_order.id,'status',v_order.status,'duplicate',true,
      'voucher_type',v_order.voucher_type,'recipient_phone',v_order.recipient_phone,
      'quantity',v_order.quantity,'total_amount',v_order.total_amount,
      'wallet_balance',v_wallet_balance,'vouchers',v_order.vouchers);
  end if;

  v_reference:='RCW-'||replace(gen_random_uuid()::text,'-','');
  v_created:=public.create_result_checker_wallet_order(
    p_agent_id,upper(p_voucher_type),p_phone,p_quantity,v_reference
  );
  select * into v_order from public.result_checker_orders where id=(v_created->>'order_id')::uuid;
  insert into public.agent_partner_voucher_api_requests(agent_id,idempotency_key,request_hash,order_id)
    values(p_agent_id,p_idempotency_key,v_hash,v_order.id);
  return v_created||jsonb_build_object('status',v_order.status,'duplicate',false,
    'voucher_type',v_order.voucher_type,'recipient_phone',v_order.recipient_phone,
    'quantity',v_order.quantity,'vouchers',v_order.vouchers);
end;
$$;
revoke all on function public.agent_partner_create_voucher_order(uuid,text,text,integer,uuid) from public,anon,authenticated;
grant execute on function public.agent_partner_create_voucher_order(uuid,text,text,integer,uuid) to service_role;
