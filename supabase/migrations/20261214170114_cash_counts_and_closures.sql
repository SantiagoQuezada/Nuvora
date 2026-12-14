-- A pending close is a substate of an open shift. The existing unique indexes
-- therefore continue reserving both the register and the responsible person.
create table nuvora_private.cash_close_requests (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null, shift_id uuid not null, register_id uuid not null, branch_id uuid not null, currency text not null,
  actor uuid not null, actor_name text not null, requested_at timestamptz not null default clock_timestamp(),
  expected numeric not null, ledger_revision bigint not null,
  status text not null default 'pending' check(status in ('pending','cancelled','closed')),
  unique(laundry_id,shift_id,id),
  foreign key(laundry_id,shift_id,register_id,branch_id,currency)
    references public.cash_shifts(laundry_id,id,register_id,branch_id,currency),
  foreign key(laundry_id,actor) references public.memberships(laundry_id,user_id)
);
create unique index cash_one_pending_close on nuvora_private.cash_close_requests(laundry_id,shift_id) where status='pending';

create table nuvora_private.cash_counts (
  id uuid primary key default gen_random_uuid(), number bigint generated always as identity unique,
  laundry_id uuid not null, shift_id uuid not null, register_id uuid not null, branch_id uuid not null, currency text not null,
  request_id uuid, responsible uuid not null, actor uuid not null, actor_name text not null,
  denominations jsonb not null, expected numeric not null, counted numeric not null check(counted>=0),
  difference numeric generated always as (counted-expected) stored,
  ledger_revision bigint not null, counted_at timestamptz not null default clock_timestamp(),
  notes text, justification text,
  unique(laundry_id,shift_id,request_id,id), unique(laundry_id,shift_id,id), unique(request_id),
  foreign key(laundry_id,shift_id,register_id,branch_id,currency)
    references public.cash_shifts(laundry_id,id,register_id,branch_id,currency),
  foreign key(laundry_id,shift_id,request_id) references nuvora_private.cash_close_requests(laundry_id,shift_id,id),
  foreign key(laundry_id,responsible) references public.memberships(laundry_id,user_id),
  foreign key(laundry_id,actor) references public.memberships(laundry_id,user_id)
);

create table nuvora_private.cash_count_reviews (
  laundry_id uuid not null, shift_id uuid not null, count_id uuid primary key,
  supervisor uuid not null, supervisor_name text not null,
  resolution text not null check(length(resolution) between 3 and 500),
  reviewed_at timestamptz not null default clock_timestamp(),
  foreign key(laundry_id,shift_id,count_id) references nuvora_private.cash_counts(laundry_id,shift_id,id),
  foreign key(laundry_id,supervisor) references public.memberships(laundry_id,user_id)
);
alter table nuvora_private.cash_count_reviews enable row level security;
revoke all on nuvora_private.cash_count_reviews from public,anon,authenticated;
create trigger immutable_cash_count_review before update or delete on nuvora_private.cash_count_reviews
for each row execute function nuvora_private.cash_immutable_movement();

create table nuvora_private.cash_closures (
  id uuid primary key default gen_random_uuid(), number bigint generated always as identity unique,
  laundry_id uuid not null, shift_id uuid not null, register_id uuid not null, branch_id uuid not null, currency text not null,
  request_id uuid not null, count_id uuid not null, supervisor uuid not null,
  closed_at timestamptz not null default clock_timestamp(), resolution text, snapshot jsonb not null,
  unique(laundry_id,shift_id), unique(laundry_id,id),
  foreign key(laundry_id,shift_id,register_id,branch_id,currency)
    references public.cash_shifts(laundry_id,id,register_id,branch_id,currency),
  foreign key(laundry_id,shift_id,request_id,count_id) references nuvora_private.cash_counts(laundry_id,shift_id,request_id,id),
  foreign key(laundry_id,supervisor) references public.memberships(laundry_id,user_id)
);

alter table nuvora_private.cash_close_requests enable row level security;
alter table nuvora_private.cash_counts enable row level security;
alter table nuvora_private.cash_closures enable row level security;
revoke all on nuvora_private.cash_close_requests,nuvora_private.cash_counts,nuvora_private.cash_closures from public,anon,authenticated;

create trigger immutable_cash_count before update or delete on nuvora_private.cash_counts
for each row execute function nuvora_private.cash_immutable_movement();
create trigger immutable_cash_closure before update or delete on nuvora_private.cash_closures
for each row execute function nuvora_private.cash_immutable_movement();

alter table nuvora_private.cash_request_receipts drop constraint cash_request_receipts_channel_check,
  add constraint cash_request_receipts_channel_check check(channel in ('movement','correction','expense','closure'));

do $$
declare previous text;
begin
  select pg_get_expr(conbin,conrelid) into strict previous from pg_constraint
    where conrelid='public.audit_log'::regclass and conname='audit_log_action_check';
  alter table public.audit_log drop constraint audit_log_action_check;
  execute format('alter table public.audit_log add constraint audit_log_action_check check ((%s) or action in
    (''cash_count_confirmed'',''cash_count_reviewed'',''cash_close_requested'',''cash_close_cancelled'',''cash_close_confirmed'',''cash_post_close_correction''))',previous);
end $$;

