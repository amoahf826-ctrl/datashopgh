-- Confirmed failed deliveries remain charged until an administrator decides
-- to reprocess the order or issue a refund. Do not credit a referring Agent
-- for a failed storefront delivery; Paystack proceeds, including the checkout
-- surcharge, stay with the merchant until an explicit refund is issued.

create or replace function public.apply_agent_referral_wallet_allocation(p_order_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_base_price numeric(12,2);
  v_credit numeric(12,2);
  v_key text;
  v_before numeric(12,2);
  v_after numeric(12,2);
begin
  select * into v_order from public.orders where id = p_order_id for update;
  if not found or v_order.referred_by_agent_id is null
    or v_order.payment_status <> 'successful' or v_order.delivery_status <> 'delivered' then
    return false;
  end if;

  select coalesce(nullif(a.details->>'base_price', '')::numeric, b.price)
    into v_base_price
    from public.bundles b
    left join lateral (
      select details from public.audit_log
      where entity = 'order' and entity_id = v_order.id::text
        and action in ('live_checkout_created', 'wallet_bundle_purchase_created')
        and details->>'agent_id' = v_order.referred_by_agent_id::text
      order by created_at desc limit 1
    ) a on true
    where b.id = v_order.bundle_id;
  v_credit := least(v_order.price, greatest(0, coalesce(v_base_price, 0)));
  v_key := 'referral-main:' || v_order.id::text;
  if exists (select 1 from public.ledger where idempotency_key = v_key) then return true; end if;

  insert into public.wallets(user_id, balance) values (v_order.referred_by_agent_id, 0)
    on conflict (user_id) do nothing;
  select balance into v_before from public.wallets
    where user_id = v_order.referred_by_agent_id for update;
  if not found then raise exception 'Agent wallet was not found for referral allocation'; end if;
  v_after := v_before + v_credit;
  update public.wallets set balance = v_after, updated_at = now()
    where user_id = v_order.referred_by_agent_id;
  insert into public.ledger(user_id,kind,amount,reference_type,reference_id,idempotency_key,balance_before,balance_after,note)
    values(v_order.referred_by_agent_id,'referral_credit',v_credit,'order',v_order.id,v_key,v_before,v_after,
      'Provider-cost portion credited after successful referred storefront delivery');
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
    values(null,'agent_referral_wallet_allocated','order',v_order.id::text,jsonb_build_object(
      'agent_id',v_order.referred_by_agent_id,'credited_amount',v_credit,
      'delivery_status',v_order.delivery_status,'sale_price',v_order.price,
      'base_price',v_base_price,'profit_amount',greatest(v_order.price-coalesce(v_base_price,v_order.price),0),
      'wallet_balance_before',v_before,'wallet_balance_after',v_after));
  return true;
end;
$$;
revoke all on function public.apply_agent_referral_wallet_allocation(uuid) from public, anon, authenticated;
grant execute on function public.apply_agent_referral_wallet_allocation(uuid) to service_role;

-- Retain unconfirmed Paystack checkouts internally so a late verified webhook
-- can still fulfill them, but never convert an unconfirmed payment into a
-- failed delivery or refund event.
create or replace function public.reject_my_unpaid_checkouts()
returns integer language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in is required' using errcode = '42501'; end if;
  return 0;
end;
$$;
revoke all on function public.reject_my_unpaid_checkouts() from public, anon;
grant execute on function public.reject_my_unpaid_checkouts() to authenticated;

-- A wallet refund only runs through the administrator refund endpoint. Keep
-- the original successful-payment state for accurate order history and make
-- retries safe if a previous response was interrupted after posting the ledger.
create or replace function public.refund_failed_wallet_bundle_order(p_delivery_reference text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_balance numeric(12,2);
  v_refund_key text;
begin
  select * into v_order from public.orders
    where delivery_reference = p_delivery_reference for update;
  if not found then raise exception 'Order not found'; end if;
  if coalesce(v_order.payment_reference, '') not like 'WALLET-%' then
    return jsonb_build_object('refunded', false, 'reason', 'not_wallet_order');
  end if;
  if v_order.payment_status <> 'successful' or v_order.delivery_status <> 'failed' then
    raise exception 'Only a paid order with a confirmed delivery failure can be refunded';
  end if;

  v_refund_key := 'wallet-order-refund:' || v_order.id::text;
  if exists (select 1 from public.ledger where idempotency_key = v_refund_key) then
    select balance into v_balance from public.wallets where user_id = v_order.user_id;
    return jsonb_build_object('refunded', true, 'wallet_balance', v_balance, 'order_id', v_order.id);
  end if;

  update public.wallets set balance = balance + v_order.price, updated_at = now()
    where user_id = v_order.user_id returning balance into v_balance;
  if not found then raise exception 'Wallet account was not found for refund'; end if;
  update public.orders set status = 'failed', delivery_updated_at = now() where id = v_order.id;
  insert into public.ledger(user_id,kind,amount,reference_type,reference_id,idempotency_key)
    values(v_order.user_id,'refund',v_order.price,'order',v_order.id,v_refund_key);
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
    values(null,'wallet_bundle_purchase_refunded','order',v_order.id::text,
      jsonb_build_object('amount',v_order.price,'delivery_reference',p_delivery_reference));
  return jsonb_build_object('refunded', true, 'wallet_balance', v_balance, 'order_id', v_order.id);
end;
$$;
revoke all on function public.refund_failed_wallet_bundle_order(text) from public, anon, authenticated;
grant execute on function public.refund_failed_wallet_bundle_order(text) to service_role;

-- Do not retry or refund an order while a Paystack refund is processing or has
-- completed. A failed refund attempt remains reviewable and may be retried.
create or replace function public.admin_claim_provider_retry(p_order_id uuid,p_provider text,p_actor uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_order public.orders%rowtype; v_bundle public.bundles%rowtype; v_retry_reference text;
begin
  if p_provider not in ('datahub','hubnet') then raise exception 'Invalid provider'; end if;
  if not exists(select 1 from public.profiles where id=p_actor and role in ('admin','super_admin')) then
    raise exception 'Administrator access required' using errcode='42501';
  end if;
  select * into v_order from public.orders where id=p_order_id for update;
  if not found or v_order.is_demo or v_order.payment_status<>'successful' or v_order.delivery_status<>'failed' then
    raise exception 'Only paid orders with a confirmed failed delivery can be retried';
  end if;
  if exists(select 1 from public.ledger where reference_type='order' and reference_id=v_order.id and kind='refund')
    or exists(select 1 from public.order_refunds where order_id=v_order.id and status in ('processing','completed')) then
    raise exception 'This order has an active or completed refund and cannot be resubmitted';
  end if;
  select * into v_bundle from public.bundles where id=v_order.bundle_id;
  if not found then raise exception 'Order plan no longer exists'; end if;
  v_retry_reference := 'DS' || left(replace(gen_random_uuid()::text,'-',''),23);
  update public.orders set delivery_provider=p_provider,delivery_reference=v_retry_reference,
    delivery_status='processing',status='processing',provider_transaction_id=null,delivery_updated_at=now()
    where id=v_order.id;
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
    values(p_actor,'admin_provider_retry_started','order',v_order.id::text,
      jsonb_build_object('previous_provider',v_order.delivery_provider,'provider',p_provider,
        'previous_reference',v_order.delivery_reference,'delivery_reference',v_retry_reference,
        'same_provider_reprocess',v_order.delivery_provider=p_provider));
  return jsonb_build_object('order_id',v_order.id,'reference',v_retry_reference,'phone',v_order.recipient_phone,
    'network',v_bundle.network,'size',v_bundle.size,'category',coalesce(v_bundle.category,''),
    'subcategory',coalesce(v_bundle.subcategory,''));
end;
$$;
revoke all on function public.admin_claim_provider_retry(uuid,text,uuid) from public, anon, authenticated;
grant execute on function public.admin_claim_provider_retry(uuid,text,uuid) to service_role;

-- Dashboard counts and recent orders represent only confirmed payments (plus
-- intentional demo rows), not abandoned/unconfirmed checkout attempts.
create or replace function public.admin_dashboard_summary()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare result jsonb;
begin
  if not public.is_admin() then raise exception 'Administrator access required' using errcode='42501'; end if;
  select jsonb_build_object(
    'customers',(select count(*) from public.profiles p where p.role='customer'),
    'orders',(select count(*) from public.orders o where o.is_demo=true or o.payment_status='successful'),
    'successful',(select count(*) from public.orders o where o.is_demo=false and o.payment_status='successful' and o.status='successful'),
    'pending',(select count(*) from public.orders o where o.is_demo=false and o.payment_status='successful' and o.status in ('pending','processing')),
    'failed',(select count(*) from public.orders o where o.is_demo=false and o.payment_status='successful'
      and (o.status='failed' or o.delivery_status='failed')
      and not exists(select 1 from public.ledger l where l.reference_type='order' and l.reference_id=o.id and l.kind='refund')
      and not exists(select 1 from public.order_refunds r where r.order_id=o.id and r.status in ('processing','completed'))),
    'demo',(select count(*) from public.orders o where o.is_demo=true),
    'wallets',(select coalesce(sum(w.balance),0) from public.wallets w),
    'deposits',(select coalesce(sum(l.amount),0) from public.ledger l where l.kind='deposit' and l.amount>0),
    'purchases',(select coalesce(sum(abs(l.amount)),0) from public.ledger l where l.kind='purchase')-
      (select coalesce(sum(l.amount),0) from public.ledger l where l.kind='refund' and l.reference_type='order')+
      (select coalesce(sum(o.price),0) from public.orders o where o.is_demo=false and o.payment_status='successful'
        and (o.payment_reference is null or o.payment_reference not like 'WALLET-%')),
    'daily',(
      select coalesce(jsonb_agg(jsonb_build_object('day',to_char(days.day,'Mon DD'),'amount',coalesce(daily.amount,0)) order by days.day),'[]'::jsonb)
      from generate_series(current_date-6,current_date,interval '1 day') as days(day)
      left join (select l.created_at::date as day,sum(l.amount) as amount from public.ledger l
        where l.kind='deposit' and l.amount>0 and l.created_at>=current_date-6 group by l.created_at::date) daily
      on daily.day=days.day::date
    ),
    'recent_orders',(
      select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'recipient_phone',o.recipient_phone,'bundle_id',o.bundle_id,
        'size',b.size,'network',b.network,'price',o.price,'status',o.status,'is_demo',o.is_demo,'created_at',o.created_at)
        order by o.created_at desc),'[]'::jsonb)
      from (select * from public.orders where is_demo=true or payment_status='successful' order by created_at desc limit 8) o
      join public.bundles b on b.id=o.bundle_id
    ),
    'recent_customers',(
      select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'email',p.email,'created_at',p.created_at) order by p.created_at desc),'[]'::jsonb)
      from (select * from public.profiles where role='customer' order by created_at desc limit 5) p
    )
  ) into result;
  return result;
end;
$$;
revoke all on function public.admin_dashboard_summary() from public, anon;
grant execute on function public.admin_dashboard_summary() to authenticated;
