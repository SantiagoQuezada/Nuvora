create table public.expenses (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null references public.laundries,
  category text not null check (category in ('suministros','servicios','personal','transporte','mantenimiento','otros')),
  description text not null check (char_length(btrim(description)) between 3 and 180),
  amount numeric(12,2) not null check (amount > 0 and amount <> 'NaN'::numeric),
  spent_on date not null,
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now()
);
create index expenses_laundry_date_idx on public.expenses(laundry_id,spent_on desc,id);
alter table public.expenses enable row level security;
revoke all on public.expenses from public,anon,authenticated;
grant select on public.expenses to authenticated;
grant insert(laundry_id,category,description,amount,spent_on) on public.expenses to authenticated;
create policy expenses_read on public.expenses for select to authenticated
  using (public.my_role(laundry_id) in ('owner','manager'));
create policy expenses_create on public.expenses for insert to authenticated
  with check (public.my_role(laundry_id) in ('owner','manager') and created_by=(select auth.uid()));

create table public.store_settings (
  laundry_id uuid primary key references public.laundries,
  tax_id text check (char_length(tax_id)<=30),
  phone text check (char_length(phone)<=40),
  email text check (char_length(email)<=254 and email ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'),
  address text check (char_length(address)<=300),
  hours text check (char_length(hours)<=160)
);
alter table public.store_settings enable row level security;
revoke all on public.store_settings from public,anon,authenticated;
grant select,insert,update(tax_id,phone,email,address,hours) on public.store_settings to authenticated;
create policy settings_read on public.store_settings for select to authenticated using (public.my_role(laundry_id)='owner');
create policy settings_create on public.store_settings for insert to authenticated with check (public.my_role(laundry_id)='owner');
create policy settings_update on public.store_settings for update to authenticated using (public.my_role(laundry_id)='owner');

create table nuvora_private.delivery_codes (
  delivery_id uuid primary key references public.deliveries,
  encoded bytea not null,
  salt uuid not null,
  expires_at timestamptz not null,
  attempts smallint not null default 0 check (attempts between 0 and 5),
  verified boolean not null default false
);
create table nuvora_private.delivery_audit (
  id bigint generated always as identity primary key,
  laundry_id uuid not null,
  delivery_id uuid not null,
  actor_id uuid not null,
  action text not null check (action in ('code_created','confirmation_rejected','confirmed')),
  occurred_at timestamptz not null default now()
);
revoke all on nuvora_private.delivery_codes,nuvora_private.delivery_audit from public,anon,authenticated;

create function nuvora_private.delivery_digest(p_id uuid,p_salt uuid,p_code text) returns bytea
language sql immutable set search_path='' as $$
  select sha256(convert_to(p_id::text || ':' || p_salt::text || ':' || p_code,'UTF8'))
$$;
revoke all on function nuvora_private.delivery_digest(uuid,uuid,text) from public,anon,authenticated;

create function nuvora_private.issue_delivery_code(p_laundry uuid,p_delivery uuid) returns text
language plpgsql security definer set search_path='' as $$
declare code text; salt uuid:=gen_random_uuid();
begin
  if public.my_role(p_laundry) is null or public.my_role(p_laundry) not in ('owner','manager','operator') then
    raise exception 'Operación no autorizada';
  end if;
  perform 1 from public.deliveries where id=p_delivery and laundry_id=p_laundry
    and status in ('scheduled','in_transit') and courier_id is not null for update;
  if not found then raise exception 'La entrega debe estar activa y asignada'; end if;
  if exists (select 1 from nuvora_private.delivery_codes where delivery_id=p_delivery and expires_at>now()) then
    raise exception 'Ya existe un código activo. Espera su vencimiento';
  end if;
  code := lpad((('x'||left(replace(gen_random_uuid()::text,'-',''),8))::bit(32)::bigint % 100000000)::text,8,'0');
  insert into nuvora_private.delivery_codes(delivery_id,encoded,salt,expires_at)
    values(p_delivery,nuvora_private.delivery_digest(p_delivery,salt,code),salt,now()+interval '30 minutes')
  on conflict(delivery_id) do update set encoded=excluded.encoded,salt=excluded.salt,
    expires_at=excluded.expires_at,attempts=0,verified=false;
  insert into nuvora_private.delivery_audit(laundry_id,delivery_id,actor_id,action)
    values(p_laundry,p_delivery,auth.uid(),'code_created');
  return code;
end $$;

create function nuvora_private.validate_delivery_completion() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if new.status='delivered' and old.status is distinct from new.status and not exists (
    select 1 from nuvora_private.delivery_codes where delivery_id=new.id and verified and expires_at>now()
  ) then raise exception 'Se requiere el código de entrega'; end if;
  if new.courier_id is distinct from old.courier_id and new.status<>'delivered' then
    delete from nuvora_private.delivery_codes where delivery_id=new.id;
  end if;
  return new;
end $$;
create trigger delivery_completion before update on public.deliveries
for each row execute function nuvora_private.validate_delivery_completion();
revoke all on function nuvora_private.validate_delivery_completion() from public,anon,authenticated;

create function nuvora_private.complete_delivery(p_laundry uuid,p_delivery uuid,p_code text) returns boolean
language plpgsql security definer set search_path='' as $$
declare token nuvora_private.delivery_codes%rowtype;
begin
  if p_code is null or p_code !~ '^[0-9]{8}$' or public.my_role(p_laundry) is distinct from 'courier' then return false; end if;
  perform 1 from public.deliveries where id=p_delivery and laundry_id=p_laundry and courier_id=auth.uid()
    and status='in_transit' for update;
  if not found then return false; end if;
  select * into token from nuvora_private.delivery_codes where delivery_id=p_delivery
    and expires_at>now() and attempts<5 and not verified for update;
  if not found then return false; end if;
  if token.encoded is distinct from nuvora_private.delivery_digest(p_delivery,token.salt,p_code) then
    update nuvora_private.delivery_codes set attempts=attempts+1 where delivery_id=p_delivery;
    insert into nuvora_private.delivery_audit(laundry_id,delivery_id,actor_id,action)
      values(p_laundry,p_delivery,auth.uid(),'confirmation_rejected');
    return false;
  end if;
  update nuvora_private.delivery_codes set verified=true where delivery_id=p_delivery;
  update public.deliveries set status='delivered' where id=p_delivery;
  delete from nuvora_private.delivery_codes where delivery_id=p_delivery;
  insert into nuvora_private.delivery_audit(laundry_id,delivery_id,actor_id,action)
    values(p_laundry,p_delivery,auth.uid(),'confirmed');
  return true;
end $$;

create function public.issue_delivery_code(p_laundry uuid,p_delivery uuid) returns text
language sql security invoker set search_path='' as $$ select nuvora_private.issue_delivery_code(p_laundry,p_delivery) $$;
create function public.complete_delivery(p_laundry uuid,p_delivery uuid,p_code text) returns boolean
language sql security invoker set search_path='' as $$ select nuvora_private.complete_delivery(p_laundry,p_delivery,p_code) $$;
revoke all on function nuvora_private.issue_delivery_code(uuid,uuid),public.issue_delivery_code(uuid,uuid),
  nuvora_private.complete_delivery(uuid,uuid,text),public.complete_delivery(uuid,uuid,text) from public,anon;
grant execute on function nuvora_private.issue_delivery_code(uuid,uuid),public.issue_delivery_code(uuid,uuid),
  nuvora_private.complete_delivery(uuid,uuid,text),public.complete_delivery(uuid,uuid,text) to authenticated;