create function nuvora_private.cash_denominations(currency_code text) returns numeric[]
language sql immutable set search_path='' as $$
  select case currency_code
    when 'DOP' then array[1,5,10,20,25,50,100,200,500,1000,2000]::numeric[]
    when 'USD' then array[0.01,0.05,0.10,0.25,0.50,1,2,5,10,20,50,100]
    when 'EUR' then array[0.01,0.02,0.05,0.10,0.20,0.50,1,2,5,10,20,50,100,200,500]
    when 'BOB' then array[0.10,0.20,0.50,1,2,5,10,20,50,100,200]
    when 'PEN' then array[0.10,0.20,0.50,1,2,5,10,20,50,100,200]
  end
$$;

create function nuvora_private.cash_close_pending(shop uuid,turn uuid) returns boolean
language sql stable set search_path='' as $$
  select exists(select from nuvora_private.cash_close_requests r where (r.laundry_id,r.shift_id,r.status)=(shop,turn,'pending'))
$$;

-- Same shared lock order as movement_shift. A supervisor can act while the
-- original responsible person is disabled, without acquiring new permissions for them.
create function nuvora_private.cash_lock_for_closing(shop uuid,turn uuid) returns public.cash_shifts
language plpgsql set search_path='' as $$
declare s public.cash_shifts; sender uuid:=auth.uid(); staff public.staff_role;
begin
  if sender is null or coalesce(public.my_role(shop)::text,'') not in ('owner','manager','cashier') then
    raise insufficient_privilege;
  end if;
  select * into s from public.cash_shifts where (laundry_id,id)=(shop,turn);
  if not found then raise insufficient_privilege; end if;
  perform 1 from auth.users u where u.id in (sender,s.responsible_id) order by u.id for share;
  perform 1 from public.memberships m where m.laundry_id=shop and m.user_id in (sender,s.responsible_id) order by m.user_id for share;
  perform 1 from public.branches b where (b.laundry_id,b.id)=(shop,s.branch_id) for share;
  perform 1 from public.membership_branches a where (a.laundry_id,a.branch_id)=(shop,s.branch_id)
    and a.user_id in (sender,s.responsible_id) order by a.user_id for share;
  perform 1 from public.cash_registers r where (r.laundry_id,r.id)=(shop,s.register_id) for update;
  select * into strict s from public.cash_shifts where (laundry_id,id)=(shop,turn) for update;
  staff:=public.my_role(shop);
  if coalesce(staff::text,'') not in ('owner','manager','cashier')
    or not nuvora_private.cash_visible(shop,s.register_id,s.branch_id,staff)
    or (staff='cashier' and (s.responsible_id<>sender
      or not nuvora_private.cash_responsible_enabled(shop,s.branch_id,s.register_id,s.responsible_id))) then
    raise insufficient_privilege;
  end if;
  return s;
end $$;

