-- New installations cannot use legacy settlement while Facturación is pending.
-- An older installation with receipts still needs an explicit reconciled cutover.
create function nuvora_private.activate_cash_with_billing() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if not exists(select from public.payments p where p.laundry_id=new.laundry_id and p.source='manual') then
    insert into nuvora_private.cash_ledger_enabled(laundry_id) values(new.laundry_id) on conflict do nothing;
  end if;
  return new;
end $$;
create trigger enable_cash_with_billing after insert on nuvora_private.billing_enabled
for each row execute function nuvora_private.activate_cash_with_billing();

create function nuvora_private.require_cash_for_new_laundry() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  insert into nuvora_private.cash_ledger_enabled(laundry_id) values(new.id);
  return new;
end $$;
create trigger require_cash_for_new_laundry after insert on public.laundries
for each row execute function nuvora_private.require_cash_for_new_laundry();

create or replace function nuvora_private.cash_ledger_active(shop uuid) returns boolean
language sql stable set search_path='' as $$
  select exists(select from nuvora_private.cash_ledger_enabled c
    join nuvora_private.billing_enabled b using(laundry_id) where c.laundry_id=shop)
$$;

create or replace function nuvora_private.reject_legacy_settlement() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if (new.paid_at is not null or new.payment_method is not null)
    and (exists(select from nuvora_private.billing_enabled where laundry_id=new.laundry_id)
      or exists(select from nuvora_private.cash_ledger_enabled where laundry_id=new.laundry_id)) then
    if tg_op='INSERT' or (old.paid_at,old.payment_method) is distinct from (new.paid_at,new.payment_method) then
      raise exception 'Utiliza Facturación para registrar el cobro';
    end if;
  end if;
  return new;
end $$;

create function nuvora_private.require_cash_activation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if exists(select from nuvora_private.billing_enabled where laundry_id=new.laundry_id)
    and not nuvora_private.cash_ledger_active(new.laundry_id) then
    raise exception 'Caja requiere reconciliación y activación antes de registrar dinero' using errcode='NV005';
  end if;
  return new;
end $$;
create trigger cash_activation_payment before insert on public.payments
for each row when (new.source='manual') execute function nuvora_private.require_cash_activation();
create trigger cash_activation_refund before insert on public.refunds
for each row execute function nuvora_private.require_cash_activation();

create function nuvora_private.cash_check_refund_capacity() returns trigger
language plpgsql security definer set search_path='' as $$
declare turn public.cash_shifts;
begin
  -- The writer already holds this lock through movement_shift, including across methods.
  select * into strict turn from public.cash_shifts
    where (laundry_id,id)=(new.laundry_id,new.shift_id) for update;
  if new.amount>nuvora_private.cash_expected(turn) then
    raise exception 'La devolución supera el efectivo disponible del turno' using errcode='NV005';
  end if;
  return new;
end $$;
create trigger cash_refund_capacity before insert on public.cash_movements
for each row when (new.kind='refund' and new.physical_cash)
execute function nuvora_private.cash_check_refund_capacity();

revoke all on function nuvora_private.activate_cash_with_billing(),nuvora_private.require_cash_for_new_laundry(),
  nuvora_private.require_cash_activation(),nuvora_private.cash_check_refund_capacity() from public,anon,authenticated;

-- A sender can check an outcome independently of their current operational permissions.
-- The close operation and the financial write contend on the same request lock.
create table nuvora_private.cash_request_receipts(
  laundry_id uuid not null,
  actor uuid not null,
  channel text not null check(channel in ('movement','correction')),
  request_key uuid not null,
  fingerprint bytea,
  result jsonb,
  primary key(laundry_id,actor,channel,request_key),
  check((fingerprint is null)=(result is null))
);
alter table nuvora_private.cash_request_receipts enable row level security;
revoke all on nuvora_private.cash_request_receipts from public,anon,authenticated;

create function nuvora_private.lock_cash_request(shop uuid,channel text,attempt uuid) returns void
language sql set search_path='' as $$
  select pg_advisory_xact_lock(hashtextextended('cash-request:'||shop||':'||channel||':'||attempt,0))
$$;

