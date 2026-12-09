begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); other_owner uuid:=gen_random_uuid(); cashier uuid:=gen_random_uuid();
  shop uuid; foreign_shop uuid; main uuid; second uuid; foreign_branch uuid;
  customer uuid; regular uuid; foreign_customer uuid;
  service uuid; list uuid; branch_rate uuid; general_rate uuid; scoped_rate uuid; ticket uuid;
  today date:=(statement_timestamp() at time zone 'America/Santo_Domingo')::date;
  due timestamptz:=now()+interval '1 day';
  rate jsonb; line jsonb; token text; old_quote text; old_snapshot jsonb;
  updated timestamptz; prices numeric[];
begin
  insert into auth.users(id,email) values(owner_id,'availability-owner@example.invalid'),
    (other_owner,'availability-other@example.invalid'),(cashier,'availability-cashier@example.invalid');
  perform set_config('request.jwt.claim.sub',other_owner::text,true);
  foreign_shop:=public.create_laundry('Otra lavandería','DOP');
  select id into foreign_branch from public.branches where laundry_id=foreign_shop and is_main;
  insert into public.customers(laundry_id,name) values(foreign_shop,'Cliente ajeno') returning id into foreign_customer;

  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Tarifas de prueba','DOP');
  select id into main from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Segunda sucursal') returning id into second;
  insert into public.memberships(laundry_id,user_id,role) values(shop,cashier,'cashier');
  insert into public.customers(laundry_id,name) values(shop,'Cliente de convenio') returning id into customer;
  insert into public.customers(laundry_id,name) values(shop,'Cliente regular') returning id into regular;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado','pieza',100.08) returning id into service;
  insert into nuvora_private.billing_enabled values(shop);

  set local role authenticated;
  select quote_key into old_quote from public.quote_catalog_order(shop,main,customer) q where q.id=service;
  if old_quote is null or not exists(select from public.quote_catalog_order(shop,second,customer) q
    where q.id=service and price=100.08 and price_source='base') then
    raise exception 'Un servicio existente debe estar disponible en todas las sucursales activas';
  end if;

  list:=public.change_catalog_commercial(shop,'list',null,'{"code":"vip","name":"Convenio VIP","active":true}');
  perform public.change_catalog_commercial(shop,'assignment',customer,jsonb_build_object('list_id',list));
  rate:=jsonb_build_object('branch_id',main,'service_id',service,'price','90.02','valid_from',today,'active',true,'reason','Tarifa de cobertura');
  branch_rate:=public.change_catalog_commercial(shop,'rate',null,rate);
  general_rate:=public.change_catalog_commercial(shop,'rate',null,
    rate||jsonb_build_object('branch_id',null,'list_id',list,'price','80.03'));
  scoped_rate:=public.change_catalog_commercial(shop,'rate',null,rate||jsonb_build_object('list_id',list,'price','70.04','valid_until',today));

  select array_agg(price order by ordinal) into prices from (
    select price,1 ordinal from public.quote_catalog_order(shop,main,customer) q where q.id=service and price_source='customer_branch'
    union all select price,2 from public.quote_catalog_order(shop,second,customer) q where q.id=service and price_source='customer_list'
    union all select price,3 from public.quote_catalog_order(shop,main,regular) q where q.id=service and price_source='branch'
    union all select price,4 from public.quote_catalog_order(shop,second,regular) q where q.id=service and price_source='base'
  ) expected;
  if prices is distinct from array[70.04,80.03,90.02,100.08] then raise exception 'Falló la prioridad de precios'; end if;

  perform public.change_catalog_commercial(shop,'rate',null,rate||jsonb_build_object('list_id',list,'price','50.01','valid_from',today+1));
  perform public.change_catalog_commercial(shop,'rate',null,rate||jsonb_build_object('list_id',list,'price','40.01','valid_from',today-2,'valid_until',today-1));
  select quote_key into token from public.quote_catalog_order(shop,main,customer) q where q.id=service and price=70.04;
  if token is null then raise exception 'Una tarifa futura o vencida desplazó la tarifa vigente'; end if;
  reset role;
  if (nuvora_private.catalog_price(shop,main,customer,service,((today+1)::text||' 03:59:59+00')::timestamptz)->>'price')::numeric<>70.04
    or (nuvora_private.catalog_price(shop,main,customer,service,((today+1)::text||' 04:00:00+00')::timestamptz)->>'price')::numeric<>50.01
    then raise exception 'La transición de vigencia debe usar la medianoche de Santo Domingo'; end if;
  set local role authenticated;
  begin
    perform public.change_catalog_commercial(shop,'rate',null,rate||jsonb_build_object('list_id',list,'valid_until',today));
    raise exception 'Se aceptó una vigencia superpuesta';
  exception when raise_exception then if sqlerrm not like 'La vigencia se superpone%' then raise; end if; end;
  begin
    perform public.change_catalog_commercial(shop,'rate',null,rate||'{"price":"9.999"}');
    raise exception 'Se aceptó un precio con tres decimales';
  exception when raise_exception then if sqlerrm<>'El precio debe tener hasta dos decimales' then raise; end if; end;

  line:=jsonb_build_object('service_id',service,'quantity',2,'quote_key',token);
  begin
    perform public.create_branch_order(shop,main,customer,due,'normal','',jsonb_build_array(line||jsonb_build_object('quote_key',old_quote)));
    raise exception 'Se aceptó la cotización anterior';
  exception when sqlstate 'P4090' then null; end;
  begin
    perform public.create_branch_order(shop,main,customer,due,'normal','',jsonb_build_array(line||'{"unit_price":0}'));
    raise exception 'Se aceptó un precio arbitrario';
  exception when raise_exception then if sqlerrm<>'El servidor determina el precio de cada servicio' then raise; end if; end;
  ticket:=public.create_branch_order(shop,main,customer,due,'normal','',jsonb_build_array(line));
  select commercial_price into old_snapshot from public.order_items where order_items.order_id=ticket and position=1;
  if old_snapshot->>'rate_id' is distinct from scoped_rate::text then raise exception 'Falta la tarifa en el snapshot'; end if;

  select updated_at into updated from public.catalog_price_lists where id=list;
  perform public.change_catalog_commercial(shop,'list',list,jsonb_build_object('name','Convenio VIP','code','VIP','active',false,'updated_at',updated));
  if not exists(select from public.quote_catalog_order(shop,main,customer) q where q.id=service and price=90.02 and price_source='branch')
    then raise exception 'La lista inactiva debe caer a precio de sucursal'; end if;
  select updated_at into updated from public.services where id=service;
  perform public.change_catalog_commercial(shop,'availability',service,jsonb_build_object('general',false,'branches',jsonb_build_array(second),'updated_at',updated));
  if exists(select from public.quote_catalog_order(shop,main,customer) q where q.id=service) then raise exception 'Se cotizó un servicio restringido'; end if;
  begin
    perform public.create_branch_order(shop,main,customer,due,'normal','',jsonb_build_array(line));
    raise exception 'Se agregó un servicio no disponible';
  exception when raise_exception then if sqlerrm<>'Servicio no disponible en la sucursal' then raise; end if; end;
  begin
    perform public.edit_item_order(shop,ticket,0,regular,due,'normal','',jsonb_build_array(line||'{"original_position":1}'));
    raise exception 'Se cambió el cliente sin confirmar el precio histórico';
  exception when raise_exception then if sqlerrm not like 'Confirma que deseas conservar%' then raise; end if; end;
  perform public.edit_item_order(shop,ticket,0,regular,due,'normal','',jsonb_build_array(line||'{"original_position":1,"retain_original_prices":true}'));
  if not exists(select from public.order_items i where i.order_id=ticket and i.unit_price=70.04 and i.commercial_price=old_snapshot)
    or not exists(select from public.orders where id=ticket and total=140.08)
    then raise exception 'Se repreció una línea histórica'; end if;
  if (select count(*) from public.catalog_price_history where service_id=service)<>5 or not exists(
    select from public.catalog_price_history h join public.audit_log a on a.id=h.audit_id
    where h.service_id=service and h.new_price=90.02 and h.currency='DOP' and a.actor_id=owner_id and h.reason='Tarifa de cobertura')
    then raise exception 'Historial de tarifas incompleto'; end if;

  begin
    perform public.change_catalog_commercial(shop,'assignment',foreign_customer,jsonb_build_object('list_id',list));
    raise exception 'Se aceptó un cliente de otra lavandería';
  exception when raise_exception then if sqlerrm<>'Cliente no disponible' then raise; end if; end;
  begin
    perform public.quote_catalog_order(shop,foreign_branch,customer);
    raise exception 'Se cotizó una sucursal de otra lavandería';
  exception when insufficient_privilege then null; end;

  perform set_config('request.jwt.claim.sub',cashier::text,true);
  if exists(select from public.catalog_price_history where laundry_id=shop)
    or exists(select from public.catalog_price_lists where laundry_id=shop)
    or exists(select from public.catalog_customer_lists where laundry_id=shop) then raise exception 'Caja accedió a gestión comercial'; end if;
  begin
    perform public.change_catalog_commercial(shop,'assignment',regular,jsonb_build_object('list_id',list));
    raise exception 'Caja editó asignaciones';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',other_owner::text,true);
  if exists(select from public.catalog_price_rates where laundry_id=shop) then raise exception 'Fuga entre lavanderías'; end if;
  begin
    perform public.quote_catalog_order(shop,main,customer);
    raise exception 'El propietario de otra lavandería obtuvo una cotización';
  exception when insufficient_privilege then null; end;
  if has_function_privilege('anon','public.quote_catalog_order(uuid,uuid,uuid)','execute')
    or has_function_privilege('authenticated','nuvora_private.catalog_price(uuid,uuid,uuid,uuid,timestamptz)','execute')
    then raise exception 'Permisos excesivos de cotización'; end if;
end $$;
rollback;
