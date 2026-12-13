-- Activation is explicit per reconciled laundry, as in the financial ledger cutover.
create table nuvora_private.cash_ledger_enabled(
  laundry_id uuid primary key references public.laundries,
  enabled_at timestamptz not null default clock_timestamp()
);
revoke all on nuvora_private.cash_ledger_enabled from public,anon,authenticated;

alter table public.cash_shifts add constraint cash_shift_full_scope
  unique(laundry_id,id,register_id,branch_id,currency);
alter table public.payments add constraint cash_payment_scope unique(laundry_id,branch_id,currency,id);
alter table public.refunds add constraint cash_refund_scope unique(laundry_id,branch_id,currency,id,payment_id,payment_item_id);

create table public.cash_movements (
  id uuid primary key default gen_random_uuid(), number bigint generated always as identity unique,
  laundry_id uuid not null, shift_id uuid not null, register_id uuid not null, branch_id uuid not null, currency text not null,
  kind text not null check(kind in ('collection','advance','refund','manual_in','manual_out','compensation','void')),
  direction smallint not null check(direction in (-1,1)),
  amount numeric not null check(amount>0 and amount<=99999999999999.99 and scale(amount)<=2),
  method_code text not null references public.payment_methods(code), physical_cash boolean not null,
  payment_id uuid, payment_item_id uuid, refund_id uuid, compensates uuid,
  request_id uuid, request_fingerprint jsonb,
  recorded_by uuid not null, authorized_by uuid,
  reason text not null check(char_length(btrim(reason)) between 3 and 500),
  reference text check(char_length(reference)<=120),
  occurred_at timestamptz not null default clock_timestamp(),
  unique(laundry_id,id), unique(laundry_id,request_id), unique(refund_id), unique(compensates),
  foreign key(laundry_id,shift_id,register_id,branch_id,currency)
    references public.cash_shifts(laundry_id,id,register_id,branch_id,currency),
  foreign key(laundry_id,branch_id,currency,payment_id) references public.payments(laundry_id,branch_id,currency,id),
  foreign key(payment_id,payment_item_id) references public.payment_items(payment_id,id),
  foreign key(laundry_id,branch_id,currency,refund_id,payment_id,payment_item_id) references public.refunds(laundry_id,branch_id,currency,id,payment_id,payment_item_id),
  foreign key(laundry_id,compensates) references public.cash_movements(laundry_id,id),
  foreign key(laundry_id,recorded_by) references public.memberships(laundry_id,user_id),
  foreign key(laundry_id,authorized_by) references public.memberships(laundry_id,user_id),
  check(physical_cash=(method_code='cash')),
  check((kind in ('collection','advance','refund','void'))=(payment_id is not null and payment_item_id is not null)),
  check((kind='refund')=(refund_id is not null)),
  check((kind in ('compensation','void'))=(compensates is not null)),
  check((kind in ('manual_in','manual_out','compensation'))=(request_id is not null and request_fingerprint is not null)),
  check((kind in ('collection','advance','manual_in') and direction=1)
    or (kind in ('refund','manual_out','void') and direction=-1) or kind='compensation')
);
create unique index cash_movements_payment_component on public.cash_movements(payment_item_id) where kind in ('collection','advance');
create index cash_movements_shift on public.cash_movements(laundry_id,shift_id,number desc);
create index cash_movements_branch on public.cash_movements(laundry_id,branch_id,occurred_at desc,number desc);
create index cash_movements_payment_lookup on public.cash_movements(laundry_id,payment_id);
alter table public.cash_movements enable row level security;
revoke all on public.cash_movements from public,anon,authenticated;

create function nuvora_private.cash_ledger_active(shop uuid) returns boolean
language sql stable set search_path='' as $$
  select exists(select 1 from nuvora_private.cash_ledger_enabled where laundry_id=shop)
$$;

