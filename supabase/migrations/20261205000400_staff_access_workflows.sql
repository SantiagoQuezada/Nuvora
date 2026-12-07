create table nuvora_private.initial_credentials (
  user_id uuid primary key references auth.users on delete cascade,
  temporary_hash text not null
);
alter table nuvora_private.initial_credentials enable row level security;
revoke all on nuvora_private.initial_credentials from public,anon,authenticated;

create function nuvora_private.capture_initial_credential() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if tg_op='INSERT' and new.raw_app_meta_data->>'nuvora_password_change'='true' then
    insert into nuvora_private.initial_credentials values(new.id,new.encrypted_password);
  elsif tg_op='UPDATE' and old.raw_app_meta_data->>'nuvora_password_change'='true'
    and new.raw_app_meta_data->>'nuvora_password_change' is distinct from 'true' then
    delete from nuvora_private.initial_credentials where user_id=new.id;
  end if;
  return new;
end $$;
create trigger nuvora_initial_credential after insert or update of raw_app_meta_data on auth.users
for each row execute function nuvora_private.capture_initial_credential();
revoke all on function nuvora_private.capture_initial_credential() from public,anon,authenticated;

create function public.check_initial_password(p_user uuid,p_password text)
returns boolean language plpgsql stable security definer set search_path='' as $$
begin
  return coalesce(octet_length(p_password) between 12 and 72 and exists(
    select 1 from nuvora_private.initial_credentials c
    where c.user_id=p_user and extensions.crypt(p_password,c.temporary_hash) is distinct from c.temporary_hash
  ),false);
end
$$;
revoke all on function public.check_initial_password(uuid,text) from public,anon,authenticated;
grant execute on function public.check_initial_password(uuid,text) to service_role;

create function nuvora_private.account_ready(person uuid) returns boolean
language sql stable security definer set search_path='' as $$
  select exists(select 1 from auth.users where id=person and raw_app_meta_data->>'nuvora_password_change' is distinct from 'true')
    and (person is distinct from (select auth.uid())
      or coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb->'app_metadata'->>'nuvora_password_change','')<>'true')
$$;
revoke all on function nuvora_private.account_ready(uuid) from public,anon,authenticated;

create function nuvora_private.may_enroll_staff(shop_id uuid,actor_id uuid,target_role public.staff_role,seats uuid[])
returns boolean language sql stable security definer set search_path='' as $$
  select nuvora_private.account_ready(actor_id) and cardinality(seats)>0 and exists (
    select 1 from public.memberships actor where actor.laundry_id=shop_id and actor.user_id=actor_id and actor.active
      and (actor.role='owner' and target_role in ('manager','cashier','operator','courier')
        or actor.role='manager' and target_role in ('cashier','operator','courier'))
      and not exists(select 1 from unnest(seats) selected(id) where not exists (
        select 1 from public.branches b where b.laundry_id=shop_id and b.id=selected.id and b.active
          and (actor.role='owner' or exists(select 1 from public.membership_branches a
            where (a.laundry_id,a.user_id,a.branch_id)=(shop_id,actor_id,b.id)))
      ))
  )
$$;
revoke all on function nuvora_private.may_enroll_staff(uuid,uuid,public.staff_role,uuid[]) from public,anon,authenticated;

create or replace function public.stage_staff(p_shop uuid,p_actor uuid,p_email text,p_details jsonb,p_role public.staff_role,p_active boolean)
returns uuid language plpgsql security definer set search_path='' as $$
declare ticket uuid; seats uuid[];
begin
  if p_details ? 'branches' then
    select array_agg(distinct value::uuid) into seats from jsonb_array_elements_text(p_details->'branches');
  else
    select array_agg(id) into seats from public.branches where laundry_id=p_shop and is_main;
  end if;
  if nuvora_private.may_enroll_staff(p_shop,p_actor,p_role,seats) is distinct from true then raise exception 'Permiso denegado'; end if;
  delete from nuvora_private.staff_intake where expires_at<=now();
  insert into nuvora_private.staff_intake(shop,actor,email,details,role,active)
    values(p_shop,p_actor,lower(trim(p_email)),p_details||jsonb_build_object('branches',seats),p_role,p_active) returning id into ticket;
  return ticket;
end $$;

create or replace function nuvora_private.attach_new_staff() returns trigger
language plpgsql security definer set search_path='' as $$
declare draft nuvora_private.staff_intake%rowtype; seats uuid[];
begin
  delete from nuvora_private.staff_intake where id=(new.raw_app_meta_data->>'nuvora_intake')::uuid and email=lower(new.email) and expires_at>now() returning * into strict draft;
  select array_agg(value::uuid) into seats from jsonb_array_elements_text(draft.details->'branches');
  perform 1 from public.memberships where laundry_id=draft.shop and user_id=draft.actor for share;
  perform 1 from public.branches where laundry_id=draft.shop and id=any(seats) order by id for share;
  if nuvora_private.may_enroll_staff(draft.shop,draft.actor,draft.role,seats) is distinct from true then raise exception 'Permiso denegado'; end if;
  insert into public.memberships(laundry_id,user_id,staff_name,role,active)
    values(draft.shop,new.id,trim(draft.details->>'first')||' '||trim(draft.details->>'last'),draft.role,draft.active);
  delete from public.membership_branches where laundry_id=draft.shop and user_id=new.id and not (branch_id=any(seats));
  insert into public.membership_branches(laundry_id,user_id,branch_id)
    select draft.shop,new.id,seat from unnest(seats) as x(seat) on conflict do nothing;
  perform nuvora_private.write_staff_identity(draft.shop,new.id,draft.details);
  return new;
