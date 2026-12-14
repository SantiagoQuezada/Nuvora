create table public.expense_categories(
  id uuid primary key default gen_random_uuid(),
  number bigint generated always as identity,
  laundry_id uuid not null references public.laundries,
  name text not null check(length(btrim(name)) between 2 and 80),
  description text check(length(description)<=240),
  legacy_code text,
  active boolean not null default true,
  revision integer not null default 0,
  unique(laundry_id,id), unique(laundry_id,legacy_code)
);
create unique index expense_category_name on public.expense_categories(laundry_id,lower(btrim(name)));
alter table public.expense_categories enable row level security;
revoke all on public.expense_categories from public,anon,authenticated;

create function nuvora_private.seed_expense_categories(shop uuid) returns void
language sql set search_path='' as $$
  insert into public.expense_categories(laundry_id,name,legacy_code)
  select shop,name,code from (values ('Servicios','servicios'),('Suministros','suministros'),
    ('Mantenimiento','mantenimiento'),('Personal','personal'),('Transporte','transporte'),('Otros','otros'),
    ('Alquiler',null),('Materiales',null),('Administración',null)) seed(name,code)
$$;
select nuvora_private.seed_expense_categories(id) from public.laundries;
create function nuvora_private.seed_new_laundry_expenses() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.seed_expense_categories(new.id);
  return new;
end $$;
create trigger seed_expense_categories after insert on public.laundries
for each row execute function nuvora_private.seed_new_laundry_expenses();

alter table public.expenses drop constraint expenses_category_check,
  add column number bigint generated always as identity,
  add column category_id uuid, add column concept text,
  add column provider text check(length(provider)<=160),
  add column reference text check(length(reference)<=120),
  add column currency text,
  add column due_on date,
  add column state text not null default 'historical' check(state in ('historical','draft','pending','approved','rejected','paid','voided')),
  add column revision integer not null default 0 check(revision>=0),
  add column historical boolean not null default true,
  add column reviewed_at timestamptz, add column reviewed_by uuid,
  add column submitted_at timestamptz, add column submitted_by uuid,
  add column approved_at timestamptz, add column approved_by uuid,
  add column rejected_at timestamptz, add column rejected_by uuid,
  add column paid_at timestamptz, add column paid_by uuid,
  add column voided_at timestamptz, add column voided_by uuid,
  add column reason text check(length(reason) between 3 and 500),
  add column updated_at timestamptz;

update public.expenses e set category_id=c.id,concept=e.description,currency=l.currency,updated_at=e.created_at
from public.laundries l join public.expense_categories c on c.laundry_id=l.id
where l.id=e.laundry_id and c.legacy_code=e.category;

alter table public.expenses alter category_id set not null, alter concept set not null,
  alter currency set not null, alter updated_at set not null,
  alter updated_at set default now(),
  add constraint expense_category_scope foreign key(laundry_id,category_id) references public.expense_categories(laundry_id,id),
  add constraint expense_currency_format check(currency ~ '^[A-Z]{3}$'),
  add constraint expense_concept_check check(length(btrim(concept)) between 3 and 180),
  add constraint expense_due_check check(due_on is null or due_on>=spent_on),
  add constraint expense_approval_check check(state not in ('approved','paid') or (approved_at is not null and approved_by is not null)),
  add constraint expense_paid_check check(state<>'paid' or (paid_at is not null and paid_by is not null)),
  add constraint expense_historical_check check(state<>'historical' or historical),
  add constraint expense_financial_scope unique(laundry_id,branch_id,currency,id),
  add constraint expense_branch_scope unique(laundry_id,branch_id,id);
create index expense_scope_state_date on public.expenses(laundry_id,branch_id,state,spent_on desc,id);
create index expense_category_date on public.expenses(laundry_id,category_id,spent_on desc,id);

drop policy expenses_create on public.expenses;
drop policy expenses_delete on public.expenses;
drop trigger audit_expenses on public.expenses;
revoke insert,update,delete,truncate on public.expenses from public,anon,authenticated;
revoke insert(laundry_id,branch_id,category,description,amount,spent_on,notes) on public.expenses from public,anon,authenticated;
alter policy expenses_read on public.expenses using(nuvora_private.branch_access(laundry_id,branch_id)
  and (public.my_role(laundry_id) in ('owner','manager')
    or (public.my_role(laundry_id)='cashier' and created_by=(select auth.uid()))));

create table public.expense_recurrences(
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null, branch_id uuid not null, category_id uuid not null,
  concept text not null check(length(btrim(concept)) between 3 and 180),
  currency text not null check(currency ~ '^[A-Z]{3}$'),
  amount numeric(12,2) not null check(amount>0 and amount<>'NaN'),
  frequency text not null check(frequency in ('weekly','monthly','quarterly','yearly')),
  anchor_on date not null, next_on date not null check(next_on>=anchor_on),
  state text not null default 'active' check(state in ('active','paused','ended')),
  revision integer not null default 0, created_by uuid not null, created_at timestamptz not null default now(),
  unique(laundry_id,branch_id,id),
  foreign key(laundry_id,branch_id) references public.branches(laundry_id,id),
  foreign key(laundry_id,category_id) references public.expense_categories(laundry_id,id)
);
alter table public.expense_recurrences enable row level security;
revoke all on public.expense_recurrences from public,anon,authenticated;
alter table public.expenses add column recurrence_id uuid, add column occurrence_on date,
  add constraint expense_occurrence_pair check((recurrence_id is null)=(occurrence_on is null)),
  add constraint expense_occurrence_unique unique(recurrence_id,occurrence_on),
  add constraint expense_recurrence_scope foreign key(laundry_id,branch_id,recurrence_id)
    references public.expense_recurrences(laundry_id,branch_id,id);

