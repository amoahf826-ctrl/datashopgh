-- Durable, service-only recovery state. A submission is never automatically
-- repeated after an uncertain network outcome.
create table public.bundle_order_recovery (
  order_id uuid primary key references public.orders(id) on delete restrict,
  stage text not null check (stage in ('queued','verifying','submitting','waiting','refund_ready','refund_processing','done','review')),
  hubnet_reference text,
  note text,
  updated_at timestamptz not null default now()
);
alter table public.bundle_order_recovery enable row level security;
revoke all on public.bundle_order_recovery from public, anon, authenticated;
grant all on public.bundle_order_recovery to service_role;
alter table public.order_refunds alter column issued_by drop not null;

-- Serialize provider updates with recovery and ignore stale Hubnet callbacks.
create function public.record_bundle_provider_result(
  p_reference text, p_provider text, p_delivery_status text, p_provider_transaction_id text default null,
  p_confirmed boolean default false, p_direct_rejection boolean default false
) returns void language plpgsql security definer set search_path = '' as $$
declare o public.orders%rowtype;
begin
  if p_provider not in ('hubnet','datahub') or p_delivery_status not in ('processing','delivered','failed','unknown') then
    raise exception 'Invalid provider result';
  end if;
  select * into o from public.orders where delivery_reference=p_reference for update;
  if not found or o.delivery_provider is distinct from p_provider or o.payment_status <> 'successful' or o.is_demo then return; end if;
  if exists(select 1 from public.order_refunds where order_id=o.id and status in ('processing','completed'))
     or exists(select 1 from public.ledger where reference_type='order' and reference_id=o.id and kind='refund') then return; end if;
  if o.delivery_status='delivered' and p_delivery_status <> 'delivered' then return; end if;
  -- An unconfirmed failure is never a reason to recover.
  perform public.update_live_order_delivery(p_reference,p_delivery_status,p_provider_transaction_id);
  if p_delivery_status='delivered' and p_provider='datahub' then
    update public.bundle_order_recovery set stage='done',note='DataHub delivered',updated_at=now() where order_id=o.id and stage in ('submitting','waiting','review');
  end if;
  if not p_confirmed or p_delivery_status <> 'failed' then return; end if;
  if p_provider='hubnet' then
    insert into public.bundle_order_recovery(order_id,stage,hubnet_reference,note)
    values(o.id,'queued',left(o.delivery_reference,12),
      case when p_direct_rejection then 'Direct Hubnet rejection' else 'Confirmed Hubnet status failure' end)
    on conflict(order_id) do update set stage='queued',note=excluded.note,updated_at=now()
      where public.bundle_order_recovery.stage in ('done','review');
  else
    update public.bundle_order_recovery set stage='refund_ready',note='Confirmed DataHub failure',updated_at=now()
      where order_id=o.id and stage in ('submitting','waiting','review');
  end if;
end;
$$;

create function public.claim_bundle_recovery()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.bundle_order_recovery%rowtype; o public.orders%rowtype; b public.bundles%rowtype;
begin
  -- Verification is read-only and can safely be retried after a worker crash.
  update public.bundle_order_recovery set stage='queued',updated_at=now()
    where stage='verifying' and updated_at < now() - interval '5 minutes';
  select q.* into r from public.bundle_order_recovery q join public.orders x on x.id=q.order_id
    where (q.stage='queued' and q.updated_at <= now() - interval '2 minutes') or q.stage='refund_ready'
    order by q.updated_at for update of x skip locked limit 1;
  if not found then return null; end if;
  select * into o from public.orders where id=r.order_id for update;
  select * into r from public.bundle_order_recovery where order_id=o.id for update;
  if not found or o.is_demo or o.payment_status <> 'successful' or o.delivery_status='delivered'
    or exists(select 1 from public.order_refunds where order_id=o.id and status in ('processing','completed'))
    or exists(select 1 from public.ledger where reference_type='order' and reference_id=o.id and kind='refund') then
    update public.bundle_order_recovery set stage='review',note='Order is no longer eligible',updated_at=now() where order_id=r.order_id;
    return jsonb_build_object('skip',true);
  end if;
  select * into b from public.bundles where id=o.bundle_id;
  if r.stage='queued' then
    if o.delivery_provider <> 'hubnet' or o.delivery_status <> 'failed' or not found then
      update public.bundle_order_recovery set stage='review',note='Hubnet order changed',updated_at=now() where order_id=o.id;
      return jsonb_build_object('skip',true);
    end if;
    update public.bundle_order_recovery set stage='verifying',updated_at=now() where order_id=o.id;
    return jsonb_build_object('action','verify','order_id',o.id,'reference',o.delivery_reference,
      'hubnet_reference',r.hubnet_reference,'direct_rejection',r.note='Direct Hubnet rejection',
      'phone',o.recipient_phone,'network',b.network,'size',b.size,'category',b.category,'subcategory',b.subcategory);
  end if;
  if o.delivery_provider <> 'datahub' or o.delivery_status <> 'failed' then
    update public.bundle_order_recovery set stage='review',note='DataHub order changed',updated_at=now() where order_id=o.id;
    return jsonb_build_object('skip',true);
  end if;
  return jsonb_build_object('action','refund','order_id',o.id,'reference',o.delivery_reference);
