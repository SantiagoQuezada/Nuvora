create type public.staff_role as enum ('owner','manager','operator','courier');
create type public.order_status as enum ('received','washing','ready','completed','cancelled');
create type public.delivery_status as enum ('scheduled','in_transit','delivered','failed');

create table public.laundries (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(btrim(name)) between 2 and 100),
  currency text not null check (currency ~ '^[A-Z]{3}$')
);
create table public.memberships (
  laundry_id uuid references public.laundries on delete cascade,
  user_id uuid references auth.users on delete cascade,
  role public.staff_role not null,
  primary key (laundry_id,user_id)
);
create index memberships_user_idx on public.memberships(user_id,laundry_id);

create table public.customers (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null references public.laundries,
  name text not null check (char_length(btrim(name)) between 2 and 120),
  phone text check (char_length(phone) <= 40),
  unique(laundry_id,id)
);
create table public.services (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null references public.laundries,
  name text not null check (char_length(btrim(name)) between 2 and 100),
  unit text not null check (unit in ('pieza','kg','carga')),
  price numeric(12,2) not null check (price >= 0),
  active boolean not null default true,
  unique(laundry_id,id)
);
create table public.orders (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null references public.laundries,
  customer_id uuid not null,
  service_id uuid not null,
  quantity numeric(8,2) not null check (quantity > 0),
  unit_price numeric(12,2) not null check (unit_price >= 0),
  total numeric(16,2) generated always as (round(quantity * unit_price,2)) stored,
  status public.order_status not null default 'received',
  created_at timestamptz not null default now(),
  due_at timestamptz,
  paid_at timestamptz,
  payment_method text check (payment_method in ('cash','card','transfer')),
  check ((paid_at is null) = (payment_method is null)),
  check (status <> 'cancelled' or paid_at is null),
  unique(laundry_id,id),
  foreign key(laundry_id,customer_id) references public.customers(laundry_id,id),
  foreign key(laundry_id,service_id) references public.services(laundry_id,id)
);
create index orders_recent_idx on public.orders(laundry_id,created_at desc);
create index orders_paid_idx on public.orders(laundry_id,paid_at) where paid_at is not null;
create table public.deliveries (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null references public.laundries,
  order_id uuid not null,
  courier_id uuid,
  direction text not null check (direction in ('pickup','dropoff')),
  contact_name text not null check (char_length(btrim(contact_name)) between 2 and 120),
  phone text check (char_length(phone) <= 40),
  address text not null check (char_length(btrim(address)) between 5 and 300),
  scheduled_at timestamptz not null,
  status public.delivery_status not null default 'scheduled',
  foreign key(laundry_id,order_id) references public.orders(laundry_id,id),
  foreign key(laundry_id,courier_id) references public.memberships(laundry_id,user_id),
  unique (laundry_id,order_id,direction)
);
create index deliveries_courier_idx on public.deliveries(courier_id,scheduled_at);
create index deliveries_schedule_idx on public.deliveries(laundry_id,scheduled_at);

alter table public.laundries enable row level security;
alter table public.memberships enable row level security;
alter table public.customers enable row level security;
alter table public.services enable row level security;
alter table public.orders enable row level security;
alter table public.deliveries enable row level security;

revoke all on public.laundries,public.memberships,public.customers,public.services,public.orders,public.deliveries from public, anon, authenticated;
grant select on public.laundries,public.memberships,public.customers,public.services,public.orders,public.deliveries to authenticated;
grant insert (laundry_id,name,phone) on public.customers to authenticated;
grant insert (laundry_id,name,unit,price) on public.services to authenticated;
grant update (active) on public.services to authenticated;
grant insert (laundry_id,customer_id,service_id,quantity,due_at) on public.orders to authenticated;
grant update(status) on public.orders to authenticated;
grant insert (laundry_id,order_id,courier_id,direction,contact_name,phone,address,scheduled_at) on public.deliveries to authenticated;
grant update(status,courier_id,scheduled_at) on public.deliveries to authenticated;

create policy membership_read on public.memberships for select to authenticated
  using (user_id = (select auth.uid()));
create function public.my_role(p_laundry uuid) returns public.staff_role
language sql stable security invoker set search_path = ''
as $$ select role from public.memberships where laundry_id=p_laundry and user_id=(select auth.uid()) $$;
revoke all on function public.my_role(uuid) from public, anon;
grant execute on function public.my_role(uuid) to authenticated;
create policy laundry_read on public.laundries for select to authenticated using (public.my_role(id) is not null);
create policy customers_read on public.customers for select to authenticated using (public.my_role(laundry_id) in ('owner','manager','operator'));
create policy customers_create on public.customers for insert to authenticated with check (public.my_role(laundry_id) in ('owner','manager','operator'));
create policy services_read on public.services for select to authenticated using (public.my_role(laundry_id) in ('owner','manager','operator'));
create policy services_create on public.services for insert to authenticated with check (public.my_role(laundry_id) in ('owner','manager'));
create policy services_update on public.services for update to authenticated using (public.my_role(laundry_id) in ('owner','manager'));
create policy orders_read on public.orders for select to authenticated using (public.my_role(laundry_id) in ('owner','manager','operator'));
create policy orders_create on public.orders for insert to authenticated with check (public.my_role(laundry_id) in ('owner','manager','operator'));
create policy orders_update on public.orders for update to authenticated using (public.my_role(laundry_id) in ('owner','manager','operator'));
create policy delivery_read on public.deliveries for select to authenticated using (
  public.my_role(laundry_id) in ('owner','manager','operator') or
  (public.my_role(laundry_id)='courier' and courier_id=(select auth.uid()))
);
create policy delivery_create on public.deliveries for insert to authenticated with check (public.my_role(laundry_id) in ('owner','manager','operator'));
create policy delivery_update on public.deliveries for update to authenticated using (
  public.my_role(laundry_id) in ('owner','manager','operator') or
  (public.my_role(laundry_id)='courier' and courier_id=(select auth.uid()))
);

