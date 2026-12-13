-- A mismatch aborts the migration before any historical row is touched.
do $$
begin
  if exists(select 1 from public.cash_shifts s left join public.cash_registers r
    on (r.laundry_id,r.id,r.branch_id,r.currency)=(s.laundry_id,s.register_id,s.branch_id,s.currency)
    where r.id is null) then
    raise exception 'Hay turnos inconsistentes con la sucursal o moneda de su caja. Requieren revisión antes de migrar';
  end if;
end $$;
alter table public.cash_registers add constraint cash_register_scope_key unique(laundry_id,id,branch_id,currency);
alter table public.cash_shifts
  add constraint cash_shift_scope_key unique(laundry_id,id),
  add constraint cash_shift_register_scope_fkey foreign key(laundry_id,register_id,branch_id,currency)
    references public.cash_registers(laundry_id,id,branch_id,currency),
  drop constraint cash_shifts_laundry_id_register_id_fkey,
  add column register_name_snapshot text,
  add column branch_name_snapshot text,
  add constraint cash_shift_names_consistent check(
    (register_name_snapshot is null and branch_name_snapshot is null)
    or (register_name_snapshot is not null and branch_name_snapshot is not null
      and char_length(btrim(register_name_snapshot)) between 2 and 80
      and char_length(btrim(branch_name_snapshot)) between 2 and 100));
alter table public.audit_log add column cash_context jsonb;

create function nuvora_private.append_audit(shop uuid,branch uuid,actor uuid,event text,entity uuid,details jsonb)
returns void language sql security definer set search_path='' as $$
  insert into public.audit_log(laundry_id,branch_id,actor_id,action,entity_id,cash_context)
  values(shop,branch,actor,event,entity,details)
$$;
revoke all on function nuvora_private.append_audit(uuid,uuid,uuid,text,uuid,jsonb) from public,anon,authenticated;

create function nuvora_private.branch_has_open_cash_shift(shop uuid,branch uuid)
returns boolean language sql stable set search_path='' as $$
  select exists(select 1 from public.cash_shifts where laundry_id=shop and branch_id=branch and status='open')
$$;
create function nuvora_private.prevent_branch_close_with_shift()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  -- The BEFORE UPDATE trigger holds the same branch row that openings lock FOR SHARE.
  if old.active and not new.active and nuvora_private.branch_has_open_cash_shift(old.laundry_id,old.id) then
    raise exception 'Finaliza los turnos de caja abiertos antes de archivar la sucursal';
  end if;
  return new;
end $$;
revoke all on function nuvora_private.branch_has_open_cash_shift(uuid,uuid),
  nuvora_private.prevent_branch_close_with_shift() from public,anon,authenticated;
create trigger cash_branch_deactivation before update of active on public.branches
  for each row execute function nuvora_private.prevent_branch_close_with_shift();
create trigger cash_shift_active_branch before insert on public.cash_shifts
  for each row execute function nuvora_private.reject_new_archived_branch_record();

create function nuvora_private.cash_responsible_enabled(shop uuid,branch uuid,register_key uuid,person uuid)
returns boolean language sql stable set search_path='' as $$
  select exists(select 1 from public.memberships m
    join public.branches b on b.laundry_id=m.laundry_id and b.id=branch and b.active
    where m.laundry_id=shop and m.user_id=person and m.active and nuvora_private.account_ready(m.user_id)
      and (m.role='owner' or (m.role='cashier'
        and exists(select 1 from public.membership_branches a where (a.laundry_id,a.user_id,a.branch_id)=(shop,person,branch))
        and exists(select 1 from public.cash_register_staff a where (a.laundry_id,a.user_id,a.register_id)=(shop,person,register_key)))))
$$;
revoke all on function nuvora_private.cash_responsible_enabled(uuid,uuid,uuid,uuid) from public,anon,authenticated;

