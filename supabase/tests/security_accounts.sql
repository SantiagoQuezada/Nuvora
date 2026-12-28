begin;
do $$
<<security_accounts>>
declare
  owner_id uuid:=gen_random_uuid();
  courier_id uuid:=gen_random_uuid();
  shop uuid;
  branch uuid;
  customer uuid;
  service uuid;
  ticket uuid;
  existing_delivery uuid;
begin
  insert into auth.users(id,email,email_confirmed_at)
    values(owner_id,'security-owner@example.invalid',now()),(courier_id,'security-courier@example.invalid',now());
  set local role service_role;
  shop:=public.initialize_company('Nuvora seguridad',owner_id);
  reset role;
  select id into strict branch from public.branches where laundry_id=shop and is_main;
  insert into public.memberships(laundry_id,user_id,role) values(shop,courier_id,'courier');
  insert into public.customers(laundry_id,name) values(shop,'Cliente sintético') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Servicio sintético','pieza',10) returning id into service;

  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  set local role authenticated;
  ticket:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  existing_delivery:=public.delivery_action(shop,branch,gen_random_uuid(),'create',jsonb_build_object('order',ticket,'customer',customer,'mode','pickup','legs',jsonb_build_array(jsonb_build_object('contact','Cliente sintético','address','Calle sintética 1','phone','8095550111','day',current_date+2,'start','09:00','end','10:00','courier',courier_id))));
  reset role;
  update auth.users set banned_until=now()+interval '1 hour' where id=courier_id;
  set local role authenticated;
  begin
    insert into public.deliveries(laundry_id,order_id,courier_id,direction,contact_name,address,scheduled_at)
      values(shop,ticket,courier_id,'dropoff','Cliente sintético','Calle sintética 1',now());
    raise exception 'Se asignó una solicitud a un repartidor suspendido';
  exception when insufficient_privilege then null; end;
  if not exists(select from public.deliveries d where d.id=existing_delivery and d.courier_id=security_accounts.courier_id) then
    raise exception 'La suspensión alteró la asignación histórica'; end if;
  begin
    update public.deliveries set scheduled_at=now()+interval '2 days' where id=existing_delivery;
    raise exception 'Se reprogramó un reparto con una cuenta suspendida';
  exception when insufficient_privilege then null; end;
  begin
    update public.deliveries set order_id=gen_random_uuid() where id=existing_delivery;
    raise exception 'Se cambió la orden mediante un permiso de columna';
  exception when insufficient_privilege then null; end;
  begin
    update public.deliveries set branch_id=gen_random_uuid() where id=existing_delivery;
    raise exception 'Se cambió la sucursal mediante un permiso de columna';
  exception when insufficient_privilege then null; end;
  begin
    perform public.delivery_action(shop,branch,gen_random_uuid(),'start',jsonb_build_object('id',existing_delivery,'revision',0,'status','scheduled','reason','Cambio solicitado'));
    raise exception 'Inicio con cuenta suspendida';
  exception when insufficient_privilege then null;end;
  begin
    update public.deliveries set status='scheduled' where id=existing_delivery;
    raise exception 'Se reactivó un reparto con una cuenta suspendida';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',courier_id::text,true);
  if public.my_role(shop) is not null or exists(select from public.deliveries where id=existing_delivery) then
    raise exception 'La sesión anterior de un repartidor suspendido conservó acceso'; end if;
  reset role;
  update auth.users set banned_until=now()+interval '1 hour' where id=owner_id;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  set local role authenticated;
  if public.my_role(shop) is not null then raise exception 'Sesión de administración suspendida conservó acceso'; end if;
  reset role;
  if not exists(select from public.memberships where laundry_id=shop and user_id=owner_id and active and role='owner') then
    raise exception 'La suspensión alteró la identidad del administrador'; end if;

  update auth.users set banned_until=null where id=owner_id;
  set local role authenticated;
  if public.my_role(shop) is distinct from 'owner'::public.staff_role then raise exception 'La cuenta rehabilitada no recuperó su rol'; end if;
  for attempt in 1..12 loop
    if not public.consume_edge_limit('staff-account') then raise exception 'Límite prematuro'; end if;
  end loop;
  for attempt in 1..30 loop
    if not public.consume_edge_limit('staff-provision') then raise exception 'El alta consumió el límite de otra acción'; end if;
  end loop;
  if public.consume_edge_limit('staff-provision') or not public.consume_edge_limit('staff-initial-password')
    or not public.consume_edge_limit('staff-recovery') then raise exception 'Los límites de incorporación no son independientes'; end if;
  if public.consume_edge_limit('staff-account') or not public.consume_edge_limit('staff-photo')
      or public.consume_edge_limit('unknown') then raise exception 'El límite no se aplica por actor y acción'; end if;
  reset role;
  update nuvora_private.edge_rate_limits set started_at=clock_timestamp()-interval '6 minutes';
  set local role authenticated;
  if not public.consume_edge_limit('staff-account') then raise exception 'El límite no se restablece'; end if;
end $$;
rollback;