create table public.expense_disbursements(
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null, branch_id uuid not null, currency text not null,
  expense_id uuid not null, shift_id uuid not null, register_id uuid not null,
  kind text not null check(kind in ('payment','correction','recovery')),
  original_id uuid check(original_id<>id),
  amount numeric not null check(amount>0 and amount<=9999999999.99 and scale(amount)<=2),
  method_code text not null references public.payment_methods(code),
  method_name text not null,
  reference text check(length(reference)<=120),
  reason text not null check(length(reason) between 3 and 500),
  actor uuid not null, occurred_at timestamptz not null default clock_timestamp(),
  check((kind='payment')=(original_id is null)),
  unique(laundry_id,branch_id,currency,expense_id,id),
  unique(laundry_id,branch_id,currency,shift_id,id),
  foreign key(laundry_id,branch_id,currency,expense_id) references public.expenses(laundry_id,branch_id,currency,id),
  foreign key(laundry_id,branch_id,currency,expense_id,original_id)
    references public.expense_disbursements(laundry_id,branch_id,currency,expense_id,id),
  foreign key(laundry_id,shift_id,register_id,branch_id,currency) references public.cash_shifts(laundry_id,id,register_id,branch_id,currency),
  foreign key(laundry_id,actor) references public.memberships(laundry_id,user_id)
);
create unique index expense_one_payment on public.expense_disbursements(expense_id) where kind='payment';
create unique index expense_one_correction on public.expense_disbursements(expense_id) where kind='correction';
create index expense_disbursements_original on public.expense_disbursements(original_id);
alter table public.expense_disbursements enable row level security;
revoke all on public.expense_disbursements from public,anon,authenticated;

create function nuvora_private.expense_immutable() returns trigger language plpgsql set search_path='' as $$
begin
  raise exception 'Los desembolsos se corrigen mediante una operación vinculada';
end $$;
create trigger immutable_expense_disbursement before update or delete on public.expense_disbursements
for each row execute function nuvora_private.expense_immutable();

create function nuvora_private.guard_expense_transition() returns trigger
language plpgsql set search_path='' as $$
begin
  if old.state='voided' or (
    old.state<>new.state and case old.state
      when 'historical' then new.state not in ('pending','voided')
      when 'draft' then new.state not in ('pending','voided')
      when 'pending' then new.state not in ('approved','rejected','voided')
      when 'rejected' then new.state not in ('draft','pending','voided')
      when 'approved' then new.state not in ('pending','paid','voided')
      when 'paid' then new.state<>'voided'
      else true end
    ) then raise exception 'Transición de gasto inválida' using errcode='NV005'; end if;
  if old.paid_at is not null and
    (to_jsonb(old)-array['state','revision','updated_at','voided_at','voided_by','reason'])
    is distinct from (to_jsonb(new)-array['state','revision','updated_at','voided_at','voided_by','reason']) then
    raise exception 'No puedes modificar un gasto pagado' using errcode='NV005';
  end if;
  return new;
end $$;
create trigger guard_expense_transition before update on public.expenses
for each row execute function nuvora_private.guard_expense_transition();
revoke all on function nuvora_private.guard_expense_transition() from public,anon,authenticated;

do $$
declare old_name text;
begin
  select conname into strict old_name from pg_constraint
  where conrelid='public.cash_movements'::regclass and contype='c'
    and pg_get_expr(conbin,conrelid) like '%kind%' and pg_get_expr(conbin,conrelid) like '%direction%';
  execute format('alter table public.cash_movements drop constraint %I',old_name);
end $$;
alter table public.cash_movements drop constraint cash_movements_kind_check,
  add column expense_disbursement_id uuid unique,
  add constraint cash_movements_kind_check check(kind in ('collection','advance','refund','manual_in','manual_out','compensation','void',
    'expense_payment','expense_correction','expense_recovery')),
  add constraint cash_movements_direction_check_kind check(
    (kind in ('collection','advance','manual_in','expense_correction','expense_recovery') and direction=1)
    or (kind in ('refund','manual_out','void','expense_payment') and direction=-1) or kind='compensation'),
  add constraint cash_expense_kind check((kind in ('expense_payment','expense_correction','expense_recovery'))=(expense_disbursement_id is not null)),
  add constraint cash_expense_scope foreign key(laundry_id,branch_id,currency,shift_id,expense_disbursement_id)
    references public.expense_disbursements(laundry_id,branch_id,currency,shift_id,id);

create function nuvora_private.require_expense_movement() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if not exists(select from public.cash_movements m where m.expense_disbursement_id=new.id
    and (m.kind,m.amount,m.method_code,m.recorded_by)=('expense_'||new.kind,new.amount,new.method_code,new.actor)) then
    raise exception 'El desembolso debe conciliar exactamente con su movimiento de Caja';
  end if;
  return null;
end $$;
create constraint trigger reconcile_expense_movement after insert on public.expense_disbursements
deferrable initially deferred for each row execute function nuvora_private.require_expense_movement();

alter table nuvora_private.cash_request_receipts drop constraint cash_request_receipts_channel_check,
  add constraint cash_request_receipts_channel_check check(channel in ('movement','correction','expense'));

do $$
declare prior text;
begin
  select pg_get_expr(conbin,conrelid) into strict prior from pg_constraint
  where conrelid='public.audit_log'::regclass and conname='audit_log_action_check';
  alter table public.audit_log drop constraint audit_log_action_check;
  execute format('alter table public.audit_log add constraint audit_log_action_check check ((%s) or action=''expense_activity'')',prior);
end $$;

revoke all on function nuvora_private.seed_expense_categories(uuid),nuvora_private.seed_new_laundry_expenses(),
  nuvora_private.expense_immutable(),nuvora_private.require_expense_movement() from public,anon,authenticated;

create function nuvora_private.expense_scope(shop uuid, branch_key uuid, writing boolean default false)
returns public.staff_role language plpgsql set search_path='' as $$
declare actor uuid:=auth.uid(); staff public.staff_role;
begin
  if actor is null or not nuvora_private.account_ready(actor) then raise insufficient_privilege; end if;
  if writing then
    perform 1 from auth.users u where u.id=actor for share;
    perform 1 from public.memberships m where m.laundry_id=shop and m.user_id=actor for share;
    if branch_key is not null then
      perform 1 from public.branches b where (b.laundry_id,b.id)=(shop,branch_key) and b.active for share;
      if not found then raise insufficient_privilege; end if;
      perform 1 from public.membership_branches s
        where (s.laundry_id,s.branch_id,s.user_id)=(shop,branch_key,actor) for share;
    end if;
  end if;
  staff:=public.my_role(shop);
  if staff is null or staff not in ('owner','manager','cashier') or not nuvora_private.account_ready(actor)
    or (branch_key is not null and not nuvora_private.branch_access(shop,branch_key)) then raise insufficient_privilege; end if;
  return staff;
