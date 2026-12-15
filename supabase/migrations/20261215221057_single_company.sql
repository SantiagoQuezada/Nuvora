-- Run the preflight under write locks. Conflicting installations require an explicit data decision.
lock table public.laundries,public.memberships in share row exclusive mode;
do $$
begin
  if (select count(*) from public.laundries)>1 or exists(
    select from public.laundries l where
      (select count(*) from public.memberships m where m.laundry_id=l.id and m.role='owner')<>1
      or not exists(select from public.memberships m where m.laundry_id=l.id and m.role='owner' and m.active)
  ) then raise exception 'La instalación tiene empresas o administradores incompatibles'; end if;
end $$;

create unique index laundry_one_installation on public.laundries ((true));
create unique index membership_one_general_admin on public.memberships(laundry_id) where role='owner';
alter table public.memberships add constraint owner_must_be_active check(role<>'owner' or active);

revoke execute on function public.create_laundry(text,text),nuvora_private.create_laundry(text,text)
from public,anon,authenticated,service_role;
create or replace function nuvora_private.create_laundry(p_name text,p_currency text) returns uuid
language plpgsql security definer set search_path='' as $$
begin
  raise insufficient_privilege using message='La inicialización requiere autorización de infraestructura';
end $$;

create function nuvora_private.keep_company() returns trigger
language plpgsql set search_path='' as $$
begin
  raise insufficient_privilege using message='La empresa de la instalación no se puede eliminar';
end $$;
revoke all on function nuvora_private.keep_company() from public,anon,authenticated,service_role;
create trigger keep_company before delete on public.laundries for each row execute function nuvora_private.keep_company();
create trigger keep_company_on_truncate before truncate on public.laundries for each statement execute function nuvora_private.keep_company();

create function nuvora_private.check_general_admin() returns trigger
language plpgsql security definer set search_path='' as $$
declare shop uuid;
begin
  if tg_table_name='laundries' then shop:=new.id;
  elsif tg_op='DELETE' then shop:=old.laundry_id;
  else shop:=new.laundry_id; end if;
  if not exists(select from public.memberships where laundry_id=shop and role='owner' and active) then
    raise check_violation using message='La empresa debe conservar un administrador general activo';
  end if;
  return null;
end $$;
revoke all on function nuvora_private.check_general_admin() from public,anon,authenticated,service_role;
create constraint trigger company_requires_general_admin after insert on public.laundries
deferrable initially deferred for each row execute function nuvora_private.check_general_admin();
create constraint trigger membership_requires_general_admin after update or delete on public.memberships
deferrable initially deferred for each row when (old.role='owner') execute function nuvora_private.check_general_admin();

create table nuvora_private.company_handoffs (
  id uuid primary key default gen_random_uuid(),
  shop uuid not null,
  outgoing uuid not null,
  incoming uuid not null,
  reason text not null check(length(reason) between 5 and 300),
  offered_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null,
  accepted_at timestamptz,
  cancelled_at timestamptz,
  cancelled_by uuid,
  foreign key(shop,outgoing) references public.memberships(laundry_id,user_id),
  foreign key(shop,incoming) references public.memberships(laundry_id,user_id),
  foreign key(shop,cancelled_by) references public.memberships(laundry_id,user_id),
  check(outgoing<>incoming and expires_at>offered_at and (accepted_at is null or cancelled_at is null)
    and (cancelled_at is null)=(cancelled_by is null))
);
create unique index company_one_pending_handoff on nuvora_private.company_handoffs(shop)
where accepted_at is null and cancelled_at is null;
alter table nuvora_private.company_handoffs enable row level security;
revoke all on nuvora_private.company_handoffs from public,anon,authenticated,service_role;

-- Created and consumed inside one authorized transaction and invisible to API roles.
create table nuvora_private.company_owner_change (
  transaction_id xid8 primary key, shop uuid not null, outgoing uuid not null, incoming uuid not null
);
alter table nuvora_private.company_owner_change enable row level security;
revoke all on nuvora_private.company_owner_change from public,anon,authenticated,service_role;

