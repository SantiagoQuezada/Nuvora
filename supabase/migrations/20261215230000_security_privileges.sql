-- Scope default privileges to the role that owns and deploys Nuvora migrations.
alter default privileges for role postgres revoke execute on functions from public, anon, authenticated, service_role;
alter default privileges for role postgres in schema public, nuvora_private
  revoke execute on functions from public, anon, authenticated, service_role;
alter default privileges for role postgres in schema public, nuvora_private
  revoke all on tables from public, anon, authenticated, service_role;
alter default privileges for role postgres in schema public, nuvora_private
  revoke all on sequences from public, anon, authenticated, service_role;

-- Exclude extension-owned objects. End-user grants remain at their existing level.
do $$
declare object record;
begin
  for object in
    select n.nspname, c.relname, c.relkind
      from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid=c.relnamespace
      where n.nspname in ('public','nuvora_private') and c.relkind in ('r','p','v','m','S')
        and not exists(select from pg_catalog.pg_depend d
          where d.classid='pg_class'::regclass and d.objid=c.oid and d.deptype='e')
  loop
    execute format('revoke all on %s %I.%I from public, anon, service_role',
      case when object.relkind='S' then 'sequence' else 'table' end, object.nspname, object.relname);
  end loop;
  for object in
    select n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) as args
      from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid=p.pronamespace
      where n.nspname in ('public','nuvora_private') and p.prokind in ('f','p')
        and not exists(select from pg_catalog.pg_depend d
          where d.classid='pg_proc'::regclass and d.objid=p.oid and d.deptype='e')
  loop
    execute format('revoke execute on routine %I.%I(%s) from public, anon, service_role',
      object.nspname, object.proname, object.args);
  end loop;
end $$;

grant execute on function public.initialize_company(text,uuid),
  public.check_initial_password(uuid,text), public.stage_staff(uuid,uuid,text,jsonb,public.staff_role,boolean),
  public.discard_staff_intake(uuid) to service_role;

revoke execute on function nuvora_private.check_delivery(), nuvora_private.check_customer_contact(),
  nuvora_private.check_order_status(), nuvora_private.price_order() from authenticated;

alter table nuvora_private.cash_ledger_enabled enable row level security;
alter table nuvora_private.billing_enabled enable row level security;
alter table nuvora_private.order_sequences enable row level security;

-- Keep these RPC signatures stable while the privileged bodies run privately.
alter function public.staff_profiles(uuid) set schema nuvora_private;
alter function public.edit_staff_profile(uuid,uuid,jsonb,public.staff_role,boolean) set schema nuvora_private;

create or replace function nuvora_private.staff_profiles(p_shop uuid)
returns table(id uuid,first_name text,last_name text,document_type text,document_no text,birth_date date)
language sql stable security definer set search_path='' as $$
  select s.user_id,s.first_name,s.last_name,s.document_type,s.document_no,s.birth_date
  from nuvora_private.staff_identity s
  where s.laundry_id=p_shop and nuvora_private.staff_scope(p_shop,s.user_id,true)
$$;

create function public.staff_profiles(p_shop uuid)
returns table(id uuid,first_name text,last_name text,document_type text,document_no text,birth_date date)
language sql stable security invoker set search_path='' as $$
  select * from nuvora_private.staff_profiles(p_shop)
$$;

create function public.edit_staff_profile(p_shop uuid,p_member uuid,p_details jsonb,p_role public.staff_role,p_active boolean)
returns void language sql security invoker set search_path='' as $$
  select nuvora_private.edit_staff_profile(p_shop,p_member,p_details,p_role,p_active)
$$;

grant execute on function public.staff_profiles(uuid),
  public.edit_staff_profile(uuid,uuid,jsonb,public.staff_role,boolean) to authenticated;

create or replace function nuvora_private.account_ready(person uuid) returns boolean
language sql stable security definer set search_path='' as $$
  select exists(
    select from auth.users u where u.id=person and u.deleted_at is null
      and (u.banned_until is null or u.banned_until<=statement_timestamp())
      and u.raw_app_meta_data->>'nuvora_password_change' is distinct from 'true'
  ) and (
    person is distinct from (select auth.uid())
    or coalesce(auth.jwt()->'app_metadata'->>'nuvora_password_change','')<>'true'
  )
