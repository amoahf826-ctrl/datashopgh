-- Remove only settled orders without dependent records. Ledger entries are retained.
create or replace function public.admin_order_range_cleanup(p_start date,p_end date,p_execute boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; fk record; blocked boolean; found_ref boolean; total integer:=0; removed integer:=0; skipped integer:=0;
begin
  if not public.is_admin() then raise exception 'Administrator access required' using errcode='42501'; end if;
  if p_start is null or p_end is null or p_end<p_start then raise exception 'Invalid date range'; end if;
  for r in select id,status,delivery_status,payment_status from public.orders
    where created_at >= (p_start::timestamp at time zone 'UTC') and created_at < ((p_end+1)::timestamp at time zone 'UTC')
    order by id for update
  loop
    total:=total+1;
    blocked:=coalesce(r.status not in ('successful','failed'),true)
      or coalesce(r.delivery_status not in ('delivered','failed'),true)
      or coalesce(r.payment_status<>'successful',true);
    if not blocked then
      for fk in select n.nspname,c.relname,a.attname from pg_catalog.pg_constraint k
        join pg_catalog.pg_class c on c.oid=k.conrelid join pg_catalog.pg_namespace n on n.oid=c.relnamespace
        join pg_catalog.pg_attribute a on a.attrelid=k.conrelid and a.attnum=k.conkey[1]
        where k.contype='f' and k.confrelid='public.orders'::regclass
      loop
        execute format('select exists(select 1 from %I.%I where %I=$1)',fk.nspname,fk.relname,fk.attname) into found_ref using r.id;
        if found_ref then blocked:=true; exit; end if;
      end loop;
    end if;
    if blocked then skipped:=skipped+1;
    else
      if p_execute then delete from public.orders where id=r.id; end if;
      removed:=removed+1;
    end if;
  end loop;
  if p_execute then insert into public.audit_log(actor_id,action,entity,entity_id,details)
    values(auth.uid(),'admin_order_range_cleanup','order_range',p_start::text,jsonb_build_object('start',p_start,'end',p_end,'removed',removed,'skipped',skipped)); end if;
  return jsonb_build_object('total',total,'eligible',removed,'skipped',skipped,'deleted',case when p_execute then removed else 0 end);
end; $$;
revoke all on function public.admin_order_range_cleanup(date,date,boolean) from public,anon;
grant execute on function public.admin_order_range_cleanup(date,date,boolean) to authenticated;