end $$;

create function nuvora_private.expense_amount(value text) returns numeric
language plpgsql immutable set search_path='' as $$
declare amount numeric;
begin
  amount:=nuvora_private.billing_money(value);
  if amount>9999999999.99 then raise exception 'El importe supera el máximo permitido' using errcode='NV005'; end if;
  return amount;
end $$;

create function nuvora_private.expense_category_for_write(shop uuid, category_key uuid) returns public.expense_categories
language plpgsql set search_path='' as $$
declare c public.expense_categories;
begin
  select * into c from public.expense_categories where (laundry_id,id)=(shop,category_key) and active for share;
  if not found then raise exception 'Selecciona una categoría activa de esta lavandería' using errcode='NV005'; end if;
  return c;
end $$;

create function nuvora_private.expense_revision(actual integer, expected jsonb) returns void
language plpgsql set search_path='' as $$
begin
  if (expected->>'revision')::integer is distinct from actual then
    raise exception 'El registro cambió. Actualiza antes de continuar' using errcode='NV001';
  end if;
end $$;

create function nuvora_private.expense_audit(shop uuid,branch_key uuid,entity uuid,op text,detail jsonb default '{}') returns void
language sql set search_path='' as $$
  select nuvora_private.append_audit(shop,branch_key,auth.uid(),'expense_activity',entity,jsonb_build_object('operation',op)||detail)
$$;

create function nuvora_private.expense_edit(shop uuid,branch_key uuid,op text,payload jsonb) returns uuid
language plpgsql set search_path='' as $$
declare staff public.staff_role:=nuvora_private.expense_scope(shop,branch_key,true);
  actor uuid:=auth.uid(); e public.expenses; c public.expense_categories;
  target uuid:=(payload->>'id')::uuid; new_key uuid; old_state text; next_state text;
  today date:=(now() at time zone 'America/Santo_Domingo')::date;
  concept_text text:=btrim(payload->>'concept'); description_text text:=nullif(btrim(payload->>'description'),'');
  why text:=nullif(btrim(payload->>'reason'),''); amount_value numeric; date_value date; due_value date;
begin
  if branch_key is null then raise exception 'Selecciona una sucursal' using errcode='NV005'; end if;
  if op<>'create' then
    select * into e from public.expenses x where (x.laundry_id,x.branch_id,x.id)=(shop,branch_key,target) for update;
    if not found or (staff='cashier' and e.created_by<>actor) then raise insufficient_privilege; end if;
    perform nuvora_private.expense_revision(e.revision,payload);
  end if;
  old_state:=e.state;
  if op in ('create','edit') then
    if op='edit' and (e.state not in ('draft','approved') or (staff='cashier' and e.state<>'draft')) then
      raise exception 'El estado actual no permite editar este gasto' using errcode='NV005'; end if;
    c:=nuvora_private.expense_category_for_write(shop,(payload->>'category_id')::uuid);
    amount_value:=nuvora_private.expense_amount(payload->>'amount');
    date_value:=(payload->>'spent_on')::date;
    due_value:=(payload->>'due_on')::date;
    if coalesce(length(concept_text),0) not between 3 and 180 or length(description_text)>180
      or date_value is null or not isfinite(date_value) or date_value>today
      or (due_value is not null and (not isfinite(due_value) or due_value<date_value)) then
      raise exception 'Revisa el concepto, la descripción y las fechas del gasto' using errcode='NV005'; end if;
    if op='create' then
      insert into public.expenses(laundry_id,branch_id,category_id,category,concept,description,provider,amount,currency,spent_on,
        due_on,reference,notes,state,historical,created_by)
      select shop,branch_key,c.id,c.name,concept_text,coalesce(description_text,concept_text),nullif(btrim(payload->>'provider'),''),
        amount_value,l.currency,date_value,due_value,nullif(btrim(payload->>'reference'),''),nullif(btrim(payload->>'notes'),''),'draft',false,actor
      from public.laundries l where l.id=shop returning id into new_key;
      perform nuvora_private.expense_audit(shop,branch_key,new_key,op,'{"state":"draft"}');
      return new_key;
    end if;
    next_state:=case when e.state='approved' and
      (e.category_id,e.concept,e.description,e.provider,e.amount,e.spent_on,e.due_on,e.reference)
      is distinct from (c.id,concept_text,coalesce(description_text,concept_text),nullif(btrim(payload->>'provider'),''),
        amount_value,date_value,due_value,nullif(btrim(payload->>'reference'),''))
      then 'pending' else e.state end;
    update public.expenses set category_id=c.id,category=c.name,concept=concept_text,description=coalesce(description_text,concept_text),
      provider=nullif(btrim(payload->>'provider'),''),amount=amount_value,spent_on=date_value,due_on=due_value,
      reference=nullif(btrim(payload->>'reference'),''),notes=nullif(btrim(payload->>'notes'),''),
      state=next_state,revision=e.revision+1,updated_at=now(),
      approved_at=case when next_state='approved' then e.approved_at end,
      approved_by=case when next_state='approved' then e.approved_by end,
      submitted_at=case when next_state='pending' then now() else e.submitted_at end,
      submitted_by=case when next_state='pending' then actor else e.submitted_by end
    where id=e.id;
  else
    if op in ('approve','reject','review_historical') and staff='cashier' then raise insufficient_privilege; end if;
    if op in ('reject','review_historical') and coalesce(length(why),0) not between 3 and 500 then
      raise exception 'Indica un motivo de 3 a 500 caracteres' using errcode='NV005'; end if;
    next_state:=case
      when op='submit' and e.state in ('draft','rejected') then 'pending'
      when op='revise' and e.state='rejected' then 'draft'
      when op='approve' and e.state='pending' then 'approved'
      when op='reject' and e.state='pending' then 'rejected'
      when op='review_historical' and e.state='historical' and payload->>'confirmed_unpaid'='true' then 'pending'
    end;
    if next_state is null then raise exception 'La transición no está disponible para este gasto' using errcode='NV005'; end if;
    if next_state in ('approved','pending') then perform nuvora_private.expense_category_for_write(shop,e.category_id); end if;
    update public.expenses set state=next_state,revision=e.revision+1,updated_at=now(),
      reviewed_at=case when op='review_historical' then now() else e.reviewed_at end,
      reviewed_by=case when op='review_historical' then actor else e.reviewed_by end,
      submitted_at=case when next_state='pending' then now() else e.submitted_at end,
      submitted_by=case when next_state='pending' then actor else e.submitted_by end,
      approved_at=case when next_state='approved' then now() end,
      approved_by=case when next_state='approved' then actor end,
      rejected_at=case when next_state='rejected' then now() else e.rejected_at end,
      rejected_by=case when next_state='rejected' then actor else e.rejected_by end,
      reason=case when next_state='rejected' then why end
    where id=e.id;
  end if;
  perform nuvora_private.expense_audit(shop,branch_key,e.id,op,
    jsonb_build_object('previous',old_state,'state',next_state,'reason',why,'previous_approver',e.approved_by));
  return e.id;