end;
$$;

-- Switch only after a second Hubnet check or an explicit unaccepted submission.
create function public.start_bundle_fallback(p_order_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare o public.orders%rowtype;
begin
  select * into o from public.orders where id=p_order_id for update;
  if not found or o.delivery_provider <> 'hubnet' or o.delivery_status <> 'failed'
    or o.payment_status <> 'successful' or o.is_demo
    or not exists(select 1 from public.bundle_order_recovery where order_id=o.id and stage='verifying')
    or exists(select 1 from public.order_refunds where order_id=o.id and status in ('processing','completed'))
    or exists(select 1 from public.ledger where reference_type='order' and reference_id=o.id and kind='refund') then return false; end if;
  update public.bundle_order_recovery set stage='submitting',updated_at=now() where order_id=o.id;
  update public.orders set delivery_provider='datahub',provider_transaction_id=null,delivery_status='unknown',
    status='processing',delivery_updated_at=now() where id=o.id;
  insert into public.audit_log(actor_id,action,entity,entity_id,details)
    values(null,'automatic_provider_fallback','order',o.id::text,jsonb_build_object('from','hubnet','to','datahub'));
  return true;
end;
$$;

-- Reserve and post a wallet refund in one transaction. Paystack reservations
-- remain locked until the provider confirms the refund.
create function public.reserve_bundle_recovery_refund(p_order_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare o public.orders%rowtype; v_method text; v_amount numeric(12,2); v_ref text; v_result jsonb;
begin
  select * into o from public.orders where id=p_order_id for update;
  if not found or o.is_demo or o.payment_status <> 'successful' or o.delivery_status <> 'failed'
    or not exists(select 1 from public.bundle_order_recovery where order_id=o.id and stage='refund_ready')
    or exists(select 1 from public.order_refunds where order_id=o.id)
    or exists(select 1 from public.ledger where reference_type='order' and reference_id=o.id and kind='refund') then
    return null;
  end if;
  -- Only known payment reference formats are eligible.
  if o.payment_reference like 'WALLET-%' then
    v_method := 'wallet'; v_amount := o.price;
  elsif o.payment_reference ~ '^DSGH-[A-Fa-f0-9]{32}$' then
    v_method := 'paystack'; v_amount := coalesce(o.charge_amount,o.price);
  else
    update public.bundle_order_recovery set stage='review',note='Unrecognized payment source',updated_at=now() where order_id=o.id;
    return null;
  end if;
  if v_amount is null or v_amount <= 0 then raise exception 'Invalid refund amount'; end if;
  v_ref := case when v_method='paystack' then 'ORDREF-' || replace(o.id::text,'-','') else null end;
  perform set_config('app.bundle_recovery_refund','on',true);
  insert into public.order_refunds(order_id,method,status,amount,provider_reference,issued_by,provider_message)
    values(o.id,v_method,'processing',v_amount,v_ref,null,'Automatic refund after confirmed provider failure');
  if v_method='wallet' then
    v_result := public.refund_failed_wallet_bundle_order(o.delivery_reference);
    if coalesce((v_result->>'refunded')::boolean,false) is not true then raise exception 'Wallet refund failed'; end if;
    update public.order_refunds set status='completed',provider_message='Automatic wallet credit posted',updated_at=now() where order_id=o.id;
    update public.bundle_order_recovery set stage='done',updated_at=now() where order_id=o.id;
  else
    update public.bundle_order_recovery set stage='refund_processing',updated_at=now() where order_id=o.id;
  end if;
  return jsonb_build_object('method',v_method,'amount',v_amount,'payment_reference',o.payment_reference,'refund_reference',v_ref);
end;
$$;

-- Paystack sends the transaction reference and amount in signed refund events.
create function public.record_bundle_paystack_refund(p_transaction text,p_refund text,p_amount bigint,p_state text)
returns void language plpgsql security definer set search_path = '' as $$
declare r public.order_refunds%rowtype; v_order uuid;
begin
  if p_state not in ('processed','failed','needs-attention') then return; end if;
  select o.id into v_order from public.orders o where o.payment_reference=p_transaction for update;
  if not found then return; end if;
  select f.* into r from public.order_refunds f join public.bundle_order_recovery q on q.order_id=f.order_id
    where f.order_id=v_order and f.method='paystack' and f.status='processing'
      and q.stage='refund_processing' and round(f.amount*100)=p_amount
      and (coalesce(p_refund,'')='' or f.provider_reference=p_refund) for update of f;
  if not found then return; end if;
  update public.order_refunds set status=case when p_state='processed' then 'completed'
    when p_state='failed' then 'failed' else 'processing' end,
    provider_message='Paystack refund ' || p_state,updated_at=now() where id=r.id;
  update public.bundle_order_recovery set stage=case when p_state='processed' then 'done'
    when p_state='failed' then 'review' else 'refund_processing' end,
    note='Paystack refund ' || p_state,updated_at=now() where order_id=v_order;
end;
$$;

create function public.guard_bundle_recovery_actions()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_order uuid;
begin
  if tg_table_name='order_refunds' then
    v_order := new.order_id;
    perform 1 from public.orders where id=v_order for update;
    if coalesce(current_setting('app.bundle_recovery_refund',true),'') <> 'on'
      and exists(select 1 from public.bundle_order_recovery where order_id=v_order
        and stage in ('queued','verifying','submitting','waiting','refund_ready','refund_processing')) then
      raise exception 'Automatic order recovery is active';
    end if;
  elsif new.delivery_reference is distinct from old.delivery_reference then
    if exists(select 1 from public.bundle_order_recovery where order_id=old.id
      and stage in ('queued','verifying','submitting','waiting','refund_ready','refund_processing')) then
      raise exception 'Automatic order recovery is active';
    end if;
  end if;
  return new;
end;
$$;
create trigger guard_bundle_recovery_refund before insert on public.order_refunds
  for each row execute function public.guard_bundle_recovery_actions();
create trigger guard_bundle_recovery_retry before update of delivery_reference on public.orders
  for each row execute function public.guard_bundle_recovery_actions();

create function public.mark_bundle_recovery(p_order_id uuid,p_stage text,p_note text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_stage not in ('queued','waiting','review','done') then raise exception 'Invalid recovery stage'; end if;
  update public.bundle_order_recovery set stage=p_stage,note=left(p_note,300),updated_at=now()
    where order_id=p_order_id and (stage='submitting' or (stage='verifying' and p_stage in ('queued','review','done'))
      or (stage='refund_ready' and p_stage='review'));
end;
$$;

revoke all on function public.record_bundle_provider_result(text,text,text,text,boolean,boolean),
  public.claim_bundle_recovery(),public.start_bundle_fallback(uuid),public.reserve_bundle_recovery_refund(uuid),
  public.mark_bundle_recovery(uuid,text,text),public.record_bundle_paystack_refund(text,text,bigint,text),
  public.guard_bundle_recovery_actions() from public,anon,authenticated;
grant execute on function public.record_bundle_provider_result(text,text,text,text,boolean,boolean),
  public.claim_bundle_recovery(),public.start_bundle_fallback(uuid),public.reserve_bundle_recovery_refund(uuid),
  public.mark_bundle_recovery(uuid,text,text),public.record_bundle_paystack_refund(text,text,bigint,text) to service_role;

select cron.schedule('bundle-order-recovery','*/2 * * * *', $job$
  select net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name='provider_sync_project_url') || '/functions/v1/bundle-order-recovery',
    headers := jsonb_build_object('Content-Type','application/json',
      'apikey',(select decrypted_secret from vault.decrypted_secrets where name='provider_sync_anon_key'),
      'x-provider-status-sync-secret',(select decrypted_secret from vault.decrypted_secrets where name='provider_status_sync_cron_secret')),
    body := '{}'::jsonb, timeout_milliseconds := 55000
  );
$job$);


