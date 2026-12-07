create table nuvora_private.staff_work_profiles (
  laundry_id uuid not null,
  user_id uuid not null,
  nationality text check(char_length(nationality) between 2 and 60),
  phone text check(phone ~ '^(809|829|849)[0-9]{7}$'),
  started_on date check(started_on >= date '1900-01-01'),
  address text check(char_length(address)<=300),
  emergency_name text check(char_length(emergency_name)<=120),
  emergency_phone text check(emergency_phone ~ '^(809|829|849)[0-9]{7}$'),
  shift text check(shift in ('morning','afternoon','night')),
  notes text check(char_length(notes)<=600),
  foreign key(laundry_id,user_id) references public.memberships on delete cascade,
  primary key(laundry_id,user_id)
);
alter table nuvora_private.staff_work_profiles enable row level security;
revoke all on nuvora_private.staff_work_profiles from public,anon,authenticated;

create or replace function nuvora_private.write_staff_identity(shop uuid,member uuid,d jsonb)
returns void language plpgsql set search_path='' as $$
declare work jsonb:=d->'work'; identity_number text:=upper(trim(d->>'document'));
begin
  if work is not null then
    if jsonb_typeof(work)<>'object' then raise exception 'Expediente inválido'; end if;
    if d->>'kind'='cedula' and identity_number !~ '^[0-9]{11}$' then raise exception 'La cédula dominicana debe tener 11 dígitos'; end if;
    if d->>'kind'='passport' and coalesce(char_length(btrim(work->>'nationality')),0)<2 then raise exception 'Indica la nacionalidad'; end if;
  end if;
  insert into nuvora_private.staff_identity(laundry_id,user_id,first_name,last_name,document_type,document_no,birth_date)
  values(shop,member,trim(d->>'first'),trim(d->>'last'),d->>'kind',identity_number,(d->>'birth')::date)
  on conflict(laundry_id,user_id) do update set first_name=excluded.first_name,last_name=excluded.last_name,
    document_type=excluded.document_type,document_no=excluded.document_no,birth_date=excluded.birth_date;
  if work is null then return; end if;
  insert into nuvora_private.staff_work_profiles(laundry_id,user_id,nationality,phone,started_on,address,emergency_name,emergency_phone,shift,notes)
  values(shop,member,case when d->>'kind'='passport' then nullif(btrim(work->>'nationality'),'') end,
    nullif(work->>'phone',''),nullif(work->>'started_on','')::date,nullif(btrim(work->>'address'),''),
    nullif(btrim(work->>'emergency_name'),''),nullif(work->>'emergency_phone',''),nullif(work->>'shift',''),nullif(btrim(work->>'notes'),''))
  on conflict(laundry_id,user_id) do update set nationality=excluded.nationality,phone=excluded.phone,
    started_on=excluded.started_on,address=excluded.address,emergency_name=excluded.emergency_name,
    emergency_phone=excluded.emergency_phone,shift=excluded.shift,notes=excluded.notes
  where (staff_work_profiles.nationality,staff_work_profiles.phone,staff_work_profiles.started_on,staff_work_profiles.address,
    staff_work_profiles.emergency_name,staff_work_profiles.emergency_phone,staff_work_profiles.shift,staff_work_profiles.notes)
  is distinct from (excluded.nationality,excluded.phone,excluded.started_on,excluded.address,excluded.emergency_name,
    excluded.emergency_phone,excluded.shift,excluded.notes);
end $$;

create function nuvora_private.staff_work_directory(shop uuid)
returns table(id uuid,work jsonb) language sql stable security definer set search_path='' as $$
  select p.user_id,to_jsonb(p)-'laundry_id'-'user_id'
  from nuvora_private.staff_work_profiles p where p.laundry_id=shop and nuvora_private.staff_scope(shop,p.user_id,true)
$$;
create function public.staff_work_directory(shop uuid) returns table(id uuid,work jsonb)
language sql stable security invoker set search_path='' as $$ select * from nuvora_private.staff_work_directory(shop) $$;
revoke all on function public.staff_work_directory(uuid),nuvora_private.staff_work_directory(uuid) from public,anon,authenticated;
grant execute on function public.staff_work_directory(uuid),nuvora_private.staff_work_directory(uuid) to authenticated;

create function nuvora_private.audit_work_profile() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  insert into public.audit_log(laundry_id,branch_id,actor_id,action,entity_id)
    select new.laundry_id,a.branch_id,auth.uid(),'staff_edited',new.user_id from (values (1)) seed(id)
    left join public.membership_branches a on (a.laundry_id,a.user_id)=(new.laundry_id,new.user_id);
  return null;
end $$;
revoke all on function nuvora_private.audit_work_profile() from public,anon,authenticated;
create trigger audit_work_profile after update on nuvora_private.staff_work_profiles for each row execute function nuvora_private.audit_work_profile();
