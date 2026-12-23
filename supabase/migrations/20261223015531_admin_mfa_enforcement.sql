-- Require signed TOTP assurance for sensitive account and company mutations.
-- Existing role, branch, initial-password and company-handoff rules remain in place.
create function nuvora_private.admin_mfa_verified() returns boolean
language sql stable security invoker set search_path='' as $$
  select auth.uid() is not null and coalesce(auth.jwt()->>'aal'='aal2',false)
    and exists(select from jsonb_array_elements(
      case when jsonb_typeof(auth.jwt()->'amr')='array' then auth.jwt()->'amr' else '[]'::jsonb end
    ) item where item->>'method'='totp')
$$;
revoke all on function nuvora_private.admin_mfa_verified() from public,anon,authenticated,service_role;
grant execute on function nuvora_private.admin_mfa_verified() to authenticated;

create function nuvora_private.require_admin_mfa() returns void
language plpgsql stable set search_path='' as $$
begin
  if not nuvora_private.admin_mfa_verified() then
    raise insufficient_privilege using message='Confirma tu identidad con el autenticador antes de continuar';
  end if;
end $$;
revoke all on function nuvora_private.require_admin_mfa() from public,anon,authenticated,service_role;

-- Edge checks the caller's signed JWT through this invoker before using its service credential.
create function public.admin_mfa_verified() returns boolean
language sql stable security invoker set search_path='' as $$ select nuvora_private.admin_mfa_verified() $$;
revoke all on function public.admin_mfa_verified() from public,anon,authenticated,service_role;
grant execute on function public.admin_mfa_verified() to authenticated;

-- Direct Data API mutations retain role checks and require the same assurance.
alter policy branches_create on public.branches with check(public.my_role(laundry_id)='owner' and (select nuvora_private.admin_mfa_verified()));
alter policy branches_edit on public.branches using(public.my_role(laundry_id)='owner' and (select nuvora_private.admin_mfa_verified()))
  with check(public.my_role(laundry_id)='owner' and (select nuvora_private.admin_mfa_verified()));
alter policy assignments_create on public.membership_branches with check(public.my_role(laundry_id)='owner' and (select nuvora_private.admin_mfa_verified()));
alter policy assignments_remove on public.membership_branches using(public.my_role(laundry_id)='owner' and (select nuvora_private.admin_mfa_verified()));
alter policy settings_create on public.store_settings with check(public.my_role(laundry_id)='owner' and (select nuvora_private.admin_mfa_verified()));
alter policy settings_update on public.store_settings using(public.my_role(laundry_id)='owner' and (select nuvora_private.admin_mfa_verified()))
  with check(public.my_role(laundry_id)='owner' and (select nuvora_private.admin_mfa_verified()));

-- Security-definer functions must check assurance explicitly because RLS is bypassed.
create or replace function nuvora_private.assign_staff(p_laundry uuid,p_user uuid,p_role public.staff_role) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform nuvora_private.require_admin_mfa();
  if public.my_role(p_laundry) is distinct from 'owner' or p_role not in ('manager','operator','courier')
  then raise exception 'Permiso denegado'; end if;
  insert into public.memberships values(p_laundry,p_user,p_role);
end $$;

create or replace function nuvora_private.assign_staff_branches(shop uuid,member uuid,seats uuid[])
returns void language plpgsql security definer set search_path='' as $$
declare target public.staff_role;
begin
  perform nuvora_private.require_admin_mfa();
  if public.my_role(shop) is distinct from 'owner' then raise exception 'Permiso denegado'; end if;
  select role into strict target from public.memberships where laundry_id=shop and user_id=member for update;
  if target='owner' or cardinality(seats) is null or cardinality(seats)=0 or exists(
    select 1 from unnest(seats) s(id) where not exists(select 1 from public.branches b where b.id=s.id and b.laundry_id=shop and b.active)
  ) then raise exception 'Selecciona sucursales activas para el empleado'; end if;
  delete from public.membership_branches where laundry_id=shop and user_id=member and not (branch_id=any(seats));
  insert into public.membership_branches(laundry_id,user_id,branch_id) select shop,member,id from unnest(seats) s(id) on conflict do nothing;
end $$;