-- The existing financial dispatcher takes the tenant ledger lock first. Cash-only writes
-- never request that lock. The shared row order is account, membership, branch, seat, register, shift.
create function nuvora_private.movement_shift(shop uuid,branch_key uuid,amount_currency text,requested uuid,supervise boolean)
returns public.cash_shifts language plpgsql set search_path='' as $$
declare actor uuid:=auth.uid(); actor_role public.staff_role; candidate public.cash_shifts; candidates uuid[];
begin
  actor_role:=public.my_role(shop);
  if actor is null or actor_role is null or actor_role not in ('owner','manager','cashier')
    or (supervise and actor_role='cashier') or not nuvora_private.branch_access(shop,branch_key) then raise insufficient_privilege; end if;
  select array_agg(s.id order by s.number) into candidates
  from public.cash_shifts s join public.cash_registers r on (r.laundry_id,r.id)=(s.laundry_id,s.register_id)
  join public.branches b on (b.laundry_id,b.id)=(s.laundry_id,s.branch_id)
  where s.laundry_id=shop and s.branch_id=branch_key and s.status='open' and r.active and b.active
    and (amount_currency is null or s.currency=amount_currency)
    and (requested is null or s.id=requested) and (actor_role<>'cashier' or s.responsible_id=actor)
    and nuvora_private.cash_visible(shop,r.id,s.branch_id,actor_role)
    and nuvora_private.cash_responsible_enabled(shop,s.branch_id,s.register_id,s.responsible_id);
  if coalesce(cardinality(candidates),0)=0 then
    raise exception 'Abre o selecciona un turno de caja autorizado en esta sucursal y moneda' using errcode='NV005';
  end if;
  if cardinality(candidates)<>1 then raise exception 'Selecciona la caja y el turno que procesarán la operación' using errcode='NV005'; end if;
  select * into strict candidate from public.cash_shifts where id=candidates[1];
  perform 1 from auth.users u where u.id in (actor,candidate.responsible_id) order by u.id for share;
  perform 1 from public.memberships m where m.laundry_id=shop and m.user_id in (actor,candidate.responsible_id) order by m.user_id for share;
  perform 1 from public.branches b where (b.laundry_id,b.id)=(shop,branch_key) and b.active for share;
  if not found then raise exception 'La sucursal está inactiva' using errcode='NV005'; end if;
  perform 1 from public.membership_branches a where (a.laundry_id,a.branch_id)=(shop,branch_key)
    and a.user_id in (actor,candidate.responsible_id) order by a.user_id for share;
  perform 1 from public.cash_registers r where (r.laundry_id,r.id,r.branch_id)=(shop,candidate.register_id,branch_key) and r.active for update;
  if not found then raise exception 'La caja ya no está activa' using errcode='NV005'; end if;
  select * into strict candidate from public.cash_shifts where id=candidate.id for update;
  actor_role:=public.my_role(shop);
  if actor_role is null or actor_role not in ('owner','manager','cashier') or (supervise and actor_role='cashier')
    or (actor_role='cashier' and candidate.responsible_id<>actor)
    or not nuvora_private.cash_visible(shop,candidate.register_id,branch_key,actor_role) then raise insufficient_privilege; end if;
  if candidate.status<>'open' or not nuvora_private.cash_responsible_enabled(shop,branch_key,candidate.register_id,candidate.responsible_id)
    then raise exception 'El turno se cerró o requiere supervisión' using errcode='NV005'; end if;
  return candidate;
end $$;

create function nuvora_private.cash_expected(s public.cash_shifts) returns numeric
language sql stable set search_path='' as $$
  select s.opening_fund+coalesce(sum(m.direction*m.amount) filter(where m.physical_cash),0)
  from public.cash_movements m where m.laundry_id=s.laundry_id and m.shift_id=s.id
$$;

create function nuvora_private.cash_record_movement() returns trigger
language plpgsql security definer set search_path='' as $$
declare p public.payments; s public.cash_shifts; prior public.cash_movements;
  requested uuid:=nullif(current_setting('nuvora.cash_shift',true),'')::uuid;
  refund_method text:=nullif(current_setting('nuvora.cash_refund_method',true),'');
  actual_method text; movement_kind text;
