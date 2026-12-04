create table public.branches (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null references public.laundries,
  name text not null check (char_length(btrim(name)) between 2 and 100),
  address text, phone text, hours text,
  is_main boolean not null default false,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (laundry_id,id)
);
create unique index branches_one_main on public.branches(laundry_id) where is_main;
create table public.membership_branches (
  laundry_id uuid not null, user_id uuid not null, branch_id uuid not null,
  primary key (laundry_id,user_id,branch_id),
  foreign key (laundry_id,user_id) references public.memberships on delete cascade,
  foreign key (laundry_id,branch_id) references public.branches(laundry_id,id)
);
alter table public.branches enable row level security;
alter table public.membership_branches enable row level security;
revoke all on public.branches,public.membership_branches from public,anon,authenticated;

create function nuvora_private.add_main_branch() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  insert into public.branches(laundry_id,name,is_main) values(new.id,'Sucursal principal',true);
  return new;
end $$;
create trigger laundry_main_branch after insert on public.laundries
for each row execute function nuvora_private.add_main_branch();
insert into public.branches(laundry_id,name,address,phone,hours,is_main)
select l.id,'Sucursal principal',s.address,s.phone,s.hours,true
from public.laundries l left join public.store_settings s on s.laundry_id=l.id;

create function nuvora_private.assign_main_branch() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  insert into public.membership_branches(laundry_id,user_id,branch_id)
  select new.laundry_id,new.user_id,id from public.branches where laundry_id=new.laundry_id and is_main;
  return new;
end $$;
create trigger membership_main_branch after insert on public.memberships
for each row when (new.role<>'owner') execute function nuvora_private.assign_main_branch();
insert into public.membership_branches(laundry_id,user_id,branch_id)
select m.laundry_id,m.user_id,b.id from public.memberships m
join public.branches b on b.laundry_id=m.laundry_id and b.is_main where m.role<>'owner';

create function nuvora_private.default_operation_branch() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if tg_table_name='deliveries' and new.branch_id is null then
    select branch_id into new.branch_id from public.orders where laundry_id=new.laundry_id and id=new.order_id;
  end if;
  if new.branch_id is null then
    select id into strict new.branch_id from public.branches where laundry_id=new.laundry_id and is_main;
  end if;
  return new;
end $$;
revoke all on function nuvora_private.add_main_branch(),nuvora_private.assign_main_branch(),nuvora_private.default_operation_branch() from public,anon,authenticated;

alter table public.orders add column branch_id uuid;
update public.orders o set branch_id=b.id from public.branches b where b.laundry_id=o.laundry_id and b.is_main;
alter table public.orders alter column branch_id set not null,
  add foreign key (laundry_id,branch_id) references public.branches(laundry_id,id);
create index orders_branch_date_idx on public.orders(laundry_id,branch_id,created_at);

alter table public.deliveries add column branch_id uuid;
-- The delivery trigger requires an authenticated actor. The backfill changes only branch_id.
alter table public.deliveries disable trigger delivery_change;
update public.deliveries d set branch_id=o.branch_id from public.orders o where o.laundry_id=d.laundry_id and o.id=d.order_id;
alter table public.deliveries enable trigger delivery_change;
alter table public.deliveries alter column branch_id set not null,
  add foreign key (laundry_id,branch_id) references public.branches(laundry_id,id);
create index deliveries_branch_date_idx on public.deliveries(laundry_id,branch_id,scheduled_at);

alter table public.expenses add column branch_id uuid;
update public.expenses e set branch_id=b.id from public.branches b where b.laundry_id=e.laundry_id and b.is_main;
alter table public.expenses alter column branch_id set not null,
  add foreign key (laundry_id,branch_id) references public.branches(laundry_id,id);
create index expenses_branch_date_idx on public.expenses(laundry_id,branch_id,spent_on);

create trigger order_default_branch before insert on public.orders for each row execute function nuvora_private.default_operation_branch();
create trigger delivery_default_branch before insert on public.deliveries for each row execute function nuvora_private.default_operation_branch();
create trigger expense_default_branch before insert on public.expenses for each row execute function nuvora_private.default_operation_branch();

create function nuvora_private.prevent_new_wallet_payment() returns trigger
language plpgsql set search_path='' as $$
begin
  if new.payment_method='wallet' and (tg_op='INSERT' or old.payment_method is distinct from new.payment_method) then
    raise exception 'Yape / Plin solo está disponible en el historial';
  end if;
  return new;
end $$;
revoke all on function nuvora_private.prevent_new_wallet_payment() from public,anon,authenticated;
create trigger order_no_new_wallet before insert or update of payment_method on public.orders
for each row execute function nuvora_private.prevent_new_wallet_payment();

create table nuvora_private.branch_model_currency_backup (
  laundry_id uuid primary key references public.laundries on delete cascade,
  currency text not null
);
alter table nuvora_private.branch_model_currency_backup enable row level security;
revoke all on nuvora_private.branch_model_currency_backup from public,anon,authenticated;
insert into nuvora_private.branch_model_currency_backup select id,currency from public.laundries where currency<>'DOP';
update public.laundries set currency='DOP' where currency<>'DOP';
