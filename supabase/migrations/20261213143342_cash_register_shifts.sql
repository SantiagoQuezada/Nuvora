create table public.cash_registers (
  id uuid primary key default gen_random_uuid(), laundry_id uuid not null references public.laundries,
  branch_id uuid not null, number bigint generated always as identity,
  name text not null check(char_length(btrim(name)) between 2 and 80),
  description text check(char_length(description)<=500), currency text not null check(currency ~ '^[A-Z]{3}$'),
  active boolean not null default true, revision integer not null default 0,
  created_at timestamptz not null default statement_timestamp(), updated_at timestamptz not null default statement_timestamp(),
  unique(laundry_id,id), unique(laundry_id,number),
  foreign key(laundry_id,branch_id) references public.branches(laundry_id,id)
);
create unique index cash_register_branch_name on public.cash_registers(laundry_id,branch_id,lower(btrim(name)));
create table public.cash_register_staff (
  laundry_id uuid not null, register_id uuid not null, user_id uuid not null,
  primary key(laundry_id,register_id,user_id),
  foreign key(laundry_id,register_id) references public.cash_registers(laundry_id,id),
  foreign key(laundry_id,user_id) references public.memberships(laundry_id,user_id) on delete cascade
);
create index cash_register_staff_user on public.cash_register_staff(laundry_id,user_id,register_id);
create table public.cash_shifts (
  id uuid primary key default gen_random_uuid(), laundry_id uuid not null, register_id uuid not null, branch_id uuid not null,
  number bigint generated always as identity, request_id uuid not null,
  responsible_id uuid not null, responsible_name text not null, opened_by uuid not null, opened_by_name text not null,
  opened_at timestamptz not null default clock_timestamp(),
  opening_fund numeric not null check(opening_fund between 0 and 999999999999.99 and scale(opening_fund)<=2),
  currency text not null check(currency ~ '^[A-Z]{3}$'), notes text check(char_length(notes)<=500),
  status text not null default 'open' check(status in ('open','finished')),
  finished_at timestamptz, finished_by uuid, finished_by_name text, finish_reason text,
  check((status='open' and finished_at is null and finished_by is null and finished_by_name is null and finish_reason is null)
    or (status='finished' and finished_at is not null and finished_at>=opened_at and finished_by is not null and finished_by_name is not null
      and finish_reason is not null and char_length(finish_reason) between 3 and 300)),
  unique(laundry_id,request_id), unique(laundry_id,number),
  foreign key(laundry_id,register_id) references public.cash_registers(laundry_id,id),
  foreign key(laundry_id,branch_id) references public.branches(laundry_id,id),
  foreign key(laundry_id,responsible_id) references public.memberships(laundry_id,user_id),
  foreign key(laundry_id,opened_by) references public.memberships(laundry_id,user_id),
  foreign key(laundry_id,finished_by) references public.memberships(laundry_id,user_id)
);
create unique index cash_shift_one_open_register on public.cash_shifts(laundry_id,register_id) where status='open';
create unique index cash_shift_one_open_responsible on public.cash_shifts(laundry_id,responsible_id) where status='open';
create index cash_shift_register_history on public.cash_shifts(laundry_id,register_id,opened_at desc);
create index cash_shift_branch_history on public.cash_shifts(laundry_id,branch_id,opened_at desc);
create index cash_shift_responsible_history on public.cash_shifts(laundry_id,responsible_id,opened_at desc);

alter table public.cash_registers enable row level security;
alter table public.cash_register_staff enable row level security;
alter table public.cash_shifts enable row level security;
revoke all on public.cash_registers,public.cash_register_staff,public.cash_shifts from public,anon,authenticated;
-- These tables are accessed only through scoped RPCs. RLS defaults to deny for direct requests.

do $$
declare previous text;
begin
  select pg_get_expr(conbin,conrelid) into strict previous from pg_constraint
    where conrelid='public.audit_log'::regclass and conname='audit_log_action_check';
  alter table public.audit_log drop constraint audit_log_action_check;
  execute format('alter table public.audit_log add constraint audit_log_action_check check ((%s) or action in
    (''cash_register_created'',''cash_register_changed'',''cash_register_enabled'',''cash_register_disabled'',
     ''cash_staff_changed'',''cash_shift_opened'',''cash_shift_finished''))',previous);
end $$;

create function nuvora_private.cash_member_name(shop uuid,person uuid) returns text
language sql stable set search_path='' as $$
  select coalesce(nullif(btrim(m.staff_name),''),nullif(btrim(concat_ws(' ',u.raw_user_meta_data->>'first_name',u.raw_user_meta_data->>'last_name')),''),
    'Usuario de caja')
  from public.memberships m left join auth.users u on u.id=m.user_id
  where m.laundry_id=shop and m.user_id=person