begin
  if tg_table_name='payment_receipts' then
    select * into strict p from public.payments where id=new.payment_id;
    if not nuvora_private.cash_ledger_active(p.laundry_id) then return new; end if;
    if p.source<>'manual' then raise exception 'Los cobros históricos se conservan sin asignación a Caja'; end if;
    if p.recorded_by is distinct from auth.uid() then raise insufficient_privilege; end if;
    s:=nuvora_private.movement_shift(p.laundry_id,p.branch_id,p.currency,requested,false);
    movement_kind:=case when new.snapshot->>'advance'='true' then 'advance' else 'collection' end;
    insert into public.cash_movements(laundry_id,shift_id,register_id,branch_id,currency,kind,direction,
      amount,method_code,physical_cash,payment_id,payment_item_id,recorded_by,reason)
    select p.laundry_id,s.id,s.register_id,s.branch_id,s.currency,movement_kind,1,i.amount,m.code,m.code='cash',p.id,i.id,auth.uid(),
      case when movement_kind='advance' then 'Anticipo recibido' else 'Cobro recibido' end
    from public.payment_items i join public.payment_methods m on m.id=i.payment_method_id where i.payment_id=p.id;
    if not found then raise exception 'El cobro no tiene componentes monetarios'; end if;
  elsif tg_table_name='refunds' then
    if not nuvora_private.cash_ledger_active(new.laundry_id) then return new; end if;
    if new.refunded_by is distinct from auth.uid() then raise insufficient_privilege; end if;
    if refund_method is not null then
      select code into actual_method from public.payment_methods where code=refund_method and active;
      if not found then raise exception 'Método de devolución no disponible'; end if;
    else
      select m.code into strict actual_method from public.payment_items i join public.payment_methods m on m.id=i.payment_method_id
        where (i.payment_id,i.id)=(new.payment_id,new.payment_item_id);
    end if;
    s:=nuvora_private.movement_shift(new.laundry_id,new.branch_id,new.currency,requested,true);
    insert into public.cash_movements(laundry_id,shift_id,register_id,branch_id,currency,kind,direction,
      amount,method_code,physical_cash,payment_id,payment_item_id,refund_id,recorded_by,authorized_by,reason)
    values(new.laundry_id,s.id,s.register_id,s.branch_id,s.currency,'refund',-1,new.amount,actual_method,actual_method='cash',
      new.payment_id,new.payment_item_id,new.id,auth.uid(),auth.uid(),new.reason);
  else
    select * into strict p from public.payments where id=new.payment_id;
    if not nuvora_private.cash_ledger_active(p.laundry_id) then return new; end if;
    if new.voided_by is distinct from auth.uid() then raise insufficient_privilege; end if;
    -- An administrative void corrects a receipt that never occurred. Keep each original
    -- component and append its inverse in the originating turn. Historical unlinked voids have no cash effect.
    for prior in select * from public.cash_movements m where m.laundry_id=p.laundry_id and m.payment_id=p.id
      and m.kind in ('collection','advance') order by m.number loop
      s:=nuvora_private.movement_shift(p.laundry_id,p.branch_id,p.currency,prior.shift_id,true);
      insert into public.cash_movements(laundry_id,shift_id,register_id,branch_id,currency,kind,direction,
        amount,method_code,physical_cash,payment_id,payment_item_id,compensates,recorded_by,authorized_by,reason)
      values(prior.laundry_id,s.id,s.register_id,s.branch_id,s.currency,'void',-1,prior.amount,prior.method_code,prior.physical_cash,
        p.id,prior.payment_item_id,prior.id,auth.uid(),auth.uid(),new.reason);
    end loop;
  end if;
  return new;
end $$;
create trigger cash_receipt_money after insert on public.payment_receipts
for each row execute function nuvora_private.cash_record_movement();
create trigger cash_refund_money after insert on public.refunds
for each row execute function nuvora_private.cash_record_movement();
create trigger cash_void_money after insert on public.payment_voids
for each row execute function nuvora_private.cash_record_movement();

create function nuvora_private.cash_require_payment_movements() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if nuvora_private.cash_ledger_active(new.laundry_id) and
    (select coalesce(sum(m.amount),0) from public.cash_movements m where m.laundry_id=new.laundry_id
      and m.payment_id=new.id and m.kind in ('collection','advance')) is distinct from new.amount then
    raise exception 'El cobro debe conciliar con sus movimientos de caja';
  end if;
  return null;
end $$;
create constraint trigger cash_payment_reconciled after insert on public.payments deferrable initially deferred
  for each row execute function nuvora_private.cash_require_payment_movements();