create schema if not exists nuvora_private;
revoke all on schema nuvora_private from public;
grant usage on schema nuvora_private to authenticated;
create function nuvora_private.create_laundry(p_name text,p_currency text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare new_id uuid;
begin
  if (select auth.uid()) is null then raise exception 'Sesión requerida'; end if;
  insert into public.laundries(name,currency) values (btrim(p_name),upper(p_currency)) returning id into new_id;
  insert into public.memberships values (new_id,(select auth.uid()),'owner');
  return new_id;
end $$;
create function public.create_laundry(p_name text,p_currency text) returns uuid
language sql security invoker set search_path = '' as $$ select nuvora_private.create_laundry(p_name,p_currency) $$;
revoke all on function nuvora_private.create_laundry(text,text),public.create_laundry(text,text) from public,anon;
grant execute on function nuvora_private.create_laundry(text,text),public.create_laundry(text,text) to authenticated;

create function nuvora_private.price_order() returns trigger language plpgsql set search_path = '' as $$
begin
  select price into new.unit_price from public.services
  where laundry_id=new.laundry_id and id=new.service_id and active;
  if not found then raise exception 'Servicio no disponible'; end if;
  return new;
end $$;
create trigger order_price before insert on public.orders for each row execute function nuvora_private.price_order();

create function nuvora_private.check_order_status() returns trigger language plpgsql set search_path = '' as $$
begin
  if new.status <> old.status and not (
    (old.status='received' and new.status in ('washing','cancelled')) or
    (old.status='washing' and new.status in ('ready','cancelled')) or
    (old.status='ready' and new.status in ('completed','cancelled'))
  ) then raise exception 'Cambio de estado inválido'; end if;
  return new;
end $$;
create trigger order_status before update on public.orders for each row execute function nuvora_private.check_order_status();

create function nuvora_private.check_delivery() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then raise exception 'Sesión requerida'; end if;
  if new.courier_id is not null and not exists (
    select 1 from public.memberships where laundry_id=new.laundry_id and user_id=new.courier_id and role='courier'
  ) then raise exception 'Repartidor inválido'; end if;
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
create trigger delivery_change before insert or update on public.deliveries for each row execute function nuvora_private.check_delivery();

create function nuvora_private.record_payment(p_laundry uuid,p_order uuid,p_method text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.my_role(p_laundry) is null or public.my_role(p_laundry) not in ('owner','manager','operator')
  then raise exception 'Permiso denegado'; end if;
  update public.orders set paid_at=now(),payment_method=p_method
    where laundry_id=p_laundry and id=p_order and paid_at is null and status <> 'cancelled';
  if not found then raise exception 'El pedido no admite un cobro'; end if;
end $$;
create function public.record_payment(p_laundry uuid,p_order uuid,p_method text) returns void
language sql security invoker set search_path = '' as $$ select nuvora_private.record_payment(p_laundry,p_order,p_method) $$;
revoke all on function nuvora_private.record_payment(uuid,uuid,text),public.record_payment(uuid,uuid,text) from public,anon;
grant execute on function nuvora_private.record_payment(uuid,uuid,text),public.record_payment(uuid,uuid,text) to authenticated;

create function nuvora_private.assign_staff(p_laundry uuid,p_user uuid,p_role public.staff_role) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.my_role(p_laundry) is distinct from 'owner' or p_role not in ('manager','operator','courier')
  then raise exception 'Permiso denegado'; end if;
  insert into public.memberships values(p_laundry,p_user,p_role);
end $$;
create function public.assign_staff(p_laundry uuid,p_user uuid,p_role public.staff_role) returns void
language sql security invoker set search_path = '' as $$ select nuvora_private.assign_staff(p_laundry,p_user,p_role) $$;
revoke all on function nuvora_private.assign_staff(uuid,uuid,public.staff_role),public.assign_staff(uuid,uuid,public.staff_role) from public,anon;
grant execute on function nuvora_private.assign_staff(uuid,uuid,public.staff_role),public.assign_staff(uuid,uuid,public.staff_role) to authenticated;

create function public.daily_sales(p_laundry uuid,p_from date,p_to date,p_timezone text)
returns table(day date, sales numeric, payments bigint)
language sql stable security invoker set search_path = '' as $$
  select (paid_at at time zone p_timezone)::date,sum(total),count(*)
  from public.orders
  where laundry_id = p_laundry and public.my_role(p_laundry) in ('owner','manager')
    and p_to - p_from between 0 and 366
    and paid_at >= (p_from::timestamp at time zone p_timezone)
    and paid_at < ((p_to+1)::timestamp at time zone p_timezone)
  group by 1 order by 1
$$;
revoke all on function public.daily_sales(uuid,date,date,text) from public,anon;
grant execute on function public.daily_sales(uuid,date,date,text) to authenticated;