end $$;

create function nuvora_private.assign_staff_branches(shop uuid,member uuid,seats uuid[])
returns void language plpgsql security definer set search_path='' as $$
declare target public.staff_role;
begin
  if public.my_role(shop) is distinct from 'owner' then raise exception 'Permiso denegado'; end if;
  select role into strict target from public.memberships where laundry_id=shop and user_id=member for update;
  if target='owner' or cardinality(seats) is null or cardinality(seats)=0 or exists(
    select 1 from unnest(seats) s(id) where not exists(select 1 from public.branches b where b.id=s.id and b.laundry_id=shop and b.active)
  ) then raise exception 'Selecciona sucursales activas para el empleado'; end if;
  delete from public.membership_branches where laundry_id=shop and user_id=member and not (branch_id=any(seats));
  insert into public.membership_branches(laundry_id,user_id,branch_id) select shop,member,id from unnest(seats) s(id) on conflict do nothing;
end $$;
create function public.assign_staff_branches(shop uuid,member uuid,seats uuid[]) returns void
language sql security invoker set search_path='' as $$ select nuvora_private.assign_staff_branches(shop,member,seats) $$;
revoke all on function public.assign_staff_branches(uuid,uuid,uuid[]),nuvora_private.assign_staff_branches(uuid,uuid,uuid[]) from public,anon,authenticated;
grant execute on function public.assign_staff_branches(uuid,uuid,uuid[]),nuvora_private.assign_staff_branches(uuid,uuid,uuid[]) to authenticated;

create function nuvora_private.set_staff_active(shop uuid,member uuid,enabled boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
  if enabled is null or not nuvora_private.account_ready((select auth.uid()))
    or not nuvora_private.staff_scope(shop,member,true) then raise exception 'Permiso denegado'; end if;
  update public.memberships set active=enabled where laundry_id=shop and user_id=member and role<>'owner' and user_id<>(select auth.uid());
  if not found then raise exception 'Cuenta protegida o no disponible'; end if;
end $$;
create function public.set_staff_active(shop uuid,member uuid,enabled boolean) returns void
language sql security invoker set search_path='' as $$ select nuvora_private.set_staff_active(shop,member,enabled) $$;
revoke all on function public.set_staff_active(uuid,uuid,boolean),nuvora_private.set_staff_active(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function public.set_staff_active(uuid,uuid,boolean),nuvora_private.set_staff_active(uuid,uuid,boolean) to authenticated;

create or replace function nuvora_private.branch_access(shop uuid,branch uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists (
    select 1 from public.branches b
    join public.memberships m on m.laundry_id=b.laundry_id
    where b.laundry_id=shop and nuvora_private.account_ready((select auth.uid())) and b.id=branch and m.user_id=(select auth.uid()) and m.active
      and (m.role='owner' or (b.active and exists (
        select 1 from public.membership_branches a
        where (a.laundry_id,a.user_id,a.branch_id)=(m.laundry_id,m.user_id,b.id)
      )))
  )
$$;

create or replace function nuvora_private.staff_scope(shop uuid,member uuid,manage boolean)
returns boolean language sql stable security definer set search_path='' as $$
  select exists (
    select 1 from public.memberships actor
    join public.memberships target on target.laundry_id=actor.laundry_id
    where actor.laundry_id=shop and nuvora_private.account_ready((select auth.uid())) and actor.user_id=(select auth.uid()) and actor.active and target.user_id=member
      and (actor.role='owner' or (actor.role='manager' and target.role in ('cashier','operator','courier')
        and exists (select 1 from public.membership_branches a
          where a.laundry_id=shop and a.user_id=member and nuvora_private.branch_access(shop,a.branch_id))
        and (not manage or not exists (select 1 from public.membership_branches a
          where a.laundry_id=shop and a.user_id=member and not nuvora_private.branch_access(shop,a.branch_id)))))
  )
$$;

create or replace function nuvora_private.active_role(p_laundry uuid) returns public.staff_role
language sql stable security definer set search_path='' as $$
  select m.role from public.memberships m
  where m.laundry_id=p_laundry and nuvora_private.account_ready((select auth.uid())) and m.user_id=(select auth.uid()) and m.active
    and (m.role='owner' or exists(select 1 from public.membership_branches a
      join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
      where (a.laundry_id,a.user_id)=(m.laundry_id,m.user_id) and b.active))
$$;

create or replace function nuvora_private.create_laundry(p_name text,p_currency text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare new_id uuid;
begin
  if not nuvora_private.account_ready((select auth.uid())) then raise exception 'Sesión requerida'; end if;
  insert into public.laundries(name,currency) values (btrim(p_name),upper(p_currency)) returning id into new_id;
  insert into public.memberships values (new_id,(select auth.uid()),'owner');
  return new_id;
end $$;