$$;

create or replace function nuvora_private.check_delivery() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if (select auth.uid()) is null then raise exception 'Sesión requerida'; end if;
  if new.courier_id is not null and (tg_op='INSERT' or new.courier_id is distinct from old.courier_id) then
    perform 1 from auth.users where id=new.courier_id for share;
    perform 1 from public.memberships
      where (laundry_id,user_id)=(new.laundry_id,new.courier_id) and active and role='courier' for share;
    if not found or not nuvora_private.account_ready(new.courier_id) then
      raise insufficient_privilege using message='Repartidor inválido';
    end if;
    perform 1 from public.branches
      where (laundry_id,id)=(new.laundry_id,new.branch_id) and active for share;
    if not found then raise insufficient_privilege using message='Sucursal no autorizada'; end if;
    perform 1 from public.membership_branches
      where (laundry_id,branch_id,user_id)=(new.laundry_id,new.branch_id,new.courier_id) for share;
    if not found then raise insufficient_privilege using message='Repartidor sin acceso a esta sucursal'; end if;
  end if;
  if tg_op='UPDATE' then
    if public.my_role(new.laundry_id)='courier' and
      (new.scheduled_at is distinct from old.scheduled_at or new.courier_id is distinct from old.courier_id)
    then raise exception 'Solo el personal de operaciones puede reprogramar'; end if;
    if new.status <> old.status and not (
      (old.status='scheduled' and new.status='in_transit') or
      (old.status='in_transit' and new.status in ('delivered','failed')) or
      (old.status='failed' and new.status='scheduled' and public.my_role(new.laundry_id)<>'courier')
    ) then raise exception 'Cambio de estado inválido'; end if;
  end if;
  return new;
end $$;
-- PostgreSQL runs same-event triggers alphabetically. Resolve the order's
-- branch before validating a courier on inserts that omit branch_id.
alter trigger delivery_change on public.deliveries rename to delivery_validate_assignment;

-- This invoker gateway checks a reservation under the authenticated caller.
-- Only the Edge Function commits the bytes after checking the file content.
create function public.may_upload_expense_evidence(object_path text, mime text, bytes integer)
returns boolean language sql security invoker set search_path='' as $$
  select nuvora_private.expense_attachment_access(
    object_path,true,jsonb_build_object('mimetype',mime,'size',bytes)
  )
$$;
grant execute on function public.may_upload_expense_evidence(text,text,integer) to authenticated;
drop policy expense_evidence_upload on storage.objects;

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
create table nuvora_private.edge_rate_limits (
  actor uuid not null references auth.users(id) on delete cascade,
  action text not null,
  started_at timestamptz not null,
  hits integer not null check(hits>0),
  primary key(actor,action)
);
alter table nuvora_private.edge_rate_limits enable row level security;

create function nuvora_private.consume_edge_limit(p_action text) returns boolean
language plpgsql security definer set search_path='' as $$
declare
  actor_id uuid:=auth.uid();
  instant timestamptz:=clock_timestamp();
  allowance integer:=case p_action when 'staff-account' then 12 when 'staff-photo' then 20 when 'expense-evidence' then 20 end;
  accepted boolean;
begin
  if allowance is null or actor_id is null or not exists(
    select from auth.users u where u.id=actor_id and u.deleted_at is null
      and (u.banned_until is null or u.banned_until<=instant)
  ) then return false; end if;
  insert into nuvora_private.edge_rate_limits as counters(actor,action,started_at,hits)
  values(actor_id,p_action,instant,1)
  on conflict(actor,action) do update set
    started_at=case when counters.started_at<=instant-interval '5 minutes' then instant else counters.started_at end,
    hits=case when counters.started_at<=instant-interval '5 minutes' then 1 else counters.hits+1 end
  where counters.started_at<=instant-interval '5 minutes' or counters.hits<allowance
  returning true into accepted;
  return coalesce(accepted,false);
end $$;

create function public.consume_edge_limit(p_action text) returns boolean
language sql security invoker set search_path='' as $$
  select nuvora_private.consume_edge_limit(p_action)
$$;
grant execute on function public.consume_edge_limit(text), nuvora_private.consume_edge_limit(text) to authenticated;