create or replace function nuvora_private.set_staff_active(shop uuid,member uuid,enabled boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.require_admin_mfa();
  if enabled is null or not nuvora_private.account_ready((select auth.uid()))
    or not nuvora_private.staff_scope(shop,member,true) then raise exception 'Permiso denegado'; end if;
  update public.memberships set active=enabled where laundry_id=shop and user_id=member and role<>'owner' and user_id<>(select auth.uid());
  if not found then raise exception 'Cuenta protegida o no disponible'; end if;
end $$;

create or replace function nuvora_private.edit_staff_profile(p_shop uuid,p_member uuid,p_details jsonb,p_role public.staff_role,p_active boolean)
returns void language plpgsql security definer set search_path='' as $$
declare old_role public.staff_role;
begin
  perform nuvora_private.require_admin_mfa();
 perform 1 from public.memberships where laundry_id=p_shop and user_id=auth.uid() and active for share;
 if not found or not nuvora_private.staff_scope(p_shop,p_member,true) or (public.my_role(p_shop)='manager' and p_role not in ('cashier','operator','courier')) then raise exception 'Permiso denegado'; end if;
 select role into strict old_role from public.memberships where laundry_id=p_shop and user_id=p_member for update;
 if (old_role='owner' and (p_role<>'owner' or not p_active)) or (old_role<>'owner' and p_role='owner') then raise exception 'Rol protegido'; end if;
 perform nuvora_private.write_staff_identity(p_shop,p_member,p_details);
 update public.memberships set role=p_role,active=p_active,staff_name=trim(p_details->>'first')||' '||trim(p_details->>'last') where laundry_id=p_shop and user_id=p_member;
end $$;

create or replace function nuvora_private.save_staff_pay_terms(shop uuid,member uuid,p_kind text,p_value numeric)
returns void language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.require_admin_mfa();
  if public.my_role(shop) is distinct from 'owner' or not exists(
    select 1 from public.memberships where laundry_id=shop and user_id=member
  ) then raise exception 'Permiso denegado'; end if;
  if p_kind is null and p_value is null then
    delete from nuvora_private.staff_compensation where laundry_id=shop and user_id=member;
  else
    if p_kind is null or p_kind not in ('salary','commission') or p_value is null or p_value<>round(p_value,2)
      then raise exception 'Salario o comisión inválido'; end if;
    insert into nuvora_private.staff_compensation(laundry_id,user_id,kind,value) values(shop,member,p_kind,p_value)
    on conflict(laundry_id,user_id) do update set kind=excluded.kind,value=excluded.value
    where (staff_compensation.kind,staff_compensation.value) is distinct from (excluded.kind,excluded.value);
  end if;
  if found then
    -- Keep payroll events and amounts out of the branch administrator's view.
    perform nuvora_private.append_audit(shop,null,auth.uid(),'staff_edited',member);
  end if;
end $$;

create or replace function nuvora_private.open_branch(p_shop uuid,p_name text,p_address text,p_phone text,p_hours text,p_manager uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare new_branch uuid;
begin
  perform nuvora_private.require_admin_mfa();
  if public.my_role(p_shop) is distinct from 'owner' then
    raise insufficient_privilege using message='Solo el propietario puede crear una sucursal';
  end if;
  if p_manager is not null and not exists(select 1 from public.memberships
    where laundry_id=p_shop and user_id=p_manager and role='manager' and active) then
    raise exception 'Selecciona un administrador activo de la empresa';
  end if;
  insert into public.branches(laundry_id,name,address,phone,hours)
    values(p_shop,btrim(p_name),nullif(btrim(p_address),''),nullif(btrim(p_phone),''),nullif(btrim(p_hours),''))
    returning id into new_branch;
  if p_manager is not null then
    insert into public.membership_branches(laundry_id,user_id,branch_id) values(p_shop,p_manager,new_branch);
  end if;
  return new_branch;
end $$;

create or replace function nuvora_private.begin_staff_recovery(shop uuid,member uuid) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.require_admin_mfa();
  if not nuvora_private.may_recover_staff(shop,member) then return false; end if;
  insert into public.audit_log(laundry_id,branch_id,actor_id,action,entity_id)
    select shop,a.branch_id,auth.uid(),'recovery_requested',member from (values (1)) seed(id)
    left join public.membership_branches a on a.laundry_id=shop and a.user_id=member;
  return true;
end $$;

create or replace function nuvora_private.company_admin(p_shop uuid, action text, target uuid, value text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
  sender uuid:=auth.uid(); staff public.staff_role; handoff nuvora_private.company_handoffs;
  manager_id uuid; outgoing_role public.staff_role; label text;
begin
  staff:=public.my_role(p_shop);
  if staff is null or staff not in ('owner','manager') then raise insufficient_privilege; end if;
  if action='read' then
    return jsonb_build_object('candidates',case when staff='owner' then coalesce((
      select jsonb_agg(jsonb_build_object('id',m.user_id,'name',nuvora_private.cash_member_name(p_shop,m.user_id)) order by m.staff_name,m.user_id)
      from public.memberships m join auth.users u on u.id=m.user_id
      where m.laundry_id=p_shop and m.role='manager' and m.active and u.email_confirmed_at is not null
        and nuvora_private.account_ready(m.user_id) and exists(select from public.membership_branches a
          join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
          where (a.laundry_id,a.user_id)=(p_shop,m.user_id) and b.active)
    ),'[]') else '[]' end,'pending',(
      select jsonb_build_object('id',h.id,'incoming',nuvora_private.cash_member_name(p_shop,h.incoming),
        'outgoing',nuvora_private.cash_member_name(p_shop,h.outgoing),'expires_at',h.expires_at,'reason',h.reason)
      from nuvora_private.company_handoffs h where h.shop=p_shop and h.accepted_at is null and h.cancelled_at is null
        and h.expires_at>statement_timestamp() and sender in (h.incoming,h.outgoing)
    ));
  end if;

  if action is null or action not in ('rename','offer','accept','cancel') then
    raise invalid_parameter_value;
  end if;
  perform nuvora_private.require_admin_mfa();
  perform pg_advisory_xact_lock(470212,2);
  select * into handoff from nuvora_private.company_handoffs h
    where h.shop=p_shop and h.cancelled_at is null and h.accepted_at is null;
  manager_id:=case when action='offer' then target when action='accept' then sender end;
  perform 1 from auth.users u where u.id in (sender,handoff.outgoing,manager_id) order by u.id for share;
  perform 1 from public.memberships m where m.laundry_id=p_shop and m.user_id in (sender,handoff.outgoing,manager_id)
    order by m.user_id for update;
  staff:=public.my_role(p_shop);
  if staff is distinct from (case when action='accept' then 'manager' else 'owner' end)::public.staff_role then
    raise insufficient_privilege;
  end if;

  if action='rename' then
    label:=btrim(value);
    if length(coalesce(label,'')) not between 2 and 100 then raise check_violation using message='Escribe un nombre de 2 a 100 caracteres'; end if;
    update public.laundries set name=label where id=p_shop;
    return jsonb_build_object('name',label);
  end if;

  perform nuvora_private.require_fresh_company_mfa();
  if action='cancel' then
    if handoff.id is null or handoff.id is distinct from target or handoff.outgoing<>sender then
      raise insufficient_privilege;
    end if;
    update nuvora_private.company_handoffs set cancelled_at=clock_timestamp(),cancelled_by=sender where id=target;
    return '{}'::jsonb;
  end if;

  perform 1 from public.membership_branches a
    join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
    where (a.laundry_id,a.user_id)=(p_shop,manager_id) and b.active
    order by b.id for share of b,a;
  if not exists(select from public.memberships m join auth.users u on u.id=m.user_id
    where (m.laundry_id,m.user_id)=(p_shop,manager_id) and m.role='manager' and m.active and u.email_confirmed_at is not null
      and nuvora_private.account_ready(m.user_id)
      and exists(select from public.membership_branches a join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
        where (a.laundry_id,a.user_id)=(p_shop,m.user_id) and b.active)) then raise insufficient_privilege; end if;

  if action='offer' then
    if handoff.id is not null and handoff.expires_at>clock_timestamp() then
      raise unique_violation using message='Ya existe una transferencia pendiente';
    end if;
    if handoff.id is not null then
      update nuvora_private.company_handoffs set cancelled_at=clock_timestamp(),cancelled_by=sender where id=handoff.id;
    end if;
    insert into nuvora_private.company_handoffs(shop,outgoing,incoming,reason,expires_at)
    values(p_shop,sender,manager_id,btrim(value),clock_timestamp()+interval '24 hours') returning id into target;
    return jsonb_build_object('id',target);
  end if;

  if handoff.id is null or handoff.id is distinct from target or handoff.incoming<>sender or handoff.expires_at<=clock_timestamp() then
    raise insufficient_privilege;
  end if;
  select role into outgoing_role from public.memberships where laundry_id=p_shop and user_id=handoff.outgoing and active;
  if outgoing_role is distinct from 'owner' then raise insufficient_privilege; end if;
  if exists(select from public.cash_shifts s where s.laundry_id=p_shop and s.status='open'
    and s.responsible_id in (handoff.outgoing,sender)) then
    raise check_violation using message='Cierra los turnos de Caja de ambas cuentas antes de la transferencia';
  end if;

  insert into nuvora_private.company_owner_change values(pg_current_xact_id(),p_shop,handoff.outgoing,sender);
  update public.memberships set role='operator',active=false where laundry_id=p_shop and user_id=handoff.outgoing;
  update public.memberships set role='owner' where laundry_id=p_shop and user_id=sender;
  delete from nuvora_private.company_owner_change where transaction_id=pg_current_xact_id();
  update nuvora_private.company_handoffs set accepted_at=clock_timestamp() where id=target;
  return '{}'::jsonb;
end $$;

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
    perform nuvora_private.require_admin_mfa();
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

create or replace function nuvora_private.staff_photo_access(object_name text,change_photo boolean)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare parts text[]:=string_to_array(object_name,'/'); shop uuid; member uuid;
begin
  if change_photo and not nuvora_private.admin_mfa_verified() then return false; end if;
  if object_name !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.webp$'
    then return false; end if;
  shop:=parts[1]::uuid;
  member:=left(parts[2],-5)::uuid;
  return (not change_photo and member=(select auth.uid()) and public.my_role(shop) is not null)
    or nuvora_private.staff_scope(shop,member,change_photo);
end $$;