create function nuvora_private.cash_guard_shift_finish() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if old.status='open' and new.status='finished' and exists(select 1 from public.cash_movements m
      where m.laundry_id=old.laundry_id and m.shift_id=old.id)
    then raise exception 'El turno contiene movimientos y requiere un cierre financiero'; end if;
  return new;
end $$;
create trigger cash_block_provisional_finish before update of status on public.cash_shifts
  for each row execute function nuvora_private.cash_guard_shift_finish();

create function nuvora_private.cash_immutable_movement() returns trigger
language plpgsql set search_path='' as $$
begin
  raise exception 'Los movimientos confirmados se corrigen mediante compensaciones';
end $$;
create trigger cash_movements_immutable before update or delete on public.cash_movements
  for each row execute function nuvora_private.cash_immutable_movement();

revoke all on function nuvora_private.cash_ledger_active(uuid),nuvora_private.movement_shift(uuid,uuid,text,uuid,boolean),
  nuvora_private.cash_expected(public.cash_shifts),nuvora_private.cash_record_movement(),
  nuvora_private.cash_require_payment_movements(),nuvora_private.cash_guard_shift_finish(),nuvora_private.cash_immutable_movement()
  from public,anon,authenticated;

do $$
declare prior text;
begin
  select pg_get_expr(conbin,conrelid) into strict prior from pg_constraint
  where conrelid='public.audit_log'::regclass and conname='audit_log_action_check';
  alter table public.audit_log drop constraint audit_log_action_check;
  execute format('alter table public.audit_log add constraint audit_log_action_check check ((%s) or action=''cash_movement_recorded'')',prior);
end $$;

create function nuvora_private.cash_movement_audit() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.append_audit(new.laundry_id,new.branch_id,new.recorded_by,'cash_movement_recorded',new.id,
    jsonb_build_object('shift',new.shift_id,'kind',new.kind));
  return new;
end $$;
create trigger cash_audit_movement after insert on public.cash_movements
  for each row execute function nuvora_private.cash_movement_audit();

create function nuvora_private.cash_turn_options(shop uuid, branch_key uuid, curr text)
returns jsonb language sql stable set search_path='' as $$
  select jsonb_build_object('enabled',nuvora_private.cash_ledger_active(shop),
    'methods',(select jsonb_agg(jsonb_build_object('code',m.code,'name',m.name,'requires_reference',m.requires_reference) order by m.name) from public.payment_methods m where m.active),'turns',
    coalesce(jsonb_agg(jsonb_build_object('id',s.id,'number',s.number,'register',r.name,'branch',b.name,
      'branch_id',b.id,'currency',s.currency,'expected',nuvora_private.cash_expected(s)) order by b.name,r.name,s.number),'[]'))
  from public.cash_shifts s
  join public.cash_registers r on (r.laundry_id,r.id)=(s.laundry_id,s.register_id)
  join public.branches b on (b.laundry_id,b.id)=(s.laundry_id,s.branch_id)
  cross join lateral (select public.my_role(shop) as role) a
  where s.laundry_id=shop and (branch_key is null or s.branch_id=branch_key)
    and (curr is null or s.currency=curr) and s.status='open' and r.active and b.active
    and a.role in ('owner','manager','cashier') and (a.role<>'cashier' or s.responsible_id=auth.uid())
    and nuvora_private.cash_visible(shop,s.register_id,s.branch_id,a.role)
    and nuvora_private.cash_responsible_enabled(shop,s.branch_id,s.register_id,s.responsible_id)
$$;

create function nuvora_private.cash_manual_movement(shop uuid,branch_key uuid,shift_key uuid,payload jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); action text:=payload->>'kind'; value numeric;
  why text:=btrim(payload->>'reason'); ref text:=nullif(btrim(payload->>'reference'),'');
  idem uuid:=(payload->>'key')::uuid; old_key uuid:=(payload->>'compensates')::uuid;
  signature jsonb; recorded public.cash_movements; original public.cash_movements; s public.cash_shifts;
  movement_sign smallint; new_id uuid;