create function nuvora_private.cash_request_state(shop uuid,channel_key text,attempt uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare actor_id uuid:=auth.uid(); receipt nuvora_private.cash_request_receipts; branch_id uuid; doc uuid;
begin
  if actor_id is null or not nuvora_private.account_ready(actor_id) then raise insufficient_privilege; end if;
  if shop is null or attempt is null or channel_key is null or channel_key not in ('movement','correction') then
    raise exception 'La solicitud es inválida' using errcode='NV005';
  end if;

  select * into receipt from nuvora_private.cash_request_receipts
    where (laundry_id,actor,channel,request_key)=(shop,actor_id,channel_key,attempt);
  if found and receipt.result is null then return '{"status":"rejected"}'::jsonb; end if;

  if channel_key='movement' then
    if exists(select from public.cash_movements m
      where (m.laundry_id,m.recorded_by,m.request_id)=(shop,actor_id,attempt)) then
      return '{"status":"confirmed"}'::jsonb;
    end if;
  else
    select f.id,f.branch_id into doc,branch_id from public.refunds f
      where (f.laundry_id,f.refunded_by,f.request_key)=(shop,actor_id,attempt);
    if found then
      return '{"status":"confirmed"}'::jsonb||case
        when public.my_role(shop) in ('owner','manager') and nuvora_private.branch_access(shop,branch_id)
        then jsonb_build_object('document',doc,'branch',branch_id)
        else '{}'::jsonb end;
    end if;
    if receipt.result is not null or exists(select from public.payment_voids v join public.payments p on p.id=v.payment_id
      where (p.laundry_id,v.voided_by,v.request_key)=(shop,actor_id,attempt)) then
      return '{"status":"confirmed"}'::jsonb;
    end if;
  end if;
  return '{"status":"unknown"}'::jsonb;
end $$;

create function nuvora_private.resolve_cash_request(shop uuid,channel_key text,attempt uuid,stop_waiting boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare outcome jsonb;
begin
  outcome:=nuvora_private.cash_request_state(shop,channel_key,attempt);
  if not coalesce(stop_waiting,false) or outcome->>'status'<>'unknown' then return outcome; end if;
  perform nuvora_private.lock_cash_request(shop,channel_key,attempt);
  outcome:=nuvora_private.cash_request_state(shop,channel_key,attempt);
  if outcome->>'status'<>'unknown' then return outcome; end if;
  insert into nuvora_private.cash_request_receipts(laundry_id,actor,channel,request_key)
    values(shop,auth.uid(),channel_key,attempt);
  return '{"status":"rejected"}'::jsonb;
end $$;

create function public.resolve_cash_request(shop uuid,channel_key text,attempt uuid,stop_waiting boolean)
returns jsonb language sql security invoker set search_path='' as $$
  select nuvora_private.resolve_cash_request(shop,channel_key,attempt,stop_waiting)
$$;

alter function nuvora_private.cash_manual_movement(uuid,uuid,uuid,jsonb) rename to post_cash_manual_movement;
create function nuvora_private.cash_manual_movement(shop uuid,branch_key uuid,shift_key uuid,payload jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare attempt uuid:=(payload->>'key')::uuid;
begin
  if auth.uid() is null or not nuvora_private.account_ready(auth.uid()) then raise insufficient_privilege; end if;
  if attempt is null then raise exception 'Falta la clave del movimiento' using errcode='NV005'; end if;
  perform nuvora_private.lock_cash_request(shop,'movement',attempt);
  if nuvora_private.cash_request_state(shop,'movement',attempt)->>'status'='rejected' then
    raise exception 'Esta solicitud de movimiento se cerró sin registrar dinero' using errcode='NV003';
  end if;
  return nuvora_private.post_cash_manual_movement(shop,branch_key,shift_key,payload);
end $$;
create or replace function public.cash_manual_movement(shop uuid,branch_key uuid,shift_key uuid,payload jsonb)
returns uuid language sql security invoker set search_path='' as $$
  select nuvora_private.cash_manual_movement(shop,branch_key,shift_key,payload)
$$;

alter function nuvora_private.confirm_payment_correction(uuid,uuid,text,jsonb) rename to post_payment_correction;
create function nuvora_private.confirm_payment_correction(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor_id uuid:=nuvora_private.billing_actor(shop,branch,true); attempt uuid:=(payload->>'key')::uuid;
  sig bytea; receipt nuvora_private.cash_request_receipts; answer jsonb;
begin
  if attempt is null then raise exception 'Falta la clave de la corrección' using errcode='NV005'; end if;
  perform nuvora_private.lock_cash_request(shop,'correction',attempt);
  sig:=sha256(convert_to(jsonb_build_array(branch,command,(payload->>'payment')::uuid,btrim(payload->>'reason'),
    case when command='refund_item' then jsonb_build_array((payload->>'line')::uuid,
      nuvora_private.billing_money(payload->>'amount'),btrim(payload->>'reference'),
      nullif(payload->>'refund_method',''),nullif(payload->>'cash_shift','')::uuid) end)::text,'UTF8'));
  select * into receipt from nuvora_private.cash_request_receipts
    where (laundry_id,actor,channel,request_key)=(shop,actor_id,'correction',attempt);
  if found then
    if receipt.result is null then raise exception 'Esta solicitud de corrección se cerró sin registrar dinero' using errcode='NV003'; end if;
    if receipt.fingerprint is distinct from sig then raise exception 'La corrección ya se confirmó con otros datos' using errcode='NV003'; end if;
    return receipt.result;
  end if;
  -- A key issued by the previous version can be verified, but cannot be rebound.
  if nuvora_private.cash_request_state(shop,'correction',attempt)->>'status'='confirmed' then
    raise exception 'La corrección ya está confirmada. Consulta su comprobante.' using errcode='NV003';
  end if;
  answer:=nuvora_private.post_payment_correction(shop,branch,command,payload);
  insert into nuvora_private.cash_request_receipts(laundry_id,actor,channel,request_key,fingerprint,result)
    values(shop,actor_id,'correction',attempt,sig,answer);
  return answer;
end $$;

revoke all on function nuvora_private.lock_cash_request(uuid,text,uuid),nuvora_private.cash_request_state(uuid,text,uuid),
  nuvora_private.resolve_cash_request(uuid,text,uuid,boolean),public.resolve_cash_request(uuid,text,uuid,boolean),
  nuvora_private.post_cash_manual_movement(uuid,uuid,uuid,jsonb),nuvora_private.cash_manual_movement(uuid,uuid,uuid,jsonb),
  nuvora_private.post_payment_correction(uuid,uuid,text,jsonb),nuvora_private.confirm_payment_correction(uuid,uuid,text,jsonb)
from public,anon,authenticated;
grant execute on function nuvora_private.resolve_cash_request(uuid,text,uuid,boolean),
  public.resolve_cash_request(uuid,text,uuid,boolean),nuvora_private.cash_manual_movement(uuid,uuid,uuid,jsonb) to authenticated;

create or replace function nuvora_private.cash_movements_read(shop uuid,branch_key uuid,filters jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare actor_role public.staff_role:=public.my_role(shop); answer jsonb; turns jsonb;
  turn_key uuid:=(filters->>'shift')::uuid; summary_key uuid:=(filters->>'summary_shift')::uuid; register_term text:=lower(btrim(filters->>'register'));
  movement_type text:=filters->>'kind'; payment_method text:=filters->>'method';
  start_day date:=(filters->>'from')::date; end_day date:=(filters->>'to')::date;
  skipped int:=coalesce((filters->>'offset')::int,0);
begin
  if filters ? 'request' then
    return nuvora_private.cash_request_state(shop,'movement',(filters->>'request')::uuid);
  end if;
  if auth.uid() is null or actor_role is null or actor_role not in ('owner','manager','cashier')
    or (branch_key is not null and not nuvora_private.branch_access(shop,branch_key)) then raise insufficient_privilege; end if;
  if jsonb_typeof(filters) is distinct from 'object' or skipped not between 0 and 120000
    or length(register_term)>100 or length(movement_type)>30 or length(payment_method)>40
    or (start_day is not null and not isfinite(start_day)) or (end_day is not null and not isfinite(end_day))
    or end_day<start_day then raise exception 'Revisa los filtros de movimientos'; end if;
  turns:=nuvora_private.cash_turn_options(shop,branch_key,null);
  with accessible as materialized (
    select m.id,m.number,m.shift_id,m.branch_id,m.kind,m.direction,m.amount,m.currency,m.method_code,m.physical_cash,
      m.reason,m.reference,m.occurred_at,nuvora_private.cash_member_name(shop,m.recorded_by) recorded_by_name,
      nuvora_private.cash_member_name(shop,m.authorized_by) authorized_by_name,s.number turn_number,coalesce(s.register_name_snapshot,r.name) register,
      coalesce(s.branch_name_snapshot,b.name) branch,p.payment_number,f.receipt_number,
      m.refund_id is not null and not exists(select 1 from public.cash_movements linked where linked.payment_id=m.payment_id
        and linked.laundry_id=m.laundry_id and linked.kind in ('collection','advance')) as historical_origin,
      original.number as compensates, exists(select 1 from public.cash_movements x where x.laundry_id=shop and x.compensates=m.id) compensated,
      actor_role in ('owner','manager') and m.kind in ('manual_in','manual_out') and s.status='open'
        and nuvora_private.cash_responsible_enabled(shop,s.branch_id,s.register_id,s.responsible_id)
        and not exists(select 1 from public.cash_movements x where x.laundry_id=shop and x.compensates=m.id) can_compensate
    from public.cash_movements m join public.cash_shifts s on (s.laundry_id,s.id)=(m.laundry_id,m.shift_id)
    join public.cash_registers r on (r.laundry_id,r.id)=(m.laundry_id,m.register_id)
    join public.branches b on (b.laundry_id,b.id)=(m.laundry_id,m.branch_id)
    left join public.payments p on p.id=m.payment_id
    left join public.refunds f on f.id=m.refund_id
    left join public.cash_movements original on (original.laundry_id,original.id)=(m.laundry_id,m.compensates)
    where m.laundry_id=shop and (branch_key is null or m.branch_id=branch_key) and (turn_key is null or m.shift_id=turn_key)
      and (actor_role<>'cashier' or s.responsible_id=auth.uid())
      and nuvora_private.cash_visible(shop,m.register_id,m.branch_id,actor_role)
      and (filters->>'movement' is null or m.id=(filters->>'movement')::uuid)
      and (nullif(register_term,'') is null or strpos(lower(coalesce(s.register_name_snapshot,r.name)),register_term)>0)
      and (nullif(movement_type,'') is null or m.kind=movement_type)
      and (nullif(payment_method,'') is null or m.method_code=payment_method)
      and (start_day is null or m.occurred_at>=start_day::timestamp at time zone 'America/Santo_Domingo')
      and (end_day is null or m.occurred_at<(end_day+1)::timestamp at time zone 'America/Santo_Domingo')
  ), page as (select * from accessible order by occurred_at desc,number desc offset skipped limit 12),
  summary as (
    select s.id,s.opening_fund,s.currency,
      (select turn->>'register' from jsonb_array_elements(turns->'turns') turn where turn->>'id'=s.id::text) register,
      (select turn->>'branch' from jsonb_array_elements(turns->'turns') turn where turn->>'id'=s.id::text) branch,
      s.number,nuvora_private.cash_expected(s) expected,
      coalesce(sum(m.amount) filter(where m.kind in ('collection','advance') and m.physical_cash),0) cash_receipts,
      coalesce(sum(m.amount) filter(where m.kind in ('collection','advance') and not m.physical_cash),0) electronic_receipts,
      coalesce(sum(m.amount) filter(where m.kind='refund' and m.physical_cash),0) cash_refunds,
      coalesce(sum(m.amount) filter(where m.kind='refund' and not m.physical_cash),0) electronic_refunds,
      coalesce(sum(m.amount) filter(where m.kind in ('collection','advance')),0) gross,
      coalesce(sum(m.amount) filter(where m.kind in ('collection','advance')),0)-
        coalesce(sum(m.amount) filter(where m.kind in ('refund','void')),0) net,
      coalesce(sum(m.amount) filter(where m.kind='manual_in'),0) entries,
      coalesce(sum(m.amount) filter(where m.kind='manual_out'),0) withdrawals,
      coalesce(sum(m.amount) filter(where m.kind='refund'),0) refunded,
      coalesce(sum(m.direction*m.amount) filter(where m.kind in ('compensation','void') and m.physical_cash),0) adjustments,
      coalesce((select jsonb_agg(to_jsonb(k) order by k.method) from (
        select method_code method,sum(amount) filter(where direction=1) incoming,sum(amount) filter(where direction=-1) outgoing
        from public.cash_movements where laundry_id=shop and shift_id=s.id group by method_code
      ) k),'[]') methods
    from public.cash_shifts s left join public.cash_movements m on (m.laundry_id,m.shift_id)=(s.laundry_id,s.id)
    where s.laundry_id=shop and s.id=summary_key
      and exists(select from jsonb_array_elements(turns->'turns') turn where turn->>'id'=summary_key::text) and (branch_key is null or s.branch_id=branch_key)
      and (actor_role<>'cashier' or s.responsible_id=auth.uid()) and nuvora_private.cash_visible(shop,s.register_id,s.branch_id,actor_role)
    group by s.id
  )
  select turns||jsonb_build_object('total',(select count(*) from accessible),
    'rows',coalesce((select jsonb_agg(to_jsonb(r) order by r.occurred_at desc,r.number desc) from page r),'[]'),
    'summary',(select to_jsonb(k) from summary k),
    'history_turns',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'number',s.number,'register',coalesce(s.register_name_snapshot,r.name))
      order by s.number desc) from public.cash_shifts s join public.cash_registers r on (r.laundry_id,r.id)=(s.laundry_id,s.register_id)
      where s.laundry_id=shop and (branch_key is null or s.branch_id=branch_key)
        and (actor_role<>'cashier' or s.responsible_id=auth.uid())
        and nuvora_private.cash_visible(shop,s.register_id,s.branch_id,actor_role)
        and (s.status='open' or exists(select 1 from public.cash_movements m where (m.laundry_id,m.shift_id)=(shop,s.id)))),'[]'),
    'methods',(select jsonb_agg(jsonb_build_object('code',m.code,'name',m.name) order by m.name) from public.payment_methods m))
  into answer;
  return answer;
end $$;

-- Capture the actual payment method label for newly issued refund documents.
alter table public.cash_movements add column method_name text;
create function nuvora_private.capture_cash_method_name() returns trigger
language plpgsql set search_path='' as $$
begin
  select name into new.method_name from public.payment_methods where code=new.method_code;
  return new;
end $$;
create trigger cash_movement_method_name before insert on public.cash_movements
for each row execute function nuvora_private.capture_cash_method_name();
revoke all on function nuvora_private.capture_cash_method_name() from public,anon,authenticated;

create or replace function nuvora_private.correction_documents(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare doc uuid:=(payload->>'id')::uuid; p uuid:=(payload->>'payment')::uuid; result jsonb;
  term text:=left(trim(coalesce(payload->>'search','')),100);
  offset_page integer:=greatest(0,least(coalesce((payload->>'page')::integer,0),100000))*25;
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command in ('credit_notes','credit_document') then
    select coalesce(jsonb_agg(to_jsonb(q) order by q.issued_at desc,q.id),'[]'::jsonb) into result from (
      select n.id,n.document_number as number,'credit' as kind,n.currency,n.total,n.tax_total,n.reason,n.issued_at,
        i.invoice_number as original,i.customer_name_snapshot as customer,i.issuer_snapshot->>'name' as issuer,
        i.issuer_snapshot->>'branch' as branch_name,
        case when doc is not null then (select jsonb_agg(jsonb_build_object('name',l.description_snapshot,'amount',l.total,'tax',l.tax_amount)
          order by l.invoice_item_id) from public.credit_note_items l where l.credit_note_id=n.id) end as lines
      from public.credit_notes n join public.invoices i on i.id=n.invoice_id where n.laundry_id=shop and n.branch_id=$2
        and (doc is null or n.id=doc)
        and (term='' or n.document_number ilike '%'||term||'%' or i.customer_name_snapshot ilike '%'||term||'%')
      order by n.issued_at desc,n.id limit 26 offset offset_page
    ) q;
  else
    select coalesce(jsonb_agg(to_jsonb(q) order by q.issued_at desc,q.id),'[]'::jsonb) into result from (
      select f.id,f.receipt_number as number,'refund' as kind,f.currency,f.amount as total,f.reason,f.refunded_at as issued_at,
        r.snapshot->>'number' as original,r.snapshot->>'customer' as customer,r.snapshot->>'issuer' as issuer,
        r.snapshot->>'branch' as branch_name,coalesce(c.method_name,m.name,i.method_name_snapshot) as method,right(f.reference,4) as reference_suffix
      from public.refunds f join public.payment_receipts r on r.payment_id=f.payment_id
      join public.payment_items i on i.id=f.payment_item_id
      left join public.cash_movements c on c.refund_id=f.id and c.laundry_id=f.laundry_id
      left join public.payment_methods m on m.code=c.method_code
      where f.laundry_id=shop and f.branch_id=$2 and (p is null or f.payment_id=p) and (doc is null or f.id=doc)
        and (term='' or f.receipt_number ilike '%'||term||'%' or r.snapshot->>'customer' ilike '%'||term||'%' or r.snapshot->>'number' ilike '%'||term||'%')
      order by f.refunded_at desc,f.id limit 26 offset offset_page
    ) q;
  end if;
  if command in ('credit_document','refund_document') then
    if doc is null or jsonb_array_length(result)=0 then raise exception 'Documento no disponible'; end if;
    return result->0;
  end if;
  return result;
end $$;