create or replace function nuvora_private.manage_branch_retirement(p_shop uuid,p_branch uuid,p_action text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  selected public.branches;
  assigned boolean;
  pending boolean;
  history boolean;
  cash_open boolean;
begin
  if p_action in ('delete','archive','restore') then
    perform 1 from auth.users u where u.id=auth.uid() for share;
    perform 1 from public.memberships m where m.laundry_id=p_shop and m.user_id=auth.uid() for share;
  end if;
  if public.my_role(p_shop) is distinct from 'owner' then
    raise insufficient_privilege using message='Solo el propietario puede administrar el cierre de sucursales';
  end if;
  if p_action is null or p_action not in ('inspect','delete','archive','restore') then
    raise exception 'Acción de sucursal inválida';
  end if;

  if p_action='inspect' then
    select * into selected from public.branches where laundry_id=p_shop and id=p_branch;
  else
    select * into selected from public.branches where laundry_id=p_shop and id=p_branch for update;
  end if;
  if selected.id is null then raise exception 'La sucursal ya no está disponible'; end if;
  if selected.is_main then raise exception 'La sucursal principal no se puede eliminar ni archivar'; end if;

  if p_action='restore' then
    update public.branches set active=true where id=p_branch and active=false;
    return jsonb_build_object('action','restore');
  end if;
  assigned:=exists(select from public.membership_branches where laundry_id=p_shop and branch_id=p_branch);
  pending:=exists(select from public.orders where laundry_id=p_shop and branch_id=p_branch and status in ('received','washing','ready'))
    or exists(select from public.deliveries where laundry_id=p_shop and branch_id=p_branch and status in ('scheduled','in_transit'));
  cash_open:=nuvora_private.branch_has_open_cash_shift(p_shop,p_branch);
  history:=exists(select 1 from public.cash_registers where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.orders where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.deliveries where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.expenses where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.payments where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.billing_events where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.audit_log where laundry_id=p_shop and branch_id=p_branch
      and action not in ('branch_created','branch_edited','branch_enabled','branch_disabled','access_granted','access_removed'));

  if p_action='inspect' then
    return jsonb_build_object('history',history,'assigned',assigned,'pending',pending)
      ||case when cash_open then '{"cash_open":true}'::jsonb else '{}'::jsonb end;
  end if;
  if cash_open then raise exception 'Finaliza los turnos de caja abiertos antes de archivar la sucursal'; end if;
  if p_action='archive' then
    if pending then raise exception 'Completa las órdenes y entregas pendientes antes de archivar la sucursal'; end if;
    update public.branches set active=false where id=p_branch and active=true;
    return jsonb_build_object('action','archive');
  end if;

  if assigned then raise exception 'Reasigna el personal antes de eliminar la sucursal'; end if;
  if history then raise exception 'La sucursal tiene historial. Puedes archivarla'; end if;
  begin
    update public.audit_log set branch_id=null where laundry_id=p_shop and branch_id=p_branch;
    delete from public.branches where laundry_id=p_shop and id=p_branch;
    perform nuvora_private.append_audit(p_shop,null,auth.uid(),'branch_deleted',p_branch);
  exception when foreign_key_violation then
    raise exception 'La sucursal conserva registros asociados. Puedes archivarla';
  end;
  return jsonb_build_object('action','delete');
end $$;

create or replace function nuvora_private.cash_command(shop uuid,command text,target uuid,payload jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); actor_role public.staff_role; responsible uuid; responsible_role public.staff_role;
  register_row public.cash_registers; shift_row public.cash_shifts;
  previous_branch uuid; branch_key uuid; request_key uuid; currency_code text;
  target_name text; description_value text; notes_value text; reason text; fund numeric; enabled boolean;
  staff uuid[]:='{}'; locked_users uuid[]; old_staff uuid[]; invalid boolean; event text;
  details jsonb; branch_label text; shift_key uuid;
begin
  if actor is null then raise insufficient_privilege; end if;
  if command not in ('save','toggle','assign','open','finish') or command is null
    or jsonb_typeof(payload) is distinct from 'object' then raise exception 'Operación de caja inválida'; end if;
  if command='open' then responsible:=coalesce((payload->>'responsible')::uuid,actor); end if;
  if command='assign' then
    if jsonb_typeof(payload->'users') is distinct from 'array' or jsonb_array_length(payload->'users')>500 then
      raise exception 'La lista de responsables es inválida';
    end if;
    select coalesce(array_agg(distinct v::uuid),'{}') into staff from jsonb_array_elements_text(payload->'users') v;
  end if;
  if array_position(staff,null) is not null then raise exception 'La lista de responsables es inválida'; end if;
  -- Account updates can run provisioning hooks. Lock those rows before memberships.
  perform 1 from auth.users u where u.id in (actor,responsible) or u.id=any(staff) order by u.id for share;
  if not nuvora_private.account_ready(actor) then raise insufficient_privilege; end if;
  -- Lock memberships in UUID order, then branches, permissions, register and shift.
  perform 1 from public.memberships m where m.laundry_id=shop and (m.user_id in (actor,responsible) or m.user_id=any(staff))
    order by m.user_id for share;
  actor_role:=public.my_role(shop);
  if actor_role is null or actor_role not in ('owner','manager','cashier')
    or (command in ('save','toggle','assign') and actor_role<>'owner')
    or (command='open' and (actor_role='manager' or (actor_role='cashier' and actor<>responsible))) then
    raise insufficient_privilege using message='No tienes permiso para esta operación de caja';
  end if;

  if command='finish' then
    shift_key:=target;
    select r.register_id into target from public.cash_shifts r where r.laundry_id=shop and r.id=shift_key;
    if not found then raise insufficient_privilege; end if;
  end if;

  if target is not null then
    select r.branch_id into previous_branch from public.cash_registers r where r.laundry_id=shop and r.id=target;
    if not found then raise insufficient_privilege using message='Caja no disponible'; end if;
  end if;
  branch_key:=case when command='save' then (payload->>'branch')::uuid else previous_branch end;
  if branch_key is null then raise exception 'Selecciona una sucursal'; end if;
  perform 1 from public.branches b where b.laundry_id=shop and b.id in (previous_branch,branch_key)
    order by b.id for share;
  select b.name into branch_label from public.branches b where b.laundry_id=shop and b.id=branch_key;
  locked_users:=staff||array[case when actor_role<>'owner' then actor end,responsible];
  perform 1 from public.membership_branches a where a.laundry_id=shop and a.branch_id=branch_key
    and a.user_id=any(locked_users) order by a.user_id for share;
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

  if command='finish' then
    select * into strict shift_row from public.cash_shifts s where s.laundry_id=shop and s.id=shift_key for update;
    if actor_role='cashier' and shift_row.responsible_id<>actor then raise insufficient_privilege; end if;
    reason:=btrim(payload->>'reason');
    if coalesce(char_length(reason),0) not between 3 and 300 then raise exception 'Indica un motivo de 3 a 300 caracteres'; end if;
    if shift_row.status='finished' then
      if shift_row.finished_by=actor and shift_row.finish_reason=reason then return shift_row.id; end if;
      raise exception 'El turno ya fue finalizado';
    end if;
    -- Before Phase 2 attaches any financial movement, gate this transition on the absence of movements.
    update public.cash_shifts set status='finished',finished_at=clock_timestamp(),finished_by=actor,
      finished_by_name=nuvora_private.cash_member_name(shop,actor),finish_reason=reason where id=shift_row.id;
    perform nuvora_private.append_audit(shop,shift_row.branch_id,actor,'cash_shift_finished',shift_row.id);
    return shift_row.id;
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
        select jsonb_build_object('removed',coalesce(jsonb_agg(user_id order by user_id),'[]')) into details
          from public.cash_register_staff where laundry_id=shop and register_id=target;
        delete from public.cash_register_staff where laundry_id=shop and register_id=target;
      end if;
      update public.cash_registers set branch_id=branch_key,name=target_name,description=description_value,
        revision=revision+1,updated_at=clock_timestamp() where id=target;
      details:=coalesce(details,'{}')||jsonb_build_object('previous_name',register_row.name,'name',target_name,
        'previous_branch',previous_branch,'branch',branch_key,'description_changed',register_row.description is distinct from description_value);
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
    details:=jsonb_build_object('active',enabled);
    event:=case when enabled then 'cash_register_enabled' else 'cash_register_disabled' end;
  elsif command='assign' then
    select coalesce(array_agg(a.user_id order by a.user_id),'{}') into old_staff
      from public.cash_register_staff a where a.laundry_id=shop and a.register_id=target;
    select s.responsible_id into responsible from public.cash_shifts s
      where s.laundry_id=shop and s.register_id=target and s.status='open';
    if responsible=any(old_staff) and not (responsible=any(staff)) then
      raise exception 'El responsable de un turno abierto debe conservar su asignación';
    end if;
    select exists(select 1 from unnest(staff) person where (person=responsible and person=any(old_staff)) is not true and not exists(
      select 1 from public.memberships m join public.membership_branches a using(laundry_id,user_id)
      join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
      where m.laundry_id=shop and m.user_id=person and m.active and m.role='cashier' and a.branch_id=branch_key
        and b.active and nuvora_private.account_ready(person))) into invalid;
    if invalid then raise exception 'Selecciona únicamente cajeros activos con acceso a la sucursal'; end if;
    delete from public.cash_register_staff where laundry_id=shop and register_id=target and not (user_id=any(staff));
    insert into public.cash_register_staff(laundry_id,register_id,user_id)
      select shop,target,unnest(staff) on conflict do nothing;
    update public.cash_registers set revision=revision+1,updated_at=clock_timestamp() where id=target;
    details:=jsonb_build_object(
      'added',array(select i from unnest(staff) i where not (i=any(old_staff)) order by i),
      'removed',array(select i from unnest(old_staff) i where not (i=any(staff)) order by i));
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
      if not nuvora_private.cash_responsible_enabled(shop,branch_key,target,responsible) then
        raise insufficient_privilege using message='El responsable no tiene autorización para esta caja'; end if;
    end if;
    insert into public.cash_shifts(laundry_id,register_id,branch_id,request_id,responsible_id,responsible_name,
      opened_by,opened_by_name,opening_fund,currency,notes,register_name_snapshot,branch_name_snapshot)
      values(shop,target,branch_key,request_key,responsible,nuvora_private.cash_member_name(shop,responsible),
        actor,nuvora_private.cash_member_name(shop,actor),fund,register_row.currency,notes_value,register_row.name,branch_label)
      returning id into target;
    event:='cash_shift_opened';
  end if;
  if details is null then perform nuvora_private.append_audit(shop,branch_key,actor,event,target);
  else perform nuvora_private.append_audit(shop,branch_key,actor,event,target,details); end if;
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

create or replace function nuvora_private.cash_read(shop uuid,branch uuid,section text,filters jsonb) returns jsonb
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
  if section='opening' then
    select jsonb_build_object('status',s.status,'id',s.id,'number',s.number) into output
      from public.cash_shifts s where s.laundry_id=shop and s.opened_by=actor and s.request_id=(filters->>'request')::uuid
        and s.register_id=(filters->>'id')::uuid and nuvora_private.cash_visible(shop,s.register_id,s.branch_id,actor_role);
    return output;
  end if;
  if section='staff' then
    if actor_role<>'owner' then raise insufficient_privilege; end if;
    register_key:=(filters->>'id')::uuid;
    select r.branch_id into register_branch from public.cash_registers r where r.laundry_id=shop and r.id=register_key;
    if not found then raise insufficient_privilege; end if;
    select coalesce(jsonb_agg(jsonb_build_object('id',person.user_id,'name',nuvora_private.cash_member_name(shop,person.user_id),
      'assigned',person.assigned,'locked',person.locked,'enabled',person.enabled) order by person.staff_name,person.user_id),'[]')
    into output from (
      select m.user_id,m.staff_name,
        (a.user_id is not null) as assigned,(a.user_id is not null and s.id is not null) as locked,
        (m.role='cashier' and m.active and b.active and seat.user_id is not null and nuvora_private.account_ready(m.user_id)) as enabled
      from public.memberships m join public.branches b on b.laundry_id=m.laundry_id and b.id=register_branch
      left join public.membership_branches seat on (seat.laundry_id,seat.user_id,seat.branch_id)=(shop,m.user_id,register_branch)
      left join public.cash_register_staff a on (a.laundry_id,a.register_id,a.user_id)=(shop,register_key,m.user_id)
      left join public.cash_shifts s on (s.laundry_id,s.register_id,s.responsible_id,s.status)=(shop,register_key,m.user_id,'open')
      where m.laundry_id=shop
    ) person where person.enabled or person.locked;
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
      and (filters->>'id' is null or r.id=(filters->>'id')::uuid)
      and (search='' or strpos(lower(r.name||' CAJ-'||lpad(r.number::text,greatest(4,length(r.number::text)),'0')),search)>0)
  ), register_page as (
    select r.* from register_matches r order by
      case when section='summary' then case r.state when 'open' then 0 when 'available' then 1 else 2 end else 0 end,
      r.name,r.id offset skipped limit 12
  ), shift_matches as (
    select s.id,s.number,s.status,s.opened_at,s.opening_fund,s.currency,s.notes,s.responsible_name,
      s.opened_by_name,s.finished_by_name,s.finished_at,s.finish_reason,coalesce(s.register_name_snapshot,r.name) as register_name,r.number as register_number,
      coalesce(s.branch_name_snapshot,r.branch_name) as branch_name,
      (s.register_name_snapshot is null) as legacy_names,
      (s.status='open' and not nuvora_private.cash_responsible_enabled(shop,s.branch_id,s.register_id,s.responsible_id)) as needs_supervision,
      s.status='open' and (actor_role<>'cashier' or s.responsible_id=actor) as can_finish
    from public.cash_shifts s join scoped r on r.id=s.register_id
    where s.laundry_id=shop and section in ('shifts','history') and nuvora_private.branch_access(shop,s.branch_id)
      and (section<>'shifts' or s.status='open') and (filter_state='' or s.status=filter_state)
      and (register_filter='' or strpos(lower(coalesce(s.register_name_snapshot,r.name)||' CAJ-'||lpad(r.number::text,greatest(4,length(r.number::text)),'0')),register_filter)>0)
      and (responsible_filter='' or strpos(lower(s.responsible_name),responsible_filter)>0)
      and (search='' or strpos(lower('TUR-'||lpad(s.number::text,greatest(5,length(s.number::text)),'0')||' '||s.responsible_name||' '||coalesce(s.register_name_snapshot,r.name)),search)>0)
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
