begin;
insert into auth.users(id) values ('00a60001-0000-4000-8000-000000000001'),('00a60001-0000-4000-8000-000000000002'),('00a60001-0000-4000-8000-000000000003');
set local role authenticated;
select set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000001',true);
do $$
declare shop uuid; c uuid; s uuid; o uuid; d uuid; pickup uuid; code text; wrong text; alt uuid; expense_branch uuid;
begin
  shop := public.create_laundry('Tienda sintética','DOP');
  insert into public.store_settings(laundry_id,email) values(shop,'test@example.invalid');
  update public.store_settings set hours='Horario de prueba' where laundry_id=shop;
  select id into strict expense_branch from public.branches where laundry_id=shop and is_main;
  perform public.expense_command(shop,expense_branch,'create',jsonb_build_object('key',gen_random_uuid(),'concept','Gasto sintético',
    'category_id',public.expense_read(shop,expense_branch,'categories','{}')->0->>'id','amount','10',
    'spent_on',(now() at time zone 'America/Santo_Domingo')::date));
  perform public.assign_staff(shop,'00a60001-0000-4000-8000-000000000002','courier');
  c:=public.customer_change(shop,null,null,null,'create','{"name":"Cliente sintético","document_type":"cedula"}',false);
  s:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado','price','10',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='kg')));
  insert into public.orders(laundry_id,customer_id,service_id,quantity) values(shop,c,s,1) returning id into o;
  insert into public.deliveries(laundry_id,order_id,courier_id,direction,contact_name,address,scheduled_at)
    values(shop,o,'00a60001-0000-4000-8000-000000000002','dropoff','Cliente sintético','Calle sintética 1',now()) returning id into d;
  code := public.issue_delivery_code(shop,d);
  wrong := case when code='00000000' then '00000001' else '00000000' end;
  perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000003',true);
  alt := public.create_laundry('Otra tienda sintética','DOP');
  if exists(select 1 from public.expenses where laundry_id=shop) or exists(select 1 from public.store_settings where laundry_id=shop)
    or exists(select 1 from public.deliveries where id=d) or public.complete_delivery(shop,d,code) then raise exception 'cross-tenant'; end if;
  perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000002',true);
  if exists(select 1 from public.expenses where laundry_id=shop) then raise exception 'courier scope'; end if;
  update public.deliveries set status='in_transit' where id=d;
  begin
    update public.deliveries set status='delivered' where id=d;
    raise exception 'direct status bypass';
  exception when raise_exception then
    if sqlerrm <> 'Se requiere el código de entrega' then raise; end if;
  end;
  if public.complete_delivery(shop,d,wrong) then raise exception 'invalid code accepted'; end if;
  if not public.complete_delivery(shop,d,code) then raise exception 'valid code rejected'; end if;
  if not exists(select 1 from public.deliveries where id=d and completed_at is not null and completed_by_name='Repartidor') then
    raise exception 'delivery history missing';
  end if;
  if public.complete_delivery(shop,d,code) then raise exception 'replayed code accepted'; end if;
  perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000001',true);
  insert into public.deliveries(laundry_id,order_id,courier_id,direction,contact_name,address,scheduled_at)
    values(shop,o,'00a60001-0000-4000-8000-000000000002','pickup','Cliente sintético','Calle sintética 1',now()) returning id into pickup;
  code := public.issue_delivery_code(shop,pickup);
  wrong := case when code='00000000' then '00000001' else '00000000' end;
  perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000002',true);
  update public.deliveries set status='in_transit' where id=pickup;
  for attempt in 1..5 loop
    if public.complete_delivery(shop,pickup,wrong) then raise exception 'invalid code accepted'; end if;
  end loop;
  if public.complete_delivery(shop,pickup,code) then raise exception 'attempt limit bypass'; end if;
end $$;
select 'delivery and tenant checks passed' as verification;
rollback;