begin
  if public.my_role(shop) is null or public.my_role(shop) not in ('owner','manager')
    or not nuvora_private.branch_access(shop,branch_key) then raise insufficient_privilege; end if;
  if not nuvora_private.cash_ledger_active(shop) then raise exception 'El libro de Caja todavía no está habilitado'; end if;
  if action is null or action not in ('manual_in','manual_out','compensation') or idem is null or shift_key is null
    or coalesce(length(why),0) not between 3 and 500 or length(ref)>120 or (action='compensation')<>(old_key is not null)
    then raise exception 'Completa los datos y el motivo del movimiento'; end if;
  if action='compensation' then
    select * into original from public.cash_movements where (laundry_id,branch_id,shift_id,id)=(shop,branch_key,shift_key,old_key)
      and kind in ('manual_in','manual_out');
    if not found then raise exception 'Selecciona una entrada o retiro manual del turno'; end if;
    value:=original.amount;
    movement_sign:=-original.direction;
  else
    value:=nuvora_private.billing_money(payload->>'amount');
    movement_sign:=case when action='manual_in' then 1 else -1 end;
  end if;
  signature:=jsonb_build_array(shift_key,action,value,why,ref,old_key,actor);
  select * into recorded from public.cash_movements where laundry_id=shop and request_id=idem;
  if found then
    if recorded.request_fingerprint is distinct from signature then raise exception 'Clave de operación reutilizada' using errcode='NV003'; end if;
    return recorded.id;
  end if;
  s:=nuvora_private.movement_shift(shop,branch_key,null,shift_key,true);
  select * into recorded from public.cash_movements where laundry_id=shop and request_id=idem;
  if found then
    if recorded.request_fingerprint is distinct from signature then raise exception 'Clave de operación reutilizada' using errcode='NV003'; end if;
    return recorded.id;
  end if;
  if old_key is not null and exists(select 1 from public.cash_movements where compensates=old_key) then
    raise exception 'El movimiento ya fue compensado';
  end if;
  if movement_sign=-1 and value>nuvora_private.cash_expected(s) then raise exception 'El retiro supera el efectivo esperado del turno'; end if;
  insert into public.cash_movements(laundry_id,shift_id,register_id,branch_id,currency,kind,direction,
    amount,method_code,physical_cash,recorded_by,authorized_by,reason,reference,request_id,request_fingerprint,compensates)
  values(shop,s.id,s.register_id,s.branch_id,s.currency,action,movement_sign,value,'cash',true,actor,actor,why,ref,idem,signature,old_key)
  returning id into new_id;
  return new_id;
exception when unique_violation then
  select * into recorded from public.cash_movements where laundry_id=shop and request_id=idem;
  if found and recorded.request_fingerprint=signature then return recorded.id; end if;
  if found then raise exception 'Clave de operación reutilizada' using errcode='NV003'; end if;
  raise;
end $$;

