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
  update public.orders set status='washing' where id=o;
  update public.orders set status='ready' where id=o;
  d:=public.delivery_action(shop,expense_branch,gen_random_uuid(),'create',jsonb_build_object('order',o,'customer',c,'mode','dropoff','legs',jsonb_build_array(jsonb_build_object('contact','Cliente sintético','address','Calle sintética 1','phone','8095550111','day',current_date+2,'start','09:00','end','10:00','courier','00a60001-0000-4000-8000-000000000002'))));
  code := public.issue_delivery_code(shop,d);
  wrong := case when code='00000000' then '00000001' else '00000000' end;
  perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000003',true);
  alt := public.create_laundry('Otra tienda sintética','DOP');
  if exists(select 1 from public.expenses where laundry_id=shop) or exists(select 1 from public.store_settings where laundry_id=shop)
    or exists(select 1 from public.deliveries where id=d) or public.complete_delivery(shop,d,code) then raise exception 'cross-tenant'; end if;
  perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000002',true);
  if exists(select 1 from public.expenses where laundry_id=shop) then raise exception 'courier scope'; end if;
  perform public.delivery_action(shop,expense_branch,gen_random_uuid(),'start',jsonb_build_object('id',d,'revision',0,'status','scheduled','reason','Cambio solicitado'));
  begin
    update public.deliveries set status='delivered' where id=d;
    raise exception 'direct status bypass';
  exception when insufficient_privilege then null; when raise_exception then
    if sqlerrm <> 'Se requiere el código de entrega' then raise; end if;
  end;
  if public.complete_delivery(shop,d,wrong) then raise exception 'invalid code accepted'; end if;
  if not public.complete_delivery(shop,d,code) then raise exception 'valid code rejected'; end if;
  if not exists(select 1 from public.deliveries where id=d and completed_at is not null and completed_by_name='Repartidor') then
    raise exception 'delivery history missing';
  end if;
  if public.complete_delivery(shop,d,code) then raise exception 'replayed code accepted'; end if;
  perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000001',true);
  if public.delivery_view(shop,expense_branch,'board',jsonb_build_object('q',d::text),0)->'rows'->0->>'mode' is distinct from 'dropoff'
    then raise exception 'Entrega finalizada mal clasificada';end if;
  insert into public.orders(laundry_id,customer_id,service_id,quantity) values(shop,c,s,1) returning id into o;
  pickup:=public.delivery_action(shop,expense_branch,gen_random_uuid(),'create',jsonb_build_object('order',o,'customer',c,'mode','both','legs',jsonb_build_array(jsonb_build_object('contact','Cliente sintético','address','Calle sintética 1','phone','8095550111','day',current_date+2,'start','09:00','end','10:00','courier','00a60001-0000-4000-8000-000000000002'),jsonb_build_object('contact','Cliente sintético','address','Calle sintética 1','phone','8095550111','day',current_date+3,'start','15:00','end','17:00'))));
  declare
   confirmation text:=public.issue_delivery_code(shop,pickup);
   pending_leg uuid;
  begin
   select id into strict pending_leg from public.deliveries where order_id=o and direction='dropoff';
   perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000002',true);
   perform public.delivery_action(shop,expense_branch,gen_random_uuid(),'start',jsonb_build_object('id',pickup,'revision',0,'status','scheduled'));
   if not public.complete_delivery(shop,pickup,confirmation) then raise exception 'Retiro no confirmado';end if;
   perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000001',true);
   perform public.delivery_action(shop,expense_branch,gen_random_uuid(),'cancel',jsonb_build_object('id',pending_leg,'revision',0,'status','scheduled','reason','Cambio del cliente'));
   if not exists(select from public.deliveries where id=pickup and status='delivered' and cancelled_at is null and completed_at is not null) or
     public.delivery_view(shop,expense_branch,'board',jsonb_build_object('q',pickup::text),0)->'rows'->0->>'stage' is distinct from 'cancelled'
     then raise exception 'Cancelación alteró un retiro confirmado';end if;
  end;

  perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000001',true);
  insert into public.orders(laundry_id,customer_id,service_id,quantity) values(shop,c,s,1) returning id into o;
  pickup:=public.delivery_action(shop,expense_branch,gen_random_uuid(),'create',jsonb_build_object('order',o,'customer',c,'mode','pickup','legs',jsonb_build_array(jsonb_build_object('contact','Cliente sintético','address','Calle sintética 1','phone','8095550111','day',current_date+2,'start','09:00','end','10:00','courier','00a60001-0000-4000-8000-000000000002'))));
  code := public.issue_delivery_code(shop,pickup);
  wrong := case when code='00000000' then '00000001' else '00000000' end;
  perform set_config('request.jwt.claim.sub','00a60001-0000-4000-8000-000000000002',true);
  perform public.delivery_action(shop,expense_branch,gen_random_uuid(),'start',jsonb_build_object('id',pickup,'revision',0,'status','scheduled','reason','Cambio solicitado'));
  for attempt in 1..5 loop
    if public.complete_delivery(shop,pickup,wrong) then raise exception 'invalid code accepted'; end if;
  end loop;
  if public.complete_delivery(shop,pickup,code) then raise exception 'attempt limit bypass'; end if;
end $$;
select 'delivery and tenant checks passed' as verification;
rollback;