create or replace function nuvora_private.protect_membership() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if tg_op='DELETE' then raise exception 'Desactiva la cuenta en lugar de eliminarla'; end if;
  if (new.laundry_id,new.user_id) is distinct from (old.laundry_id,old.user_id) then
    raise insufficient_privilege using message='La identidad de una membresía es inmutable';
  end if;
  if (new.role,new.active) is distinct from (old.role,old.active)
    and (old.role='owner' or new.role='owner' or old.user_id=(select auth.uid())) then
    if not exists(select from nuvora_private.company_owner_change h
      where h.transaction_id=pg_current_xact_id() and h.shop=old.laundry_id and h.incoming=auth.uid()
        and ((h.outgoing=old.user_id and old.role='owner' and new.role='operator' and not new.active)
          or (h.incoming=old.user_id and old.role='manager' and old.active and new.role='owner' and new.active))) then
      raise exception 'Rol o estado protegido';
    end if;
  end if;
  return new;
end $$;

create function public.initialize_company(company_name text, administrator uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare shop uuid;
begin
  perform pg_advisory_xact_lock(470212,1);
  if exists(select from public.laundries) then raise unique_violation using message='La empresa ya está inicializada'; end if;
  perform 1 from auth.users u where u.id=administrator and u.email_confirmed_at is not null for share;
  if not found or not nuvora_private.account_ready(administrator) then
    raise check_violation using message='Se requiere una cuenta habilitada con correo confirmado';
  end if;
  insert into public.laundries(name,currency) values(btrim(company_name),'DOP') returning id into shop;
  insert into public.memberships(laundry_id,user_id,role) values(shop,administrator,'owner');
  return shop;
end $$;
revoke all on function public.initialize_company(text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.initialize_company(text,uuid) to service_role;

create function nuvora_private.require_fresh_company_mfa() returns void
language plpgsql stable set search_path='' as $$
declare claims jsonb:=auth.jwt(); epoch numeric:=extract(epoch from statement_timestamp());
begin
  if auth.uid() is null or (claims->>'aal') is distinct from 'aal2' or not exists(
    select from jsonb_array_elements(case when jsonb_typeof(claims->'amr')='array' then claims->'amr' else '[]'::jsonb end) m
    where m->>'method'='totp' and case when m->>'timestamp' ~ '^[0-9]{1,12}$'
      then (m->>'timestamp')::numeric between epoch-300 and epoch+5 else false end
  ) then raise insufficient_privilege using message='Confirma tu identidad con un código de autenticación reciente'; end if;
end $$;
revoke all on function nuvora_private.require_fresh_company_mfa() from public,anon,authenticated,service_role;

create function nuvora_private.company_admin(p_shop uuid, action text, target uuid, value text) returns jsonb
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

  if not exists(select from public.memberships m join auth.users u on u.id=m.user_id
    where (m.laundry_id,m.user_id)=(p_shop,manager_id) and m.role='manager' and m.active and u.email_confirmed_at is not null
      and nuvora_private.account_ready(m.user_id)
      and exists(select from public.membership_branches a join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
        where (a.laundry_id,a.user_id)=(p_shop,m.user_id) and b.active)) then raise insufficient_privilege; end if;

  if action='offer' then
    if handoff.id is not null and handoff.expires_at>statement_timestamp() then
      raise unique_violation using message='Ya existe una transferencia pendiente';
    end if;
    if handoff.id is not null then
      update nuvora_private.company_handoffs set cancelled_at=clock_timestamp(),cancelled_by=sender where id=handoff.id;
    end if;
    insert into nuvora_private.company_handoffs(shop,outgoing,incoming,reason,expires_at)
    values(p_shop,sender,manager_id,btrim(value),clock_timestamp()+interval '24 hours') returning id into target;
    return jsonb_build_object('id',target);
  end if;

  if handoff.id is null or handoff.id is distinct from target or handoff.incoming<>sender or handoff.expires_at<=statement_timestamp() then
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
create function public.company_admin(shop uuid, action text, target uuid default null, value text default null) returns jsonb
language sql security invoker set search_path='' as $$
  select nuvora_private.company_admin(shop,action,target,value)
$$;
revoke all on function public.company_admin(uuid,text,uuid,text),nuvora_private.company_admin(uuid,text,uuid,text)
from public,anon,authenticated,service_role;
grant execute on function public.company_admin(uuid,text,uuid,text),nuvora_private.company_admin(uuid,text,uuid,text) to authenticated;