create function nuvora_private.cash_movements_read(shop uuid,branch_key uuid,filters jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare actor_role public.staff_role:=public.my_role(shop); answer jsonb; turns jsonb;
  turn_key uuid:=(filters->>'shift')::uuid; register_term text:=lower(btrim(filters->>'register'));
  movement_type text:=filters->>'kind'; payment_method text:=filters->>'method';
  start_day date:=(filters->>'from')::date; end_day date:=(filters->>'to')::date;
  skipped int:=coalesce((filters->>'offset')::int,0);
begin
  if auth.uid() is null or actor_role is null or actor_role not in ('owner','manager','cashier')
    or (branch_key is not null and not nuvora_private.branch_access(shop,branch_key)) then raise insufficient_privilege; end if;
  if filters ? 'request' then
    select jsonb_build_object('status','confirmed','id',m.id) into answer
      from public.cash_movements m where m.laundry_id=shop and m.recorded_by=auth.uid()
        and m.request_id=(filters->>'request')::uuid and nuvora_private.cash_visible(shop,m.register_id,m.branch_id,actor_role);
    return coalesce(answer,'{"status":"unknown"}'::jsonb);
  end if;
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
    select s.id,s.opening_fund,s.currency,nuvora_private.cash_expected(s) expected,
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
    where s.laundry_id=shop and s.id=coalesce(turn_key,case when jsonb_array_length(turns->'turns')=1
      then (turns#>>'{turns,0,id}')::uuid end) and (branch_key is null or s.branch_id=branch_key)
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
create function public.cash_movements_read(shop uuid,branch_key uuid,filters jsonb) returns jsonb
language sql stable security invoker set search_path='' as $$
  select nuvora_private.cash_movements_read(shop,branch_key,filters)
$$;
create function public.cash_manual_movement(shop uuid,branch_key uuid,shift_key uuid,payload jsonb) returns uuid
language sql security invoker set search_path='' as $$
  select nuvora_private.cash_manual_movement(shop,branch_key,shift_key,payload)
$$;

revoke all on function nuvora_private.cash_movement_audit(),nuvora_private.cash_turn_options(uuid,uuid,text),
  nuvora_private.cash_manual_movement(uuid,uuid,uuid,jsonb),nuvora_private.cash_movements_read(uuid,uuid,jsonb),
  public.cash_manual_movement(uuid,uuid,uuid,jsonb),public.cash_movements_read(uuid,uuid,jsonb) from public,anon,authenticated;
grant execute on function nuvora_private.cash_manual_movement(uuid,uuid,uuid,jsonb),nuvora_private.cash_movements_read(uuid,uuid,jsonb),
  public.cash_manual_movement(uuid,uuid,uuid,jsonb),public.cash_movements_read(uuid,uuid,jsonb) to authenticated;


create function nuvora_private.cash_receipt_context(shop uuid,pid uuid) returns jsonb
language plpgsql stable set search_path='' as $$
declare details jsonb;
begin
  select case when nuvora_private.cash_visible(shop,m.register_id,m.branch_id,public.my_role(shop))
    then jsonb_build_object('cash_register',coalesce(s.register_name_snapshot,r.name),'cash_shift_number',s.number)
    else '{}'::jsonb end into details
  from public.cash_movements m join public.cash_shifts s on (s.laundry_id,s.id)=(m.laundry_id,m.shift_id)
  join public.cash_registers r on (r.laundry_id,r.id)=(m.laundry_id,m.register_id)
  where m.laundry_id=shop and m.payment_id=pid and m.kind in ('collection','advance') limit 1;
  return coalesce(details,'{"cash_historical":true}'::jsonb);
end $$;
revoke all on function nuvora_private.cash_receipt_context(uuid,uuid) from public,anon,authenticated;

create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare answer jsonb; previous_shift text; previous_method text; context_shift uuid; original_method text; linked_shift uuid; linked_method text; operation_id uuid;
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command='cash_turns' then
    perform nuvora_private.billing_actor(shop,branch);
    return nuvora_private.cash_turn_options(shop,branch,nullif(payload->>'currency',''));
  end if;
  if command in ('collect','collect_batch','apply_funds','draft','draft_discard','draft_review','draft_discount',
    'draft_update_terms','draft_catalog_apply','draft_catalog_authorize','draft_catalog_remove','draft_coupon_apply','draft_coupon_remove','draft_promotion_exclude','draft_promotion_restore','issue','credit_line','credit_batch','refund_item','void_payment','tax_save','collection_status','collection_close') then
    perform nuvora_private.lock_billing_ledger(shop);
  end if;
  if command in ('collect','collect_batch') and exists(
    select from nuvora_private.closed_collection_attempts
    where laundry_id=shop and request_key=(payload->>'key')::uuid
  ) then raise exception 'Esta operación se cerró sin registrar un cobro' using errcode='NV003'; end if;
  if command in ('collect','collect_batch','refund_item','void_payment') and nuvora_private.cash_ledger_active(shop) then
    context_shift:=nullif(payload->>'cash_shift','')::uuid;
    previous_shift:=current_setting('nuvora.cash_shift',true);
    previous_method:=current_setting('nuvora.cash_refund_method',true);
    perform set_config('nuvora.cash_shift',coalesce(context_shift::text,''),true);
    perform set_config('nuvora.cash_refund_method',case when command='refund_item' then coalesce(payload->>'refund_method','') else '' end,true);
  end if;
  answer:=case
    when command in ('sales_metrics','sales_history','sales_due','sales_advance') then nuvora_private.sales_billing(shop,branch,command,payload)
    when command in ('collection_status','collection_close') then nuvora_private.recover_collection(shop,branch,command,payload)
    when command in ('collect_batch','apply_funds') then nuvora_private.allocate_billing_batch(shop,branch,command,payload)
    when command in ('batch_targets','funds') then nuvora_private.billing_batch_options(shop,branch,command,payload)
    when command='orders' then nuvora_private.billing_orders_with_status(shop,branch,payload)
    when command='collect' then nuvora_private.collect_reviewed_order(shop,branch,payload)
    when command in ('tax_access','tax_services','tax_save') then nuvora_private.configure_service_tax(shop,branch,command,payload)
    when command in ('draft','draft_discard') then nuvora_private.change_invoice_draft(shop,branch,command,payload)
    when command in ('draft_review','draft_discount','draft_update_terms','draft_catalog_apply','draft_catalog_authorize','draft_catalog_remove','draft_coupon_apply','draft_coupon_remove','draft_promotion_exclude','draft_promotion_restore','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command='credit_batch' then to_jsonb(nuvora_private.issue_credit_batch(shop,branch,payload))
    when command in ('refund_item','void_payment') then nuvora_private.confirm_payment_correction(shop,branch,command,payload)
    when command in ('credit_notes','credit_document','refund_documents','refund_document')
      then nuvora_private.correction_documents(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end;
  if command in ('collect','collect_batch','refund_item','void_payment') and nuvora_private.cash_ledger_active(shop) then
    perform set_config('nuvora.cash_shift',coalesce(previous_shift,''),true);
    perform set_config('nuvora.cash_refund_method',coalesce(previous_method,''),true);
    if command in ('collect','collect_batch') then
      operation_id:=(answer->>'id')::uuid;
      select m.shift_id into linked_shift from public.cash_movements m
        where m.laundry_id=shop and m.payment_id=operation_id and m.kind in ('collection','advance') limit 1;
    elsif command='refund_item' then
      operation_id:=(answer#>>'{}')::uuid;
      select m.shift_id, m.method_code into linked_shift,linked_method from public.cash_movements m where m.laundry_id=shop and m.refund_id=operation_id;
      original_method:=nullif(payload->>'refund_method','');
      if found and original_method is not null and linked_method<>original_method then
        raise exception 'La devolución ya se confirmó con otro método' using errcode='NV003';
      end if;
    end if;
    if command in ('collect','collect_batch','refund_item') and linked_shift is not null
      and context_shift is not null and linked_shift<>context_shift then
      raise exception 'La operación ya se confirmó en otro turno' using errcode='NV003';
    end if;
    if command in ('collect','collect_batch') and operation_id is not null then
      answer:=answer||nuvora_private.cash_receipt_context(shop,operation_id);
    end if;
  end if;
  if nuvora_private.cash_ledger_active(shop) then
    if command='receipt' and answer->>'id' is not null then
      answer:=answer||nuvora_private.cash_receipt_context(shop,(answer->>'id')::uuid);
    elsif command='collection_status' and answer#>>'{receipt,id}' is not null then
      answer:=jsonb_set(answer,'{receipt}',(answer->'receipt')||nuvora_private.cash_receipt_context(shop,(answer#>>'{receipt,id}')::uuid));
    end if;
  end if;
  return answer;
end $$;
revoke execute on function nuvora_private.bill_operations(uuid,uuid,text,jsonb) from authenticated;

-- There is no historical backfill. Activation in the target environment happens with
-- this migration after reconciling the existing ledger and is limited to billing-enabled laundries.

do $$
begin
  if exists(select 1 from public.payments p join nuvora_private.billing_enabled e using(laundry_id)
    where p.source='manual' and p.amount is distinct from
      (select sum(i.amount) from public.payment_items i where i.payment_id=p.id))
    then raise exception 'Hay cobros con un desglose inconsistente. Revisa el libro antes de activar Caja'; end if;
  if exists(select 1 from public.refunds r join nuvora_private.billing_enabled e using(laundry_id)
    join public.payment_items i on (i.payment_id,i.id)=(r.payment_id,r.payment_item_id)
    group by i.id,i.amount having sum(r.amount)>i.amount)
    then raise exception 'Hay devoluciones superiores al componente de origen'; end if;
end $$;

insert into nuvora_private.cash_ledger_enabled(laundry_id)
select laundry_id from nuvora_private.billing_enabled on conflict do nothing;