$$;

create function nuvora_private.cash_visible(shop uuid,register_key uuid,branch_key uuid,actor_role public.staff_role)
returns boolean language sql stable set search_path='' as $$
  select nuvora_private.branch_access(shop,branch_key) and
    (actor_role in ('owner','manager') or (actor_role='cashier' and exists(select 1 from public.cash_register_staff a
      where a.laundry_id=shop and a.register_id=register_key and a.user_id=auth.uid())))
$$;

create function nuvora_private.cash_command(shop uuid,command text,target uuid,payload jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); actor_role public.staff_role; responsible uuid; responsible_role public.staff_role;
  register_row public.cash_registers; shift_row public.cash_shifts;
  previous_branch uuid; branch_key uuid; request_key uuid; currency_code text;
  target_name text; description_value text; notes_value text; reason text; fund numeric; enabled boolean;
  staff uuid[]; invalid boolean; event text;
begin
  if actor is null or not nuvora_private.account_ready(actor) then raise insufficient_privilege; end if;
  if command not in ('save','toggle','assign','open','finish') or command is null
    or jsonb_typeof(payload) is distinct from 'object' then raise exception 'Operación de caja inválida'; end if;
  if command='open' then responsible:=coalesce((payload->>'responsible')::uuid,actor); end if;
  -- Follow staff provisioning: lock memberships, then branches, then the module rows.
  perform 1 from public.memberships m where m.laundry_id=shop and m.user_id in (actor,responsible)
    order by m.user_id for share;
  actor_role:=public.my_role(shop);
  if actor_role is null or actor_role not in ('owner','manager','cashier')
    or (command in ('save','toggle','assign') and actor_role<>'owner')
    or (command='open' and (actor_role='manager' or (actor_role='cashier' and actor<>responsible))) then
    raise insufficient_privilege using message='No tienes permiso para esta operación de caja';
  end if;

  if command='finish' then
    select * into shift_row from public.cash_shifts s where s.laundry_id=shop and s.id=target for update;
    if not found or not nuvora_private.cash_visible(shop,shift_row.register_id,shift_row.branch_id,actor_role)
      or (actor_role='cashier' and shift_row.responsible_id<>actor) then raise insufficient_privilege; end if;
    reason:=btrim(payload->>'reason');
    if coalesce(char_length(reason),0) not between 3 and 300 then raise exception 'Indica un motivo de 3 a 300 caracteres'; end if;
    if shift_row.status='finished' then
      if shift_row.finished_by=actor and shift_row.finish_reason=reason then return shift_row.id; end if;
      raise exception 'El turno ya fue finalizado';
    end if;
    -- Phase 1 has no financial relation to shifts. The movement migration must replace this
    -- provisional transition before permitting any movement to reference a shift.
    update public.cash_shifts set status='finished',finished_at=clock_timestamp(),finished_by=actor,
      finished_by_name=nuvora_private.cash_member_name(shop,actor),finish_reason=reason where id=shift_row.id;
    perform nuvora_private.append_audit(shop,shift_row.branch_id,actor,'cash_shift_finished',shift_row.id);
    return shift_row.id;
  end if;

  if target is not null then
    select r.branch_id into previous_branch from public.cash_registers r where r.laundry_id=shop and r.id=target;
    if not found then raise insufficient_privilege using message='Caja no disponible'; end if;
  end if;
  branch_key:=case when command='save' then (payload->>'branch')::uuid else previous_branch end;
  if branch_key is null then raise exception 'Selecciona una sucursal'; end if;
  perform 1 from public.branches b where b.laundry_id=shop and b.id in (previous_branch,branch_key)
    order by b.id for share;
  if not nuvora_private.branch_access(shop,branch_key) then raise insufficient_privilege using message='Sucursal no autorizada'; end if;
  if target is not null then
    select * into strict register_row from public.cash_registers r where r.laundry_id=shop and r.id=target for update;
    if register_row.branch_id<>previous_branch then raise exception 'La sucursal de la caja cambió. Actualiza la pantalla'; end if;
    if not nuvora_private.cash_visible(shop,target,previous_branch,actor_role) then raise insufficient_privilege; end if;
    if command in ('save','toggle','assign') and (payload->>'revision')::integer is distinct from register_row.revision then
      raise exception 'La caja cambió. Actualiza la pantalla';
    end if;
  elsif command<>'save' then raise exception 'Selecciona una caja';
  end if;

  if command='save' then
    target_name:=btrim(payload->>'name'); description_value:=nullif(btrim(payload->>'description'),'');
    if coalesce(char_length(target_name),0) not between 2 and 80 or char_length(description_value)>500 then
      raise exception 'Revisa el nombre o la descripción de la caja';
    end if;
    if branch_key is distinct from previous_branch and not exists(select 1 from public.branches b
      where b.laundry_id=shop and b.id=branch_key and b.active) then raise exception 'La sucursal está inactiva'; end if;
    if target is null then
      select l.currency into strict currency_code from public.laundries l where l.id=shop;
      insert into public.cash_registers(laundry_id,branch_id,name,description,currency)
        values(shop,branch_key,target_name,description_value,currency_code) returning id into target;
      event:='cash_register_created';
    else
      if branch_key<>previous_branch then
        if exists(select 1 from public.cash_shifts where laundry_id=shop and register_id=target) then
          raise exception 'Una caja con historial conserva su sucursal';
        end if;
        delete from public.cash_register_staff where laundry_id=shop and register_id=target;
      end if;
      update public.cash_registers set branch_id=branch_key,name=target_name,description=description_value,
        revision=revision+1,updated_at=clock_timestamp() where id=target;
      event:='cash_register_changed';
    end if;
  elsif command='toggle' then
    enabled:=(payload->>'active')::boolean;
    if enabled is null then raise exception 'Selecciona el estado de la caja'; end if;
    if enabled=register_row.active then return target; end if;
    if not enabled and exists(select 1 from public.cash_shifts where laundry_id=shop and register_id=target and status='open') then
      raise exception 'Finaliza el turno abierto antes de desactivar la caja';
    end if;
    if enabled and not exists(select 1 from public.branches where laundry_id=shop and id=branch_key and active) then
      raise exception 'La sucursal está inactiva';
    end if;
    update public.cash_registers set active=enabled,revision=revision+1,updated_at=clock_timestamp() where id=target;
    event:=case when enabled then 'cash_register_enabled' else 'cash_register_disabled' end;
  elsif command='assign' then
    if jsonb_typeof(payload->'users') is distinct from 'array' or jsonb_array_length(payload->'users')>500 then
      raise exception 'La lista de responsables es inválida';
    end if;
    select coalesce(array_agg(distinct v::uuid),'{}') into staff from jsonb_array_elements_text(payload->'users') v;
    select exists(select 1 from unnest(staff) person where not exists(
      select 1 from public.memberships m join public.membership_branches a using(laundry_id,user_id)
      join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
      where m.laundry_id=shop and m.user_id=person and m.active and m.role='cashier' and a.branch_id=branch_key
        and b.active and nuvora_private.account_ready(person))) into invalid;
    if invalid then raise exception 'Selecciona únicamente cajeros activos con acceso a la sucursal'; end if;
    delete from public.cash_register_staff where laundry_id=shop and register_id=target and not (user_id=any(staff));
    insert into public.cash_register_staff(laundry_id,register_id,user_id)
      select shop,target,unnest(staff) on conflict do nothing;
    update public.cash_registers set revision=revision+1,updated_at=clock_timestamp() where id=target;
    event:='cash_staff_changed';
  else
    request_key:=(payload->>'request')::uuid;
    notes_value:=nullif(btrim(payload->>'notes'),'');
    if request_key is null or coalesce(payload->>'fund','') !~ '^[0-9]{1,12}(\.[0-9]{1,2})?$'
      or char_length(notes_value)>500 then raise exception 'Indica un fondo inicial válido de hasta dos decimales y revisa las observaciones'; end if;
    fund:=(payload->>'fund')::numeric;
    select * into shift_row from public.cash_shifts s where s.laundry_id=shop and s.request_id=request_key;
    if found then
      if shift_row.opened_by<>actor or shift_row.responsible_id<>responsible or shift_row.register_id<>target
        or shift_row.opening_fund<>fund or shift_row.notes is distinct from notes_value then
        raise exception 'La solicitud de apertura ya se utilizó con otros datos';
      end if;
      return shift_row.id;
    end if;
    if not register_row.active or not exists(select 1 from public.branches where laundry_id=shop and id=branch_key and active)
      then raise exception 'La caja o la sucursal están inactivas'; end if;
    if exists(select 1 from public.cash_shifts where laundry_id=shop and register_id=target and status='open') then
      raise exception 'La caja ya tiene un turno abierto';
    end if;
    select m.role into responsible_role from public.memberships m
      where m.laundry_id=shop and m.user_id=responsible and m.active and nuvora_private.account_ready(m.user_id);
    if responsible_role is null or responsible_role not in ('owner','cashier') then
      raise insufficient_privilege using message='El responsable no puede abrir turnos'; end if;
    if responsible_role='cashier' then
      perform 1 from public.membership_branches a where a.laundry_id=shop and a.user_id=responsible and a.branch_id=branch_key for share;
      if not found or not exists(select 1 from public.cash_register_staff a
        where a.laundry_id=shop and a.register_id=target and a.user_id=responsible) then
        raise insufficient_privilege using message='El responsable no tiene autorización para esta caja'; end if;
    end if;
    insert into public.cash_shifts(laundry_id,register_id,branch_id,request_id,responsible_id,responsible_name,
      opened_by,opened_by_name,opening_fund,currency,notes)
      values(shop,target,branch_key,request_key,responsible,nuvora_private.cash_member_name(shop,responsible),
        actor,nuvora_private.cash_member_name(shop,actor),fund,register_row.currency,notes_value)
      returning id into target;
    event:='cash_shift_opened';
  end if;
  perform nuvora_private.append_audit(shop,branch_key,actor,event,target);
  return target;
