create table nuvora_private.staff_identity(
 laundry_id uuid not null,user_id uuid not null,first_name text not null,last_name text not null,
 document_type text not null check(document_type in ('cedula','passport')),
 document_no text not null check(document_no ~ '^[A-Z0-9]{5,24}$'),
 birth_date date not null check(birth_date between date '1900-01-01' and current_date),
 primary key(laundry_id,user_id),unique(laundry_id,document_type,document_no),
 foreign key(laundry_id,user_id) references public.memberships on delete cascade,
 check(length(trim(first_name))>0 and length(trim(last_name))>0 and length(first_name||' '||last_name)<=80)
);
create table nuvora_private.staff_intake(
 id uuid primary key default gen_random_uuid(), shop uuid not null references public.laundries on delete cascade,
 actor uuid not null, email text not null, details jsonb not null,role public.staff_role not null check(role<>'owner'),
 active boolean not null, expires_at timestamptz not null default now()+interval '5 minutes'
);
alter table nuvora_private.staff_identity enable row level security;
alter table nuvora_private.staff_intake enable row level security;
revoke all on nuvora_private.staff_identity,nuvora_private.staff_intake from public,anon,authenticated;

create function public.stage_staff(p_shop uuid,p_actor uuid,p_email text,p_details jsonb,p_role public.staff_role,p_active boolean)
returns uuid language plpgsql security definer set search_path='' as $$
declare ticket uuid;
begin
 if not exists(select 1 from public.memberships where laundry_id=p_shop and user_id=p_actor and active and role='owner') then raise exception 'Permiso denegado'; end if;
 delete from nuvora_private.staff_intake where expires_at<=now();
 insert into nuvora_private.staff_intake(shop,actor,email,details,role,active) values(p_shop,p_actor,lower(trim(p_email)),p_details,p_role,p_active) returning id into ticket;
 return ticket;
end $$;
create function public.discard_staff_intake(p_id uuid) returns void language sql security definer set search_path='' as $$
 delete from nuvora_private.staff_intake where id=p_id
$$;
revoke all on function public.stage_staff(uuid,uuid,text,jsonb,public.staff_role,boolean),public.discard_staff_intake(uuid) from public,anon,authenticated;
grant execute on function public.stage_staff(uuid,uuid,text,jsonb,public.staff_role,boolean),public.discard_staff_intake(uuid) to service_role;

create function nuvora_private.write_staff_identity(shop uuid,member uuid,d jsonb) returns void language plpgsql set search_path='' as $$
begin
 insert into nuvora_private.staff_identity(laundry_id,user_id,first_name,last_name,document_type,document_no,birth_date)
 values(shop,member,trim(d->>'first'),trim(d->>'last'),d->>'kind',upper(trim(d->>'document')),(d->>'birth')::date)
 on conflict(laundry_id,user_id) do update set first_name=excluded.first_name,last_name=excluded.last_name,document_type=excluded.document_type,document_no=excluded.document_no,birth_date=excluded.birth_date;
end $$;
revoke all on function nuvora_private.write_staff_identity(uuid,uuid,jsonb) from public,anon,authenticated;

create function nuvora_private.attach_new_staff() returns trigger language plpgsql security definer set search_path='' as $$
declare draft nuvora_private.staff_intake%rowtype;
begin
 delete from nuvora_private.staff_intake where id=(new.raw_app_meta_data->>'nuvora_intake')::uuid and email=lower(new.email) and expires_at>now() returning * into strict draft;
 perform 1 from public.memberships where laundry_id=draft.shop and user_id=draft.actor and role='owner' and active for share;
 if not found then raise exception 'Permiso denegado'; end if;
 insert into public.memberships(laundry_id,user_id,staff_name,role,active) values(draft.shop,new.id,trim(draft.details->>'first')||' '||trim(draft.details->>'last'),draft.role,draft.active);
 perform nuvora_private.write_staff_identity(draft.shop,new.id,draft.details);
 return new;
end $$;
revoke all on function nuvora_private.attach_new_staff() from public,anon,authenticated;
create trigger nuvora_staff_enrollment after insert on auth.users for each row when (new.raw_app_meta_data ? 'nuvora_intake') execute function nuvora_private.attach_new_staff();

create function public.staff_profiles(p_shop uuid) returns table(id uuid,first_name text,last_name text,document_type text,document_no text,birth_date date)
language sql stable security definer set search_path='' as $$
 select s.user_id,s.first_name,s.last_name,s.document_type,s.document_no,s.birth_date from nuvora_private.staff_identity s
 where s.laundry_id=p_shop and exists(select 1 from public.memberships m where m.laundry_id=p_shop and m.user_id=auth.uid() and m.role='owner' and m.active)
$$;
create function public.edit_staff_profile(p_shop uuid,p_member uuid,p_details jsonb,p_role public.staff_role,p_active boolean)
returns void language plpgsql security definer set search_path='' as $$
declare old_role public.staff_role;
begin
 perform 1 from public.memberships where laundry_id=p_shop and user_id=auth.uid() and role='owner' and active for share;
 if not found then raise exception 'Permiso denegado'; end if;
 select role into strict old_role from public.memberships where laundry_id=p_shop and user_id=p_member for update;
 if (old_role='owner' and (p_role<>'owner' or not p_active)) or (old_role<>'owner' and p_role='owner') then raise exception 'Rol protegido'; end if;
 perform nuvora_private.write_staff_identity(p_shop,p_member,p_details);
 update public.memberships set role=p_role,active=p_active,staff_name=trim(p_details->>'first')||' '||trim(p_details->>'last') where laundry_id=p_shop and user_id=p_member;
end $$;
revoke all on function public.staff_profiles(uuid),public.edit_staff_profile(uuid,uuid,jsonb,public.staff_role,boolean) from public,anon;
grant execute on function public.staff_profiles(uuid),public.edit_staff_profile(uuid,uuid,jsonb,public.staff_role,boolean) to authenticated;