end $$;

create function nuvora_private.expense_money(shop uuid,branch_key uuid,op text,payload jsonb) returns uuid
language plpgsql set search_path='' as $$
declare sender uuid:=auth.uid(); staff public.staff_role; e public.expenses; s public.cash_shifts;
  key uuid:=(payload->>'key')::uuid; expense_key uuid:=(payload->>'id')::uuid; signature bytea;
  receipt nuvora_private.cash_request_receipts; original public.expense_disbursements;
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
    s:=nuvora_private.movement_shift(shop,branch_key,e.currency,shift_key,true);
    if op='pay' and method.code='cash' and amount_value>nuvora_private.cash_expected(s) then
      raise exception 'El gasto supera el efectivo disponible del turno' using errcode='NV005'; end if;
    insert into public.expense_disbursements(laundry_id,branch_id,currency,expense_id,shift_id,register_id,kind,original_id,
      amount,method_code,method_name,reference,reason,actor)
    values(shop,branch_key,e.currency,e.id,s.id,s.register_id,movement_kind,original.id,amount_value,method.code,
      coalesce(case when op='correct' then original.method_name end,method.name),ref,why,sender)
    returning id into disbursement;
    insert into public.cash_movements(laundry_id,branch_id,currency,shift_id,register_id,kind,direction,amount,
      method_code,physical_cash,expense_disbursement_id,recorded_by,authorized_by,reason,reference)
    values(shop,branch_key,e.currency,s.id,s.register_id,'expense_'||movement_kind,case when op='pay' then -1 else 1 end,
      amount_value,method.code,method.code='cash',disbursement,sender,coalesce(e.approved_by,sender),why,ref);
  end if;
  update public.expenses set state=next_state,revision=e.revision+1,updated_at=now(),
    paid_at=case when op='pay' then now() else e.paid_at end,
    paid_by=case when op='pay' then sender else e.paid_by end,
    voided_at=case when next_state='voided' then now() end,
    voided_by=case when next_state='voided' then sender end,
    reason=case when next_state='voided' then why end
  where id=e.id;
  perform nuvora_private.expense_audit(shop,branch_key,e.id,op,jsonb_build_object('previous',e.state,
    'state',next_state,'disbursement',disbursement,'reason',why));
  insert into nuvora_private.cash_request_receipts(laundry_id,actor,channel,request_key,fingerprint,result)
  values(shop,sender,'expense',key,signature,jsonb_build_object('id',e.id));
  return e.id;
end $$;

create function nuvora_private.expense_admin(shop uuid,branch_key uuid,op text,payload jsonb) returns uuid
language plpgsql set search_path='' as $$
declare staff public.staff_role:=nuvora_private.expense_scope(shop,branch_key,true); actor uuid:=auth.uid();
  entity uuid:=(payload->>'id')::uuid; new_key uuid; c public.expense_categories; r public.expense_recurrences;
  label text:=btrim(payload->>'name'); description_text text:=nullif(btrim(payload->>'description'),'');
  start_on date:=(payload->>'next_on')::date; occurrence date:=(payload->>'occurrence_on')::date;
  today date:=(now() at time zone 'America/Santo_Domingo')::date;
  period_start date; period_last date; next_date date; next_state text;
