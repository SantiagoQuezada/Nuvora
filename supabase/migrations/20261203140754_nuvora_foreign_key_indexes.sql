create index deliveries_membership_idx on public.deliveries(laundry_id,courier_id);
create index orders_customer_idx on public.orders(laundry_id,customer_id);
create index orders_service_idx on public.orders(laundry_id,service_id);