exception when unique_violation then
  get stacked diagnostics event=constraint_name;
  case event when 'cash_register_branch_name' then raise exception 'Ya existe una caja con ese nombre en la sucursal';
    when 'cash_shift_one_open_register' then raise exception 'La caja ya tiene un turno abierto';
    when 'cash_shift_one_open_responsible' then raise exception 'El responsable ya tiene un turno abierto en la lavandería';
    when 'cash_shifts_laundry_id_request_id_key' then raise exception 'La solicitud de apertura ya se utilizó en otra caja';
    else raise;
  end case;
end $$;
create function nuvora_private.cash_read(shop uuid,branch uuid,section text,filters jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); actor_role public.staff_role:=public.my_role(shop);
  search text:=lower(btrim(coalesce(filters->>'search','')));
  register_filter text:=lower(btrim(coalesce(filters->>'register','')));
  responsible_filter text:=lower(btrim(coalesce(filters->>'responsible','')));
  filter_state text:=coalesce(filters->>'state',''); start_day date:=(filters->>'from')::date; end_day date:=(filters->>'to')::date;
  skipped integer:=coalesce((filters->>'offset')::integer,0);
  register_key uuid; register_branch uuid; output jsonb;
begin
  if actor is null or actor_role is null or actor_role not in ('owner','manager','cashier')
    or (branch is not null and not nuvora_private.branch_access(shop,branch)) then raise insufficient_privilege; end if;
  if jsonb_typeof(filters) is distinct from 'object' or skipped not between 0 and 120000
    or greatest(length(search),length(register_filter),length(responsible_filter))>100
    or filter_state not in ('','open','finished','available','inactive')
    or (start_day is not null and not isfinite(start_day)) or (end_day is not null and not isfinite(end_day))
    or end_day<start_day then raise exception 'Revisa los filtros de caja'; end if;
  if section='staff' then
    if actor_role<>'owner' then raise insufficient_privilege; end if;
    register_key:=(filters->>'id')::uuid;
    select r.branch_id into register_branch from public.cash_registers r where r.laundry_id=shop and r.id=register_key;
    if not found then raise insufficient_privilege; end if;
    select coalesce(jsonb_agg(jsonb_build_object('id',m.user_id,'name',nuvora_private.cash_member_name(shop,m.user_id),
      'assigned',exists(select 1 from public.cash_register_staff a where a.laundry_id=shop and a.register_id=register_key and a.user_id=m.user_id))
      order by m.staff_name,m.user_id),'[]') into output
    from public.memberships m join public.membership_branches a using(laundry_id,user_id)
    join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
    where m.laundry_id=shop and a.branch_id=register_branch and m.active and m.role='cashier'
      and b.active and nuvora_private.account_ready(m.user_id);
    return output;
  end if;
  if section is null or section not in ('summary','registers','shifts','history') then raise exception 'Sección de caja inválida'; end if;

  with scoped as materialized (
    select r.id,r.number,r.name,r.description,r.branch_id,r.currency,r.active,r.revision,r.created_at,r.updated_at,
      b.name as branch_name,b.active as branch_active,
      exists(select 1 from public.cash_shifts s where s.laundry_id=shop and s.register_id=r.id) has_history,
      s.id as open_shift,s.opening_fund,s.currency as shift_currency,
      case when s.id is not null then 'open' when r.active and b.active then 'available' else 'inactive' end as state
    from public.cash_registers r join public.branches b on (b.laundry_id,b.id)=(r.laundry_id,r.branch_id)
    left join public.cash_shifts s on s.laundry_id=r.laundry_id and s.register_id=r.id and s.status='open'
    where r.laundry_id=shop and (branch is null or branch=r.branch_id)
      and nuvora_private.cash_visible(shop,r.id,r.branch_id,actor_role)
  ), register_matches as (
    select r.* from scoped r where section in ('summary','registers')
      and (filter_state='' or r.state=filter_state)
      and (search='' or strpos(lower(r.name||' CAJ-'||lpad(r.number::text,greatest(4,length(r.number::text)),'0')),search)>0)
  ), register_page as (
    select r.* from register_matches r order by
      case when section='summary' then case r.state when 'open' then 0 when 'available' then 1 else 2 end else 0 end,
      r.name,r.id offset skipped limit 12
  ), shift_matches as (
    select s.id,s.number,s.status,s.opened_at,s.opening_fund,s.currency,s.notes,s.responsible_name,
      s.opened_by_name,s.finished_by_name,s.finished_at,s.finish_reason,r.name as register_name,r.number as register_number,
      r.branch_name,s.status='open' and (actor_role<>'cashier' or s.responsible_id=actor) as can_finish
    from public.cash_shifts s join scoped r on r.id=s.register_id
    where s.laundry_id=shop and section in ('shifts','history') and nuvora_private.branch_access(shop,s.branch_id)
      and (section<>'shifts' or s.status='open') and (filter_state='' or s.status=filter_state)
      and (register_filter='' or strpos(lower(r.name||' CAJ-'||lpad(r.number::text,greatest(4,length(r.number::text)),'0')),register_filter)>0)
      and (responsible_filter='' or strpos(lower(s.responsible_name),responsible_filter)>0)
      and (search='' or strpos(lower('TUR-'||lpad(s.number::text,greatest(5,length(s.number::text)),'0')||' '||s.responsible_name||' '||r.name),search)>0)
      and (start_day is null or s.opened_at>=start_day::timestamp at time zone 'America/Santo_Domingo')
      and (end_day is null or s.opened_at<(end_day+1)::timestamp at time zone 'America/Santo_Domingo')
  ), shift_page as (
    select * from shift_matches order by opened_at desc,id desc offset skipped limit 12
  )
  select jsonb_build_object(
    'metrics',case when section='summary' then (select jsonb_build_object('registered',count(*),'active',count(*) filter(where active),
      'available',count(*) filter(where scoped.state='available'),'opened',count(open_shift),
      'funds',coalesce((select jsonb_agg(to_jsonb(f) order by f.currency) from (select shift_currency currency,sum(opening_fund) amount
        from scoped where open_shift is not null group by shift_currency) f),'[]')) from scoped) end,
    'total',case when section in ('summary','registers') then (select count(*) from register_matches) else (select count(*) from shift_matches) end,
    'registers',coalesce((select jsonb_agg(to_jsonb(r)-'opening_fund'-'shift_currency' order by
      case when section='summary' then case r.state when 'open' then 0 when 'available' then 1 else 2 end else 0 end,
      r.name,r.id) from register_page r),'[]'),
    'shifts',coalesce((select jsonb_agg(to_jsonb(s) order by s.opened_at desc,s.id desc) from shift_page s),'[]')
  ) into output;
  return output;
end $$;

create function public.cash_read(shop uuid,branch uuid,section text,filters jsonb) returns jsonb
language sql stable security invoker set search_path='' as $$
  select nuvora_private.cash_read(shop,branch,section,filters)
$$;
create function public.cash_command(shop uuid,command text,target uuid,payload jsonb) returns uuid
language sql security invoker set search_path='' as $$
  select nuvora_private.cash_command(shop,command,target,payload)
$$;
revoke all on function nuvora_private.cash_member_name(uuid,uuid),nuvora_private.cash_visible(uuid,uuid,uuid,public.staff_role),
  nuvora_private.cash_read(uuid,uuid,text,jsonb),nuvora_private.cash_command(uuid,text,uuid,jsonb),
  public.cash_read(uuid,uuid,text,jsonb),public.cash_command(uuid,text,uuid,jsonb) from public,anon,authenticated;
grant execute on function nuvora_private.cash_read(uuid,uuid,text,jsonb),nuvora_private.cash_command(uuid,text,uuid,jsonb),
  public.cash_read(uuid,uuid,text,jsonb),public.cash_command(uuid,text,uuid,jsonb) to authenticated;