create function nuvora_private.cash_closure_command(shop uuid,turn uuid,op text,payload jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare sender uuid:=auth.uid(); key uuid:=(payload->>'key')::uuid; s public.cash_shifts; staff public.staff_role;
  receipt nuvora_private.cash_request_receipts; sig bytea; result_id uuid;
  count_key uuid:=(payload->>'count')::uuid; request_key uuid:=(payload->>'close')::uuid; pending nuvora_private.cash_close_requests;
  final_count nuvora_private.cash_counts; denominations numeric[]; input jsonb:=payload->'counts';
  denomination numeric; quantity numeric; item record; counted numeric:=0; expected numeric; ledger_revision bigint;
  notes text:=nullif(btrim(payload->>'notes'),''); why text:=nullif(btrim(payload->>'reason'),'');
  rollup jsonb; register_label text; branch_label text; actor_label text; closed_at timestamptz;
begin
  if sender is null or not nuvora_private.account_ready(sender) then raise insufficient_privilege; end if;
  if shop is null or turn is null or key is null or coalesce(op,'') not in ('control','request','final','cancel','confirm','review')
    or length(notes)>500 or length(why)>500 then
    raise exception 'Revisa los datos del arqueo o cierre' using errcode='NV005';
  end if;
  sig:=sha256(convert_to(jsonb_build_array(turn,op,request_key,input,notes,why,count_key)::text,'UTF8'));
  perform nuvora_private.lock_cash_request(shop,'closure',key);
  select * into receipt from nuvora_private.cash_request_receipts x
    where (x.laundry_id,x.actor,x.channel,x.request_key)=(shop,sender,'closure',key);
  if found then
    if receipt.result is null or receipt.fingerprint is distinct from sig then
      raise exception 'La solicitud se cerró o está vinculada a otros datos' using errcode='NV003';
    end if;
    -- A revoked sender may recover status through resolve_cash_request.
    if coalesce(public.my_role(shop)::text,'') not in ('owner','manager','cashier')
      or not exists(select from public.cash_shifts x where (x.laundry_id,x.id)=(shop,turn)
        and nuvora_private.cash_visible(shop,x.register_id,x.branch_id,public.my_role(shop))
        and (public.my_role(shop)<>'cashier' or x.responsible_id=sender)) then raise insufficient_privilege; end if;
    return (receipt.result->>'id')::uuid;
  end if;
  s:=nuvora_private.cash_lock_for_closing(shop,turn);
  staff:=public.my_role(shop);
  if s.status<>'open' and op<>'review' then raise exception 'El turno ya está finalizado' using errcode='NV005'; end if;
  select * into pending from nuvora_private.cash_close_requests r
    where (r.laundry_id,r.shift_id,r.status)=(shop,turn,'pending');
  if op in ('control','request') and pending.id is not null then
    raise exception 'Ya existe una solicitud de cierre pendiente' using errcode='NV005';
  end if;
  if op in ('final','cancel','confirm') and (pending.id is null or pending.id is distinct from request_key) then
    raise exception 'Esta solicitud de cierre ya no está vigente' using errcode='NV005';
  end if;
  if op in ('confirm','review') and staff not in ('owner','manager') then raise insufficient_privilege; end if;
  if op='cancel' and staff='cashier' and pending.actor<>sender then raise insufficient_privilege; end if;

  actor_label:=nuvora_private.cash_member_name(shop,sender);
  expected:=nuvora_private.cash_expected(s);
  select coalesce(max(m.number),0) into ledger_revision from public.cash_movements m where (m.laundry_id,m.shift_id)=(shop,turn);
  if op in ('request','control','final') then
    denominations:=nuvora_private.cash_denominations(s.currency);
    if denominations is null then raise exception 'No hay denominaciones configuradas para esta moneda' using errcode='NV005'; end if;
  end if;
  if op='review' then
    if coalesce(length(why),0)<3 then raise exception 'Justifica y autoriza la diferencia del arqueo' using errcode='NV005'; end if;
    select * into final_count from nuvora_private.cash_counts c where (c.laundry_id,c.shift_id,c.id)=(shop,turn,count_key)
      and c.request_id is null and c.difference<>0;
    if not found or exists(select from nuvora_private.cash_count_reviews r where r.count_id=count_key) then
      raise exception 'El arqueo no tiene una diferencia pendiente de revisión' using errcode='NV005';
    end if;
    insert into nuvora_private.cash_count_reviews(laundry_id,shift_id,count_id,supervisor,supervisor_name,resolution)
      values(shop,turn,count_key,sender,actor_label,why);
    result_id:=count_key;
  elsif op='request' then
    insert into nuvora_private.cash_close_requests(laundry_id,shift_id,register_id,branch_id,currency,actor,actor_name,expected,ledger_revision)
    values(shop,turn,s.register_id,s.branch_id,s.currency,sender,actor_label,expected,ledger_revision) returning id into result_id;
  elsif op='cancel' then
    if coalesce(length(why),0)<3 then raise exception 'Indica un motivo para cancelar el cierre' using errcode='NV005'; end if;
    update nuvora_private.cash_close_requests set status='cancelled' where id=pending.id;
    result_id:=pending.id;
  elsif op in ('control','final') then
    if jsonb_typeof(input) is distinct from 'object' then raise exception 'Completa el conteo de efectivo' using errcode='NV005'; end if;
    if (select count(*) from jsonb_each(input))<>cardinality(denominations) then
      raise exception 'El conteo debe incluir todas las denominaciones de la moneda' using errcode='NV005';
    end if;
    for item in select * from jsonb_each(input) loop
      select value into denomination from unnest(denominations) value where trim_scale(value)::text=item.key;
      if not found or jsonb_typeof(item.value)<>'number' or (item.value#>>'{}') !~ '^(0|[1-9][0-9]{0,8})$' then
        raise exception 'Usa cantidades enteras no negativas y denominaciones de la moneda del turno' using errcode='NV005';
      end if;
      quantity:=(item.value#>>'{}')::numeric;
      counted:=counted+denomination*quantity;
    end loop;
    if op='final' and (pending.expected,pending.ledger_revision) is distinct from (expected,ledger_revision) then
      raise exception 'El saldo cambió. Cancela la solicitud e inicia un nuevo cierre' using errcode='NV005';
    end if;
    -- The final count is immutable. For a mismatch discovered by a blind count the
    -- supervisor must supply the justification and resolution before confirmation.
    insert into nuvora_private.cash_counts(laundry_id,shift_id,register_id,branch_id,currency,request_id,responsible,actor,actor_name,
      denominations,expected,counted,ledger_revision,notes,justification)
    values(shop,turn,s.register_id,s.branch_id,s.currency,pending.id,s.responsible_id,sender,actor_label,input,expected,counted,ledger_revision,notes,why)
    returning id into result_id;
  else
    select * into final_count from nuvora_private.cash_counts c where c.request_id=pending.id;
    if not found then raise exception 'Confirma el arqueo final antes de cerrar el turno' using errcode='NV005'; end if;
    if (expected,ledger_revision) is distinct from (final_count.expected,final_count.ledger_revision)
      or (expected,ledger_revision) is distinct from (pending.expected,pending.ledger_revision) then
      raise exception 'El saldo cambió. Inicia un cierre con un conteo nuevo' using errcode='NV005';
    end if;
    if final_count.difference<>0 and coalesce(length(why),0)<3 then
      raise exception 'Justifica y autoriza administrativamente la diferencia' using errcode='NV005';
    end if;
    select coalesce(jsonb_agg(to_jsonb(t) order by t.kind,t.method_code,t.direction,t.method_name),'[]') into rollup from (
      select m.kind,m.method_code,m.method_name,m.direction,sum(m.amount) amount
      from public.cash_movements m where (m.laundry_id,m.shift_id)=(shop,turn)
      group by m.kind,m.method_code,m.method_name,m.direction
    ) t;
    select coalesce(s.register_name_snapshot,r.name),coalesce(s.branch_name_snapshot,b.name)
      into register_label,branch_label from public.cash_registers r join public.branches b
      on (b.laundry_id,b.id)=(r.laundry_id,r.branch_id) where (r.laundry_id,r.id)=(shop,s.register_id);
    closed_at:=clock_timestamp();
    insert into nuvora_private.cash_closures(laundry_id,shift_id,register_id,branch_id,currency,request_id,count_id,supervisor,closed_at,resolution,snapshot)
    values(shop,turn,s.register_id,s.branch_id,s.currency,pending.id,final_count.id,sender,closed_at,why,
      jsonb_build_object('shift_number',s.number,'register',register_label,'branch',branch_label,'opening_fund',s.opening_fund,
        'opened_at',s.opened_at,'responsible_id',s.responsible_id,'responsible',s.responsible_name,'requested_at',pending.requested_at,
        'requester_id',pending.actor,'requester',pending.actor_name,'counter',final_count.actor_name,
        'supervisor',actor_label,'expected',expected,'counted',final_count.counted,'difference',final_count.difference,'movements',rollup))
    returning id into result_id;
    update public.cash_shifts set status='finished',finished_at=closed_at,finished_by=sender,
      finished_by_name=actor_label,finish_reason=left(coalesce(why,'Cierre definitivo'),300)
      where id=turn;
    update nuvora_private.cash_close_requests set status='closed' where id=pending.id;
  end if;
  perform nuvora_private.append_audit(shop,s.branch_id,sender,case op
    when 'request' then 'cash_close_requested' when 'cancel' then 'cash_close_cancelled'
    when 'confirm' then 'cash_close_confirmed' when 'review' then 'cash_count_reviewed' else 'cash_count_confirmed' end,result_id,
    jsonb_build_object('shift',turn,'close',coalesce(pending.id,case when op='request' then result_id end),
      'operation',op,'revision',ledger_revision,'reason',why));
  insert into nuvora_private.cash_request_receipts(laundry_id,actor,channel,request_key,fingerprint,result)
    values(shop,sender,'closure',key,sig,jsonb_build_object('id',result_id));
  return result_id;
end $$;

create function public.cash_closure_command(shop uuid,turn uuid,op text,payload jsonb) returns uuid
language sql set search_path='' as $$
  select nuvora_private.cash_closure_command(shop,turn,op,payload)
$$;

-- Administrative reversals recorded after definitive closing have their own ledger.
-- Monetary recoveries and refunds continue to use cash_movements in the actual turn.
alter table public.cash_movements add constraint cash_correction_origin_scope
  unique(laundry_id,shift_id,branch_id,currency,id);

create table nuvora_private.cash_post_close_corrections (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null, shift_id uuid not null, branch_id uuid not null, currency text not null,
  original_movement uuid not null unique, payment_id uuid references public.payment_voids(payment_id),
  disbursement_id uuid unique references public.expense_disbursements(id),
  amount numeric not null check(amount>0 and scale(amount)<=2), method_name text not null,
  actor uuid not null, actor_name text not null, reason text not null, corrected_at timestamptz not null default clock_timestamp(),
  check((payment_id is null)<>(disbursement_id is null)),
  foreign key(laundry_id,shift_id) references nuvora_private.cash_closures(laundry_id,shift_id),
  foreign key(laundry_id,shift_id,branch_id,currency,original_movement)
    references public.cash_movements(laundry_id,shift_id,branch_id,currency,id),
  foreign key(laundry_id,actor) references public.memberships(laundry_id,user_id)
);
create index cash_post_close_by_shift on nuvora_private.cash_post_close_corrections(laundry_id,shift_id,corrected_at);
alter table nuvora_private.cash_post_close_corrections enable row level security;
revoke all on nuvora_private.cash_post_close_corrections from public,anon,authenticated;
create trigger immutable_cash_post_close before update or delete on nuvora_private.cash_post_close_corrections
for each row execute function nuvora_private.cash_immutable_movement();

create function nuvora_private.cash_record_post_close(original public.cash_movements, payment uuid, disbursement uuid, why text)
returns void language plpgsql set search_path='' as $$
declare id_value uuid; sender uuid:=auth.uid();
begin
  insert into nuvora_private.cash_post_close_corrections(laundry_id,shift_id,branch_id,currency,original_movement,
    payment_id,disbursement_id,amount,method_name,actor,actor_name,reason)
  values(original.laundry_id,original.shift_id,original.branch_id,original.currency,original.id,payment,disbursement,
    original.amount,coalesce(original.method_name,original.method_code),sender,nuvora_private.cash_member_name(original.laundry_id,sender),why)
  returning id into id_value;
  perform nuvora_private.append_audit(original.laundry_id,original.branch_id,sender,'cash_post_close_correction',id_value,
    jsonb_build_object('origin',original.id,'shift',original.shift_id,'payment',payment,'disbursement',disbursement,'amount',original.amount));
end $$;

create or replace function nuvora_private.cash_guard_shift_finish() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if exists(select from nuvora_private.cash_closures c where (c.laundry_id,c.shift_id)=(old.laundry_id,old.id)) then
    if tg_op='UPDATE' and old.status='open' and new.status='finished' then return new; end if;
    raise exception 'El turno cerrado definitivamente es inmutable' using errcode='NV005';
  end if;
  if tg_op='DELETE' then
    if nuvora_private.cash_close_pending(old.laundry_id,old.id) then
      raise exception 'El turno tiene un cierre pendiente' using errcode='NV005';
    end if;
    return old;
  end if;
  if old.status='open' and new.status='finished' and (nuvora_private.cash_close_pending(old.laundry_id,old.id)
      or exists(select from public.cash_movements m where (m.laundry_id,m.shift_id)=(old.laundry_id,old.id))) then
    raise exception 'El turno contiene movimientos y requiere un cierre financiero';
  end if;
  return new;
end $$;
drop trigger cash_block_provisional_finish on public.cash_shifts;
create trigger cash_block_provisional_finish before update or delete on public.cash_shifts
for each row execute function nuvora_private.cash_guard_shift_finish();

create function nuvora_private.cash_guard_new_movement() returns trigger
language plpgsql security definer set search_path='' as $$
declare s public.cash_shifts;
begin
  select * into strict s from public.cash_shifts where (laundry_id,id)=(new.laundry_id,new.shift_id) for update;
  if s.status<>'open' or nuvora_private.cash_close_pending(s.laundry_id,s.id) then
    raise exception 'El turno tiene un cierre pendiente o ya terminó' using errcode='NV005';
  end if;
  return new;
end $$;
create trigger cash_guard_new_movement before insert on public.cash_movements
for each row execute function nuvora_private.cash_guard_new_movement();

create function nuvora_private.cash_closure_read(shop uuid,branch_key uuid,section text,filters jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare sender uuid:=auth.uid(); staff public.staff_role:=public.my_role(shop);
  start_day date:=(filters->>'from')::date; end_day date:=(filters->>'to')::date;
  register_term text:=lower(btrim(coalesce(filters->>'register','')));
  responsible_term text:=lower(btrim(coalesce(filters->>'responsible','')));
  outcome text:=coalesce(filters->>'result','');
  doc uuid:=(filters->>'id')::uuid;
  row_offset integer:=greatest(0,least(coalesce((filters->>'offset')::integer,0),1000000));
  answer jsonb;
begin
  if sender is null or coalesce(staff::text,'') not in ('owner','manager','cashier')
    or (branch_key is not null and not nuvora_private.branch_access(shop,branch_key)) then raise insufficient_privilege; end if;
  if start_day>end_day or coalesce(section,'') not in ('counts','closures') then
    raise exception 'Revisa los filtros del historial de Caja' using errcode='NV005';
  end if;
  with scope as (
    select s.*,coalesce(s.register_name_snapshot,r.name) register,coalesce(s.branch_name_snapshot,b.name) branch
    from public.cash_shifts s join public.cash_registers r on (r.laundry_id,r.id)=(s.laundry_id,s.register_id)
    join public.branches b on (b.laundry_id,b.id)=(s.laundry_id,s.branch_id)
    where s.laundry_id=shop and (branch_key is null or s.branch_id=branch_key)
      and nuvora_private.cash_visible(shop,s.register_id,s.branch_id,staff)
      and (staff<>'cashier' or s.responsible_id=sender)
  ), history as (
    select c.id,c.counted_at occurred_at,c.difference,s.branch,s.register,s.responsible_name,s.number shift_number,s.currency,
      to_jsonb(c)||jsonb_build_object('close_status',q.status,
        'review',case when review.count_id is not null then jsonb_build_object('supervisor',review.supervisor_name,
          'date',review.reviewed_at,'resolution',review.resolution) end) detail
    from scope s join nuvora_private.cash_counts c on (c.laundry_id,c.shift_id)=(shop,s.id)
    left join nuvora_private.cash_close_requests q on q.id=c.request_id
    left join nuvora_private.cash_count_reviews review on review.count_id=c.id where section='counts'
    union all
    select c.id,c.closed_at,k.difference,c.snapshot->>'branch',c.snapshot->>'register',c.snapshot->>'responsible',s.number,s.currency,
      jsonb_build_object('number',c.number,'snapshot',c.snapshot,'resolution',c.resolution,'closed_at',c.closed_at,
        'adjustments',case when doc=c.id and staff in ('owner','manager') then coalesce((
          select jsonb_agg(jsonb_build_object('id',a.id,'amount',a.amount,'method',a.method_name,'actor',a.actor_name,'reason',a.reason,
            'date',a.corrected_at,'payment',a.payment_id,'disbursement',a.disbursement_id,'origin',a.original_movement)
            order by a.corrected_at,a.id) from nuvora_private.cash_post_close_corrections a
          where (a.laundry_id,a.shift_id)=(shop,s.id)),'[]') end)
    from scope s join nuvora_private.cash_closures c on (c.laundry_id,c.shift_id)=(shop,s.id)
    join nuvora_private.cash_counts k on k.id=c.count_id where section='closures'
  )
  select jsonb_build_object('supervisor',staff in ('owner','manager'),
    'turns',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'number',s.number,'register',s.register,'branch',s.branch,
      'currency',s.currency,'responsible',s.responsible_name,'denominations',nuvora_private.cash_denominations(s.currency),
      'close',r.id,'requested_at',r.requested_at,'can_cancel',staff in ('owner','manager') or r.actor=sender,
      'count',case when c.id is null then null else jsonb_build_object('expected',c.expected,'counted',c.counted,
        'difference',c.difference,'actor',c.actor_name,'notes',c.notes,'justification',c.justification) end)
      order by s.number desc) from scope s
      left join nuvora_private.cash_close_requests r on (r.laundry_id,r.shift_id,r.status)=(shop,s.id,'pending')
      left join nuvora_private.cash_counts c on c.request_id=r.id where s.status='open' and doc is null),'[]'),
    'rows',coalesce((select jsonb_agg(to_jsonb(h) order by h.occurred_at desc,h.id) from (
      select * from history h where (doc is null or h.id=doc)
        and (start_day is null or h.occurred_at >= start_day::timestamp at time zone 'America/Santo_Domingo')
        and (end_day is null or h.occurred_at < (end_day+1)::timestamp at time zone 'America/Santo_Domingo')
        and (register_term='' or strpos(lower(h.register),register_term)>0)
        and (responsible_term='' or strpos(lower(h.responsible_name),responsible_term)>0)
        and (outcome='' or case when h.difference=0 then 'balanced' when h.difference>0 then 'surplus' else 'shortage' end=outcome)
      order by h.occurred_at desc,h.id limit 13 offset row_offset) h),'[]'))
  into answer;
  return answer;
