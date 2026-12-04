alter table public.deliveries
  add column completed_at timestamptz,
  add column completed_by_name text;

create function nuvora_private.record_delivery_completion() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if old.status is distinct from new.status and new.status='delivered' then
    new.completed_at := statement_timestamp();
    select coalesce(m.staff_name, left(nullif(btrim(u.raw_user_meta_data->>'display_name'),''),80), 'Repartidor')
      into new.completed_by_name
      from public.memberships m join auth.users u on u.id=m.user_id
      where m.laundry_id=new.laundry_id and m.user_id=auth.uid() and m.role='courier';
  end if;
  return new;
end $$;
revoke all on function nuvora_private.record_delivery_completion() from public,anon,authenticated;
create trigger delivery_record_completion before update of status on public.deliveries
for each row execute function nuvora_private.record_delivery_completion();

create index orders_customer_history_idx on public.orders(laundry_id,customer_id,created_at desc,id);

alter table public.orders add column service_name text;
create or replace function nuvora_private.price_order() returns trigger language plpgsql set search_path='' as $$
begin
  select price,name into new.unit_price,new.service_name from public.services
  where laundry_id=new.laundry_id and id=new.service_id and active;
  if not found then raise exception 'Servicio no disponible'; end if;
  return new;
end $$;