begin
  if op in ('category_save','category_toggle') then
    if staff<>'owner' then raise insufficient_privilege; end if;
    if entity is not null then
      select * into c from public.expense_categories where (laundry_id,id)=(shop,entity) for update;
      if not found then raise insufficient_privilege; end if;
      perform nuvora_private.expense_revision(c.revision,payload);
    end if;
    if op='category_save' then
      if coalesce(length(label),0) not between 2 and 80 or length(description_text)>240 then
        raise exception 'Revisa el nombre y la descripción de la categoría' using errcode='NV005'; end if;
      if entity is null then
        insert into public.expense_categories(laundry_id,name,description) values(shop,label,description_text) returning id into entity;
      else
        update public.expense_categories set name=label,description=description_text,revision=c.revision+1 where id=entity;
      end if;
    elsif entity is not null then
      update public.expense_categories set active=not c.active,revision=c.revision+1 where id=entity;
    else raise exception 'Selecciona una categoría' using errcode='NV005';
    end if;
    perform nuvora_private.expense_audit(shop,null,entity,op,jsonb_build_object('previous_active',c.active));
    return entity;
  end if;
  if staff='cashier' or branch_key is null then raise insufficient_privilege; end if;
  if op='recurrence_save' and entity is null then
    if start_on is null or not isfinite(start_on) or start_on<today
      or payload->>'frequency' is null or payload->>'frequency' not in ('weekly','monthly','quarterly','yearly')
      or coalesce(length(btrim(payload->>'concept')),0) not between 3 and 180 then
      raise exception 'Revisa el concepto, la frecuencia y la próxima fecha' using errcode='NV005'; end if;
    c:=nuvora_private.expense_category_for_write(shop,(payload->>'category_id')::uuid);
    insert into public.expense_recurrences(laundry_id,branch_id,category_id,concept,currency,amount,frequency,anchor_on,next_on,created_by)
    select shop,branch_key,c.id,btrim(payload->>'concept'),l.currency,nuvora_private.expense_amount(payload->>'amount'),
      payload->>'frequency',start_on,start_on,actor from public.laundries l where l.id=shop returning id into entity;
  else
    select * into r from public.expense_recurrences where (laundry_id,branch_id,id)=(shop,branch_key,entity) for update;
    if not found then raise insufficient_privilege; end if;
    if op='recurrence_generate' then
      select id into new_key from public.expenses where recurrence_id=r.id and occurrence_on=occurrence;
      if found then return new_key; end if;
    end if;
    perform nuvora_private.expense_revision(r.revision,payload);
    if r.state='ended' then raise exception 'La recurrencia ya está finalizada' using errcode='NV005'; end if;
    if op='recurrence_generate' then
      if r.state<>'active' or occurrence is distinct from r.next_on or occurrence>today then
        raise exception 'La ocurrencia todavía no se puede generar' using errcode='NV005'; end if;
      c:=nuvora_private.expense_category_for_write(shop,r.category_id);
      insert into public.expenses(laundry_id,branch_id,category_id,category,concept,description,amount,currency,spent_on,
        state,historical,created_by,submitted_at,submitted_by,recurrence_id,occurrence_on)
      values(shop,branch_key,c.id,c.name,r.concept,r.concept,r.amount,r.currency,occurrence,
        'pending',false,actor,now(),actor,r.id,occurrence) returning id into new_key;
      if r.frequency='weekly' then next_date:=occurrence+7;
      else
        period_start:=(date_trunc('month',occurrence::timestamp)+case r.frequency
          when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months' else interval '1 year' end)::date;
        period_last:=(period_start+interval '1 month')::date-1;
        next_date:=least(period_start+extract(day from r.anchor_on)::integer-1,period_last);
      end if;
      update public.expense_recurrences set next_on=next_date,revision=r.revision+1 where id=r.id;
      perform nuvora_private.expense_audit(shop,branch_key,new_key,op,jsonb_build_object('recurrence',r.id,'occurrence',occurrence));
      return new_key;
    elsif op in ('recurrence_pause','recurrence_resume','recurrence_end') then
      next_state:=case when op='recurrence_pause' and r.state='active' then 'paused'
        when op='recurrence_resume' and r.state='paused' then 'active' when op='recurrence_end' then 'ended' end;
      if next_state is null then raise exception 'La recurrencia ya se encuentra en ese estado' using errcode='NV005'; end if;
      update public.expense_recurrences set state=next_state,revision=r.revision+1 where id=r.id;
    elsif op='recurrence_save' then
      c:=nuvora_private.expense_category_for_write(shop,(payload->>'category_id')::uuid);
      if coalesce(length(btrim(payload->>'concept')),0) not between 3 and 180 then
        raise exception 'Revisa el concepto de la recurrencia' using errcode='NV005'; end if;
      update public.expense_recurrences set concept=btrim(payload->>'concept'),category_id=c.id,
        amount=nuvora_private.expense_amount(payload->>'amount'),revision=r.revision+1 where id=r.id;
    else raise exception 'Operación de recurrencias inválida' using errcode='NV005';
    end if;
  end if;
  perform nuvora_private.expense_audit(shop,branch_key,entity,op,jsonb_build_object('state',next_state));
  return entity;
exception when unique_violation then
  raise exception 'Ya existe una categoría con ese nombre' using errcode='NV005';
end $$;

create table public.expense_attachments(
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null, branch_id uuid not null, expense_id uuid not null,
  path text not null unique,
  name text not null check(length(name) between 1 and 160),
  mime text not null check(mime in ('application/pdf','image/jpeg','image/png')),
  size_bytes integer not null check(size_bytes between 1 and 10485760),
  created_by uuid not null, created_at timestamptz not null default now(),
  foreign key(laundry_id,branch_id,expense_id) references public.expenses(laundry_id,branch_id,id)
);
create index expense_attachment_scope on public.expense_attachments(expense_id);
alter table public.expense_attachments enable row level security;
revoke all on public.expense_attachments from public,anon,authenticated;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('expense-evidence','expense-evidence',false,10485760,array['application/pdf','image/jpeg','image/png']);

create function nuvora_private.expense_attachment_access(object_path text,upload boolean,meta jsonb default '{}')
returns boolean language plpgsql security definer set search_path='' as $$
declare file public.expense_attachments; e public.expenses; actor uuid:=auth.uid(); staff public.staff_role;
begin
  if actor is null or not nuvora_private.account_ready(actor) then return false; end if;
  select * into file from public.expense_attachments where path=object_path;
  if not found then return false; end if;
  staff:=public.my_role(file.laundry_id);
  if staff is null or staff not in ('owner','manager','cashier')
    or not nuvora_private.branch_access(file.laundry_id,file.branch_id) then return false; end if;
  if upload then
    if file.created_by<>actor or file.created_at<now()-interval '30 minutes' then return false; end if;
    -- Storage's authorization probe supplies MIME and contentLength. The completed
    -- object supplies size and is checked against the reservation below.
    if meta ? 'mimetype' and meta->>'mimetype' is distinct from file.mime then return false; end if;
    if meta ? 'size' then
      if coalesce(meta->>'size','') !~ '^[0-9]{1,8}$' then return false; end if;
      if (meta->>'size')::integer<>file.size_bytes then return false; end if;
    end if;
    begin
      staff:=nuvora_private.expense_scope(file.laundry_id,file.branch_id,true);
    exception when insufficient_privilege then return false; end;
    select * into e from public.expenses where id=file.expense_id for share;
    if e.state not in ('draft','pending') then return false; end if;
  else select * into e from public.expenses where id=file.expense_id;
  end if;
  return staff<>'cashier' or e.created_by=actor;
end $$;

create policy expense_evidence_read on storage.objects for select to authenticated
using(bucket_id='expense-evidence' and nuvora_private.expense_attachment_access(name,false));
create policy expense_evidence_upload on storage.objects for insert to authenticated
with check(bucket_id='expense-evidence' and nuvora_private.expense_attachment_access(name,true,metadata));

create function nuvora_private.audit_expense_attachment_upload() returns trigger
language plpgsql security definer set search_path='' as $$
declare f public.expense_attachments; e public.expenses;
begin
  if not coalesce(new.metadata ? 'size',false) then return new; end if;
  select * into strict f from public.expense_attachments where path=new.name;
  perform 1 from auth.users u where u.id=f.created_by for share;
  perform 1 from public.memberships m where (m.laundry_id,m.user_id)=(f.laundry_id,f.created_by) for share;
  perform 1 from public.branches b where (b.laundry_id,b.id)=(f.laundry_id,f.branch_id) for share;
  perform 1 from public.membership_branches s
    where (s.laundry_id,s.branch_id,s.user_id)=(f.laundry_id,f.branch_id,f.created_by) for share;
  select * into strict e from public.expenses where id=f.expense_id for share;
  if e.state not in ('draft','pending') or f.created_at<now()-interval '30 minutes'
    or new.metadata->>'mimetype' is distinct from f.mime
    or coalesce(new.metadata->>'size','') !~ '^[0-9]{1,8}$'
    or not nuvora_private.account_ready(f.created_by)
    or not exists(select from public.memberships m join public.branches b on (b.laundry_id,b.id)=(m.laundry_id,f.branch_id)
      where m.laundry_id=f.laundry_id and m.user_id=f.created_by and m.active and b.active
      and (m.role='owner' or (m.role in ('manager','cashier') and exists(
        select from public.membership_branches s where (s.laundry_id,s.branch_id,s.user_id)=(f.laundry_id,f.branch_id,f.created_by))
        and (m.role<>'cashier' or e.created_by=f.created_by)))) then
    raise insufficient_privilege;
  end if;
  if (new.metadata->>'size')::integer<>f.size_bytes then raise insufficient_privilege; end if;
  perform nuvora_private.append_audit(f.laundry_id,f.branch_id,f.created_by,'expense_activity',f.expense_id,
    jsonb_build_object('operation','attachment_uploaded','attachment',f.id));
  return new;
end $$;
create trigger audit_expense_attachment_upload after insert on storage.objects
for each row when(new.bucket_id='expense-evidence') execute function nuvora_private.audit_expense_attachment_upload();
revoke all on function nuvora_private.audit_expense_attachment_upload() from public,anon,authenticated;

create function nuvora_private.expense_reserve_attachment(shop uuid,branch_key uuid,payload jsonb) returns text
language plpgsql set search_path='' as $$
declare staff public.staff_role:=nuvora_private.expense_scope(shop,branch_key,true);
  e public.expenses; attachment uuid:=gen_random_uuid(); object_path text;
  mime_type text:=payload->>'mime'; bytes integer:=(payload->>'size')::integer;
  file_name text:=btrim(payload->>'name');
begin
  select * into e from public.expenses where (laundry_id,branch_id,id)=(shop,branch_key,(payload->>'id')::uuid) for update;
  if not found or (staff='cashier' and e.created_by<>auth.uid()) then raise insufficient_privilege; end if;
  if e.state not in ('draft','pending') then raise exception 'Solo se admiten comprobantes antes de aprobar el gasto' using errcode='NV005'; end if;
  if mime_type is null or mime_type not in ('application/pdf','image/jpeg','image/png') or bytes is null or bytes not between 1 and 10485760
    or coalesce(length(file_name),0) not between 1 and 160 or file_name ~ '[[:cntrl:]/\\]' then
    raise exception 'Adjunta un PDF, JPG o PNG de hasta 10 MB' using errcode='NV005'; end if;
  if (select count(*) from public.expense_attachments f where f.expense_id=e.id and
    (f.created_at>=now()-interval '30 minutes' or exists(select from storage.objects o where o.bucket_id='expense-evidence' and o.name=f.path)))>=12 then
    raise exception 'Este gasto ya tiene 12 comprobantes o reservas activas' using errcode='NV005'; end if;
  object_path:=shop||'/'||branch_key||'/'||e.id||'/'||attachment||case mime_type when 'application/pdf' then '.pdf'
    when 'image/jpeg' then '.jpg' else '.png' end;
  insert into public.expense_attachments(id,laundry_id,branch_id,expense_id,path,name,mime,size_bytes,created_by)
  values(attachment,shop,branch_key,e.id,object_path,file_name,mime_type,bytes,auth.uid());
  perform nuvora_private.expense_audit(shop,branch_key,e.id,'attachment_reserved',jsonb_build_object('attachment',attachment));
  return object_path;
end $$;

create function nuvora_private.expense_command(shop uuid,branch_key uuid,op text,payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
  if jsonb_typeof(payload) is distinct from 'object' then raise exception 'Solicitud inválida' using errcode='NV005'; end if;
  case
    when op in ('create','edit','submit','revise','approve','reject','review_historical') then
      return to_jsonb(nuvora_private.expense_edit(shop,branch_key,op,payload));
    when op in ('pay','void','correct','recover') then return to_jsonb(nuvora_private.expense_money(shop,branch_key,op,payload));
    when op in ('category_save','category_toggle','recurrence_save','recurrence_generate','recurrence_resume','recurrence_pause','recurrence_end') then
      return to_jsonb(nuvora_private.expense_admin(shop,branch_key,op,payload));
    when op='attachment' then return to_jsonb(nuvora_private.expense_reserve_attachment(shop,branch_key,payload));
    else raise exception 'Operación de gastos inválida' using errcode='NV005';
  end case;
end $$;

create function public.expense_command(shop uuid,branch_key uuid,op text,payload jsonb) returns jsonb
language sql security invoker set search_path='' as $$
  select nuvora_private.expense_command(shop,branch_key,op,payload)
$$;

revoke all on function nuvora_private.expense_scope(uuid,uuid,boolean),nuvora_private.expense_amount(text),
  nuvora_private.expense_category_for_write(uuid,uuid),nuvora_private.expense_revision(integer,jsonb),
  nuvora_private.expense_audit(uuid,uuid,uuid,text,jsonb),nuvora_private.expense_edit(uuid,uuid,text,jsonb),
  nuvora_private.expense_money(uuid,uuid,text,jsonb),nuvora_private.expense_admin(uuid,uuid,text,jsonb),
  nuvora_private.expense_attachment_access(text,boolean,jsonb),nuvora_private.expense_reserve_attachment(uuid,uuid,jsonb),
  nuvora_private.expense_command(uuid,uuid,text,jsonb),public.expense_command(uuid,uuid,text,jsonb)
from public,anon,authenticated;
grant execute on function nuvora_private.expense_attachment_access(text,boolean,jsonb),
  nuvora_private.expense_command(uuid,uuid,text,jsonb),public.expense_command(uuid,uuid,text,jsonb) to authenticated;

create function nuvora_private.expense_read(shop uuid,branch_key uuid,section text,filters jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare staff public.staff_role:=nuvora_private.expense_scope(shop,branch_key);
  actor uuid:=auth.uid(); e public.expenses; answer jsonb;
  query text:=btrim(coalesce(filters->>'search','')); status_key text:=nullif(filters->>'state','');
  selected_category uuid:=(filters->>'category')::uuid; from_day date:=(filters->>'from')::date; to_day date:=(filters->>'to')::date;
  skipped int:=coalesce((filters->>'offset')::int,0);
  today date:=(now() at time zone 'America/Santo_Domingo')::date;
begin
  if jsonb_typeof(filters) is distinct from 'object' or length(query)>120 or skipped not between 0 and 120000
    or (from_day is not null and not isfinite(from_day)) or (to_day is not null and not isfinite(to_day))
    or to_day<from_day or status_key not in ('historical','draft','pending','approved','rejected','paid','voided','overdue') then
    raise exception 'Revisa los filtros de Gastos' using errcode='NV005'; end if;
  if section='categories' then
    return (select coalesce(jsonb_agg(to_jsonb(c) order by c.name,c.id),'[]') from public.expense_categories c where c.laundry_id=shop);
  elsif section='turns' then
    if staff='cashier' or branch_key is null then raise insufficient_privilege; end if;
    return nuvora_private.cash_turn_options(shop,branch_key,filters->>'currency');
  elsif section='recurrences' then
    if staff='cashier' then raise insufficient_privilege; end if;
    return (select coalesce(jsonb_agg(to_jsonb(r) order by r.next_on,r.id),'[]') from (
      select t.*,b.name branch,c.name category,today business_day
      from public.expense_recurrences t join public.branches b on (b.laundry_id,b.id)=(t.laundry_id,t.branch_id)
      join public.expense_categories c on (c.laundry_id,c.id)=(t.laundry_id,t.category_id)
      where t.laundry_id=shop and (branch_key is null or t.branch_id=branch_key)
        and nuvora_private.branch_access(shop,t.branch_id)
      order by t.next_on,t.id offset skipped limit 26
    ) r);
  elsif section='detail' then
    select * into e from public.expenses x where x.laundry_id=shop and x.id=(filters->>'id')::uuid
      and (branch_key is null or x.branch_id=branch_key) and nuvora_private.branch_access(shop,x.branch_id)
      and (staff<>'cashier' or x.created_by=actor);
    if not found then raise insufficient_privilege; end if;
    return to_jsonb(e)||jsonb_build_object(
      'branch',(select b.name from public.branches b where b.id=e.branch_id),
      'creator',nuvora_private.cash_member_name(shop,e.created_by),
      'approver',nuvora_private.cash_member_name(shop,e.approved_by),
      'payer',nuvora_private.cash_member_name(shop,e.paid_by),
      'files',(select coalesce(jsonb_agg(jsonb_build_object('id',f.id,'name',f.name,'path',f.path,'mime',f.mime,'created_at',f.created_at)
        order by f.created_at),'[]') from public.expense_attachments f join storage.objects o on o.bucket_id='expense-evidence' and o.name=f.path
        where f.expense_id=e.id and o.metadata ? 'size'),
      'disbursements',(select coalesce(jsonb_agg(to_jsonb(d)||jsonb_build_object('actor_name',nuvora_private.cash_member_name(shop,d.actor),
        'turn',s.number,'register',s.register_name_snapshot) order by d.occurred_at),'[]')
        from public.expense_disbursements d join public.cash_shifts s on (s.laundry_id,s.id)=(d.laundry_id,d.shift_id) where d.expense_id=e.id),
      'events',(select coalesce(jsonb_agg(to_jsonb(a) order by a.occurred_at desc,a.id desc),'[]') from (
        select x.id,x.occurred_at,x.cash_context details,nuvora_private.cash_member_name(shop,x.actor_id) actor
        from public.audit_log x where x.laundry_id=shop and x.entity_id=e.id and x.action='expense_activity'
        order by x.occurred_at desc,x.id desc limit 100
      ) a));
  end if;
  if section is null or section not in ('list','history','summary') then raise exception 'Sección de Gastos inválida' using errcode='NV005'; end if;
  with scope as materialized (
    select x.*,b.name branch
    from public.expenses x join public.branches b on (b.laundry_id,b.id)=(x.laundry_id,x.branch_id)
    where x.laundry_id=shop and (branch_key is null or x.branch_id=branch_key)
      and nuvora_private.branch_access(shop,x.branch_id) and (staff<>'cashier' or x.created_by=actor)
      and (selected_category is null or x.category_id=selected_category)
      and (status_key is null or status_key=x.state or (status_key='overdue' and x.due_on<today and x.state in ('pending','approved')))
      and (query='' or strpos(lower(concat_ws(' ',x.concept,x.provider,x.reference,x.category,
        'GAS-'||lpad(x.number::text,greatest(5,length(x.number::text)),'0'))),lower(query))>0)
  ), listed as materialized (
    select * from scope where (from_day is null or spent_on>=from_day) and (to_day is null or spent_on<=to_day)
      and (section<>'history' or state in ('historical','paid','voided','rejected'))
  ), page as (
    select id,number,branch,branch_id,category,category_id,concept,amount,currency,spent_on,due_on,state,revision,historical
    from listed order by spent_on desc,number desc offset skipped limit 25
  ), outflows as (
    select d.*,x.category,x.category_id,(d.occurred_at at time zone 'America/Santo_Domingo')::date as payment_day
    from public.expense_disbursements d join scope x on x.id=d.expense_id
    where section='summary' and d.kind in ('payment','recovery')
      and (from_day is null or d.occurred_at>=from_day::timestamp at time zone 'America/Santo_Domingo')
      and (to_day is null or d.occurred_at<(to_day::timestamp+interval '1 day') at time zone 'America/Santo_Domingo')
      and not exists(select from public.expense_disbursements undo where undo.original_id=d.id and undo.kind='correction')
  ), currency_scope as (
    select currency from listed union select currency from outflows
  ), totals as (
    select c.currency,count(x.id) registered,count(x.id) filter(where x.state='pending') pending,
      count(x.id) filter(where x.state='approved') approved,
      count(x.id) filter(where x.state in ('pending','approved') and x.due_on<today) overdue,
      count(x.id) filter(where x.state='historical') historical_count,
      coalesce(sum(x.amount) filter(where x.state='historical'),0) historical,
      coalesce(sum(x.amount) filter(where x.state in ('pending','approved')),0) unpaid,
      coalesce((select sum(o.amount) from outflows o where o.currency=c.currency and o.kind='payment'),0) paid,
      coalesce((select sum(o.amount) from outflows o where o.currency=c.currency and o.kind='recovery'),0) recovered
    from currency_scope c left join listed x on x.currency=c.currency group by c.currency
  )
  select case when section='summary' then jsonb_build_object(
    'totals',coalesce((select jsonb_agg(to_jsonb(t) order by t.currency) from totals t),'[]'),
    'categories',coalesce((select jsonb_agg(to_jsonb(t) order by t.amount desc,t.label) from (
      select o.currency,o.category label,sum(o.amount) amount from outflows o where o.kind='payment' group by o.currency,o.category
    ) t),'[]'),
    'trend',coalesce((select jsonb_agg(to_jsonb(t) order by t.label,t.currency) from (
      select o.currency,to_char(o.payment_day,'YYYY-MM') label,sum(o.amount) amount from outflows o
      where o.kind='payment' group by o.currency,to_char(o.payment_day,'YYYY-MM')
      order by label desc,currency limit 60
    ) t),'[]'))
    else jsonb_build_object('rows',coalesce((select jsonb_agg(to_jsonb(p) order by p.spent_on desc,p.number desc) from page p),'[]'),
      'total',(select count(*) from listed)) end into answer;
  return answer;
end $$;

create function public.expense_read(shop uuid,branch_key uuid,section text,filters jsonb) returns jsonb
language sql security invoker set search_path='' as $$
  select nuvora_private.expense_read(shop,branch_key,section,filters)
$$;
revoke all on function nuvora_private.expense_read(uuid,uuid,text,jsonb),public.expense_read(uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function nuvora_private.expense_read(uuid,uuid,text,jsonb),public.expense_read(uuid,uuid,text,jsonb) to authenticated;

create or replace function nuvora_private.cash_request_state(shop uuid,channel_key text,attempt uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare actor_id uuid:=auth.uid(); receipt nuvora_private.cash_request_receipts; branch_id uuid; doc uuid;
begin
  if actor_id is null or not nuvora_private.account_ready(actor_id) then raise insufficient_privilege; end if;
  if shop is null or attempt is null or channel_key is null or channel_key not in ('movement','correction','expense') then
    raise exception 'La solicitud es inválida' using errcode='NV005';
  end if;

  select * into receipt from nuvora_private.cash_request_receipts
    where (laundry_id,actor,channel,request_key)=(shop,actor_id,channel_key,attempt);
  if found and receipt.result is null then return '{"status":"rejected"}'::jsonb; end if;

  if channel_key='expense' then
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
      e.number as expense_number, d.kind as expense_operation,
      original.number as compensates, exists(select 1 from public.cash_movements x where x.laundry_id=shop and x.compensates=m.id) compensated,
      actor_role in ('owner','manager') and m.kind in ('manual_in','manual_out') and s.status='open'
        and nuvora_private.cash_responsible_enabled(shop,s.branch_id,s.register_id,s.responsible_id)
        and not exists(select 1 from public.cash_movements x where x.laundry_id=shop and x.compensates=m.id) can_compensate
    from public.cash_movements m join public.cash_shifts s on (s.laundry_id,s.id)=(m.laundry_id,m.shift_id)
    join public.cash_registers r on (r.laundry_id,r.id)=(m.laundry_id,m.register_id)
    join public.branches b on (b.laundry_id,b.id)=(m.laundry_id,m.branch_id)
    left join public.payments p on p.id=m.payment_id
    left join public.refunds f on f.id=m.refund_id
    left join public.expense_disbursements d on d.id=m.expense_disbursement_id
    left join public.expenses e on e.id=d.expense_id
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
      coalesce(sum(m.amount) filter(where m.kind='expense_payment' and m.physical_cash),0) expense_cash,
      coalesce(sum(m.amount) filter(where m.kind='expense_payment' and not m.physical_cash),0) expense_electronic,
      coalesce(sum(m.amount) filter(where m.kind='expense_recovery' and m.physical_cash),0) expense_recovery_cash,
      coalesce(sum(m.amount) filter(where m.kind='expense_recovery' and not m.physical_cash),0) expense_recovery_electronic,
      coalesce(sum(m.amount) filter(where m.kind='expense_correction' and m.physical_cash),0) expense_correction_cash,
      coalesce(sum(m.amount) filter(where m.kind='expense_correction' and not m.physical_cash),0) expense_correction_electronic,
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