end $$;

create function public.cash_closure_read(shop uuid,branch_key uuid,section text,filters jsonb) returns jsonb
language sql stable set search_path='' as $$
  select nuvora_private.cash_closure_read(shop,branch_key,section,filters)
$$;

revoke all on function nuvora_private.cash_denominations(text),nuvora_private.cash_close_pending(uuid,uuid),
  nuvora_private.cash_lock_for_closing(uuid,uuid),nuvora_private.cash_record_post_close(public.cash_movements,uuid,uuid,text),
  nuvora_private.cash_guard_new_movement(),public.cash_closure_command(uuid,uuid,text,jsonb),nuvora_private.cash_closure_command(uuid,uuid,text,jsonb),
  public.cash_closure_read(uuid,uuid,text,jsonb),nuvora_private.cash_closure_read(uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.cash_closure_command(uuid,uuid,text,jsonb),nuvora_private.cash_closure_command(uuid,uuid,text,jsonb),
  public.cash_closure_read(uuid,uuid,text,jsonb),nuvora_private.cash_closure_read(uuid,uuid,text,jsonb) to authenticated;

create or replace function nuvora_private.movement_shift(shop uuid,branch_key uuid,amount_currency text,requested uuid,supervise boolean)
returns public.cash_shifts language plpgsql set search_path='' as $$
declare actor uuid:=auth.uid(); actor_role public.staff_role; candidate public.cash_shifts; candidates uuid[];
begin
  actor_role:=public.my_role(shop);
  if actor is null or actor_role is null or actor_role not in ('owner','manager','cashier')
    or (supervise and actor_role='cashier') or not nuvora_private.branch_access(shop,branch_key) then raise insufficient_privilege; end if;
  select array_agg(s.id order by s.number) into candidates
  from public.cash_shifts s join public.cash_registers r on (r.laundry_id,r.id)=(s.laundry_id,s.register_id)
  join public.branches b on (b.laundry_id,b.id)=(s.laundry_id,s.branch_id)
  where s.laundry_id=shop and s.branch_id=branch_key and s.status='open' and not nuvora_private.cash_close_pending(shop,s.id) and r.active and b.active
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
  if candidate.status<>'open' or nuvora_private.cash_close_pending(shop,candidate.id) or not nuvora_private.cash_responsible_enabled(shop,branch_key,candidate.register_id,candidate.responsible_id)
    then raise exception 'El turno se cerró o requiere supervisión' using errcode='NV005'; end if;
  return candidate;
end $$;

create or replace function nuvora_private.cash_turn_options(shop uuid, branch_key uuid, curr text)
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
    and (curr is null or s.currency=curr) and s.status='open' and not nuvora_private.cash_close_pending(shop,s.id) and r.active and b.active
    and a.role in ('owner','manager','cashier') and (a.role<>'cashier' or s.responsible_id=auth.uid())
    and nuvora_private.cash_visible(shop,s.register_id,s.branch_id,a.role)
    and nuvora_private.cash_responsible_enabled(shop,s.branch_id,s.register_id,s.responsible_id)
$$;

create or replace function nuvora_private.cash_record_movement() returns trigger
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
      s:=nuvora_private.cash_lock_for_closing(p.laundry_id,prior.shift_id);
      if exists(select from nuvora_private.cash_closures c where (c.laundry_id,c.shift_id)=(s.laundry_id,s.id)) then
        perform nuvora_private.cash_record_post_close(prior,p.id,null,new.reason);
        continue;
      end if;
      s:=nuvora_private.movement_shift(p.laundry_id,p.branch_id,p.currency,prior.shift_id,true);
      insert into public.cash_movements(laundry_id,shift_id,register_id,branch_id,currency,kind,direction,
        amount,method_code,physical_cash,payment_id,payment_item_id,compensates,recorded_by,authorized_by,reason)
      values(prior.laundry_id,s.id,s.register_id,s.branch_id,s.currency,'void',-1,prior.amount,prior.method_code,prior.physical_cash,
        p.id,prior.payment_item_id,prior.id,auth.uid(),auth.uid(),new.reason);
    end loop;
  end if;
  return new;
end $$;

create or replace function nuvora_private.require_expense_movement() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if not exists(select from public.cash_movements m where m.expense_disbursement_id=new.id
    and (m.kind,m.amount,m.method_code,m.recorded_by)=('expense_'||new.kind,new.amount,new.method_code,new.actor))
    and not (new.kind='correction' and exists(
      select from nuvora_private.cash_post_close_corrections c
      join public.cash_movements m on m.id=c.original_movement
      where c.disbursement_id=new.id and (c.laundry_id,c.shift_id,c.branch_id,c.currency,c.amount,c.actor)
        =(new.laundry_id,new.shift_id,new.branch_id,new.currency,new.amount,new.actor)
        and (m.expense_disbursement_id,m.method_code)=(new.original_id,new.method_code)
    )) then
    raise exception 'El desembolso debe conciliar exactamente con su movimiento de Caja';
  end if;
  return null;
end $$;

create or replace function nuvora_private.expense_money(shop uuid,branch_key uuid,op text,payload jsonb) returns uuid
language plpgsql set search_path='' as $$
declare sender uuid:=auth.uid(); staff public.staff_role; e public.expenses; s public.cash_shifts;
  key uuid:=(payload->>'key')::uuid; expense_key uuid:=(payload->>'id')::uuid; signature bytea;
  receipt nuvora_private.cash_request_receipts; original public.expense_disbursements;
  origin_movement public.cash_movements; post_close boolean:=false;
  method public.payment_methods; amount_value numeric; remaining numeric; movement_kind text; next_state text;
  shift_key uuid:=(payload->>'shift')::uuid; disbursement uuid; method_code text:=nullif(payload->>'method','');
  why text:=btrim(payload->>'reason'); ref text:=nullif(btrim(payload->>'reference'),'');
begin
  if branch_key is null or key is null or expense_key is null then raise exception 'Faltan los datos de la solicitud' using errcode='NV005'; end if;
  if op in ('pay','recover') then amount_value:=nuvora_private.expense_amount(payload->>'amount'); end if;
  staff:=nuvora_private.expense_scope(shop,branch_key,true);
  if (op='pay' and staff not in ('owner','manager')) or (op<>'pay' and staff<>'owner') then raise insufficient_privilege; end if;
  perform nuvora_private.lock_cash_request(shop,'expense',key);
  signature:=sha256(convert_to(jsonb_build_array(branch_key,expense_key,op,(payload->>'revision')::int,
    amount_value,method_code,shift_key,why,ref,payload->>'never_disbursed')::text,'UTF8'));
  select * into receipt from nuvora_private.cash_request_receipts x
    where (x.laundry_id,x.actor,x.channel,x.request_key)=(shop,sender,'expense',key);
  if found then
    if receipt.result is null then raise exception 'Esta solicitud se cerró sin ejecutar la operación' using errcode='NV003'; end if;
    if receipt.fingerprint is distinct from signature then
      raise exception 'La solicitud ya está vinculada a otros datos' using errcode='NV003'; end if;
    return (receipt.result->>'id')::uuid;
  end if;
  select * into e from public.expenses x where (x.laundry_id,x.branch_id,x.id)=(shop,branch_key,expense_key) for update;
  if not found then raise insufficient_privilege; end if;
  perform nuvora_private.expense_revision(e.revision,payload);
  if op<>'pay' and coalesce(length(why),0) not between 3 and 500 then
    raise exception 'Indica un motivo de 3 a 500 caracteres' using errcode='NV005'; end if;
  if length(ref)>120 then raise exception 'La referencia es demasiado extensa' using errcode='NV005'; end if;
  if op='void' then
    if e.paid_at is not null or e.state='voided' then
      raise exception 'Este gasto requiere una corrección financiera o ya está anulado' using errcode='NV005'; end if;
    next_state:='voided';
  else
    if not nuvora_private.cash_ledger_active(shop) then
      raise exception 'Habilita Caja y Facturación antes de registrar un desembolso' using errcode='NV005'; end if;
    if op='pay' then
      if e.state<>'approved' or (e.historical and e.reviewed_at is null) or amount_value is distinct from e.amount then
        raise exception 'Solo se puede pagar íntegramente un gasto aprobado y revisado' using errcode='NV005'; end if;
      movement_kind:='payment';
      next_state:='paid';
      why:='Desembolso de gasto aprobado';
    elsif op in ('recover','correct') then
      if e.state<>'paid' then raise exception 'Este gasto no tiene un desembolso abierto' using errcode='NV005'; end if;
      select * into strict original from public.expense_disbursements d where d.expense_id=e.id and d.kind='payment';
      select original.amount-coalesce(sum(d.amount),0) into remaining
        from public.expense_disbursements d where d.original_id=original.id;
      if op='correct' then
        if remaining<>original.amount then raise exception 'El desembolso tiene una recuperación real' using errcode='NV005'; end if;
        if payload->>'never_disbursed' is distinct from 'true' then
          raise exception 'Confirma que el desembolso nunca ocurrió' using errcode='NV005'; end if;
        amount_value:=original.amount;
        shift_key:=original.shift_id;
        method_code:=original.method_code;
        movement_kind:='correction';
        next_state:='voided';
      else
        if amount_value>remaining then raise exception 'La recuperación supera el desembolso restante' using errcode='NV005'; end if;
        movement_kind:='recovery';
        next_state:=case when amount_value=remaining then 'voided' else 'paid' end;
      end if;
    else raise exception 'Operación de gasto inválida' using errcode='NV005';
    end if;
    if shift_key is null then raise exception 'Selecciona un turno autorizado' using errcode='NV005'; end if;
    select * into method from public.payment_methods p where p.code=method_code and (p.active or op='correct');
    if not found or (method.requires_reference and op<>'correct' and ref is null) then
      raise exception 'Selecciona un método habilitado e indica su referencia cuando corresponda' using errcode='NV005'; end if;
    if op='correct' then
      s:=nuvora_private.cash_lock_for_closing(shop,shift_key);
      post_close:=exists(select from nuvora_private.cash_closures c where (c.laundry_id,c.shift_id)=(shop,s.id));
    end if;
    if not post_close then s:=nuvora_private.movement_shift(shop,branch_key,e.currency,shift_key,true); end if;
    if op='pay' and method.code='cash' and amount_value>nuvora_private.cash_expected(s) then
      raise exception 'El gasto supera el efectivo disponible del turno' using errcode='NV005'; end if;
    insert into public.expense_disbursements(laundry_id,branch_id,currency,expense_id,shift_id,register_id,kind,original_id,
      amount,method_code,method_name,reference,reason,actor)
    values(shop,branch_key,e.currency,e.id,s.id,s.register_id,movement_kind,original.id,amount_value,method.code,
      coalesce(case when op='correct' then original.method_name end,method.name),ref,why,sender)
    returning id into disbursement;
    if post_close then
      select * into strict origin_movement from public.cash_movements m where m.expense_disbursement_id=original.id;
      perform nuvora_private.cash_record_post_close(origin_movement,null,disbursement,why);
    else
      insert into public.cash_movements(laundry_id,branch_id,currency,shift_id,register_id,kind,direction,amount,
      method_code,physical_cash,expense_disbursement_id,recorded_by,authorized_by,reason,reference)
    values(shop,branch_key,e.currency,s.id,s.register_id,'expense_'||movement_kind,case when op='pay' then -1 else 1 end,
      amount_value,method.code,method.code='cash',disbursement,sender,case when op='pay' then e.approved_by else sender end,why,ref);
    end if;
  end if;
  update public.expenses set state=next_state,revision=e.revision+1,updated_at=now(),
    paid_at=case when op='pay' then now() else e.paid_at end,
    paid_by=case when op='pay' then sender else e.paid_by end,
    voided_at=case when next_state='voided' then now() end,
    voided_by=case when next_state='voided' then sender end,
    reason=case when next_state='voided' then why end
  where id=e.id;
  perform nuvora_private.expense_audit(shop,branch_key,e.id,op,jsonb_build_object('previous',e.state,
    'state',next_state,'disbursement',disbursement,'reason',why,
    'original_approver',e.approved_by,'authorized_by',case when op='pay' then e.approved_by else sender end));
  insert into nuvora_private.cash_request_receipts(laundry_id,actor,channel,request_key,fingerprint,result)
  values(shop,sender,'expense',key,signature,jsonb_build_object('id',e.id));
  return e.id;
end $$;

create or replace function nuvora_private.cash_request_state(shop uuid,channel_key text,attempt uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare actor_id uuid:=auth.uid(); receipt nuvora_private.cash_request_receipts; branch_id uuid; doc uuid;
begin
  if actor_id is null or not nuvora_private.account_ready(actor_id) then raise insufficient_privilege; end if;
  if shop is null or attempt is null or channel_key is null or channel_key not in ('movement','correction','expense','closure') then
    raise exception 'La solicitud es inválida' using errcode='NV005';
  end if;

  select * into receipt from nuvora_private.cash_request_receipts
    where (laundry_id,actor,channel,request_key)=(shop,actor_id,channel_key,attempt);
  if found and receipt.result is null then return '{"status":"rejected"}'::jsonb; end if;

  if channel_key in ('expense','closure') then
    return jsonb_build_object('status',case when receipt.result is not null then 'confirmed' else 'unknown' end);
  elsif channel_key='movement' then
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



-- Keep the existing Turnos and Historial views aware of the financial substate.
create function nuvora_private.cash_read_with_closure(shop uuid,branch uuid,section text,filters jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare answer jsonb:=nuvora_private.cash_read(shop,branch,section,filters); annotated jsonb;
begin
  if section not in ('summary','registers','shifts','history') then return answer; end if;
  if jsonb_typeof(answer->'shifts')='array' then
    select coalesce(jsonb_agg(s.entry||jsonb_build_object(
      'definitive',c.id is not null,'closing',p.pending,
      'can_finish',coalesce((s.entry->>'can_finish')::boolean,false) and not p.pending) order by s.seq),'[]')
    into annotated from jsonb_array_elements(answer->'shifts') with ordinality s(entry,seq)
    left join nuvora_private.cash_closures c on (c.laundry_id,c.shift_id)=(shop,(s.entry->>'id')::uuid)
    cross join lateral (select nuvora_private.cash_close_pending(shop,(s.entry->>'id')::uuid) pending) p;
    answer:=jsonb_set(answer,'{shifts}',annotated);
  end if;
  if jsonb_typeof(answer->'registers')='array' then
    select coalesce(jsonb_agg(r.entry||jsonb_build_object('closing',nuvora_private.cash_close_pending(shop,(r.entry->>'open_shift')::uuid))
      order by r.seq),'[]') into annotated from jsonb_array_elements(answer->'registers') with ordinality r(entry,seq);
    answer:=jsonb_set(answer,'{registers}',annotated);
  end if;
  return answer;
end $$;
revoke all on function nuvora_private.cash_read_with_closure(uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function nuvora_private.cash_read_with_closure(uuid,uuid,text,jsonb) to authenticated;

create or replace function public.cash_read(shop uuid,branch uuid,section text,filters jsonb) returns jsonb
language sql stable security invoker set search_path='' as $$
  select nuvora_private.cash_read_with_closure(shop,branch,section,filters)
$$;
