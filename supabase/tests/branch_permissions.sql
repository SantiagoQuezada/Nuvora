begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); manager_a uuid:=gen_random_uuid(); manager_b uuid:=gen_random_uuid();
  cashier uuid:=gen_random_uuid(); operator uuid:=gen_random_uuid(); courier uuid:=gen_random_uuid();
  outsider uuid:=gen_random_uuid(); shared_staff uuid:=gen_random_uuid();
  shop uuid; foreign_shop uuid; branch_a uuid; branch_b uuid; customer uuid; service uuid;
  order_a uuid; order_b uuid; delivery_a uuid; role_value public.staff_role;
begin
  insert into auth.users(id) select unnest(array[owner_id,manager_a,manager_b,cashier,operator,courier,outsider,shared_staff]);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Prueba sucursales','DOP');
  select id into strict branch_a from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Sucursal B') returning id into branch_b;
  insert into public.memberships(laundry_id,user_id,role) values
    (shop,manager_a,'manager'),(shop,manager_b,'manager'),(shop,cashier,'cashier'),
    (shop,operator,'operator'),(shop,courier,'courier'),(shop,shared_staff,'operator');
  delete from public.membership_branches where laundry_id=shop and user_id=manager_b;
  insert into public.membership_branches values(shop,manager_b,branch_b),(shop,shared_staff,branch_b);
  insert into public.customers(laundry_id,name) values(shop,'Cliente compartido') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado','kg',10) returning id into service;
  insert into public.orders(laundry_id,branch_id,customer_id,service_id,quantity,status)
    values(shop,branch_a,customer,service,1,'ready') returning id into order_a;
  insert into public.orders(laundry_id,branch_id,customer_id,service_id,quantity)
    values(shop,branch_b,customer,service,1) returning id into order_b;
  insert into public.expenses(laundry_id,branch_id,category,description,amount,spent_on)
    values(shop,branch_a,'otros','Gasto de A',10,current_date),(shop,branch_b,'otros','Gasto de B',10,current_date);
  insert into public.deliveries(laundry_id,order_id,courier_id,direction,contact_name,address,scheduled_at)
    values(shop,order_a,courier,'dropoff','Cliente A','Calle de prueba',now()) returning id into delivery_a;
  insert into public.deliveries(laundry_id,order_id,direction,contact_name,address,scheduled_at)
    values(shop,order_a,'pickup','Cliente A','Calle de prueba',now()),(shop,order_b,'dropoff','Cliente B','Calle de prueba',now());
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  foreign_shop:=public.create_laundry('Empresa independiente','DOP');
  set local role authenticated;
  if exists(select 1 from public.branches where laundry_id=shop) then raise exception 'Sucursal de otra empresa visible'; end if;
  perform set_config('request.jwt.claim.sub',manager_a::text,true);
  if (select count(*) from public.orders where laundry_id=shop)<>1 or (select count(*) from public.expenses where laundry_id=shop)<>1
    or (select count(*) from public.deliveries where laundry_id=shop)<>2 then raise exception 'Alcance A incorrecto'; end if;
  update public.orders set status='washing' where id=order_b;
  if found then raise exception 'Actualización fuera de alcance'; end if;
  delete from public.expenses where laundry_id=shop and branch_id=branch_b;
  if found then raise exception 'Gasto fuera de alcance'; end if;
  begin
    perform public.record_payment(shop,order_b,'cash');
    raise exception 'Cobro fuera de alcance';
  exception when raise_exception then
    if sqlerrm<>'El pedido no admite un cobro' then raise; end if;
  end;
  begin
    perform public.edit_staff_profile(shop,manager_b,'{}','owner',true);
    raise exception 'Elevación de rol permitida';
  exception when raise_exception then
    if sqlerrm<>'Permiso denegado' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',manager_b::text,true);
  if not exists(select 1 from public.orders where id=order_b) or exists(select 1 from public.orders where id=order_a)
    then raise exception 'Alcance B incorrecto'; end if;
  perform set_config('request.jwt.claim.sub',shared_staff::text,true);
  if (select count(*) from public.orders where laundry_id=shop)<>2 or exists(select 1 from public.branches where laundry_id=foreign_shop)
    then raise exception 'Asignación de dos sucursales incorrecta'; end if;
  perform set_config('request.jwt.claim.sub',operator::text,true);
  begin
    perform public.record_payment(shop,order_a,'cash');
    raise exception 'Operador puede cobrar';
  exception when raise_exception then
    if sqlerrm<>'Permiso denegado' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',cashier::text,true);
  perform public.record_payment(shop,order_a,'cash');
  update public.orders set status='completed' where id=order_a;
  perform set_config('request.jwt.claim.sub',courier::text,true);
  if (select count(*) from public.deliveries where laundry_id=shop)<>1 or not exists(select 1 from public.deliveries where id=delivery_a)
    then raise exception 'Repartidor puede ver entregas ajenas'; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  update public.orders set status='cancelled' where id=order_b;
  update public.deliveries set status='in_transit' where order_id=order_b;
  update public.deliveries set status='failed' where order_id=order_b;
  perform public.manage_branch_retirement(shop,branch_b,'archive');
  perform set_config('request.jwt.claim.sub',manager_b::text,true);
  select public.my_role(shop) into role_value;
  if role_value is not null or exists(select 1 from public.orders where laundry_id=shop) then raise exception 'Sucursal inactiva accesible'; end if;
  reset role;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  begin
    update public.memberships set active=false where laundry_id=shop and user_id=owner_id;
    raise exception 'Propietario desactivado';
  exception when raise_exception then if sqlerrm<>'Rol o estado protegido' then raise; end if; end;
  if has_table_privilege('anon','public.branches','select') or has_table_privilege('anon','public.orders','select')
    then raise exception 'Tablas accesibles para anónimo'; end if;
end $$;
rollback;
