begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); manager_a uuid:=gen_random_uuid(); manager_b uuid:=gen_random_uuid();
  cashier uuid:=gen_random_uuid(); operator uuid:=gen_random_uuid(); courier uuid:=gen_random_uuid();
  outsider uuid:=gen_random_uuid(); shared_staff uuid:=gen_random_uuid();
  shop uuid; foreign_shop uuid; branch_a uuid; branch_b uuid; customer uuid; service uuid;
  order_a uuid; order_b uuid; delivery_a uuid; role_value public.staff_role;
  command text; actor_id uuid; invoice_key uuid; order_cashier uuid; quote jsonb; receipt jsonb; context jsonb;
begin
  insert into auth.users(id) select unnest(array[owner_id,manager_a,manager_b,cashier,operator,courier,outsider,shared_staff]);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Prueba sucursales','DOP');
  -- Modela una lavandería anterior a la integración de Caja.
  delete from nuvora_private.cash_ledger_enabled where laundry_id=shop;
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
    values(shop,branch_a,customer,service,1,'received') returning id into order_a;
  insert into public.orders(laundry_id,branch_id,customer_id,service_id,quantity)
    values(shop,branch_b,customer,service,1) returning id into order_b;
  declare nonce uuid:=gen_random_uuid(); body jsonb; id_leg uuid; proof text; seen jsonb; driver_token uuid:=gen_random_uuid();
   client_row jsonb; new_ticket uuid; n int; observed uuid;revision_a int;
  begin
   perform set_config('request.jwt.claim.sub',owner_id::text,true);
   client_row:=public.custody_read(shop,branch_a,'people','Cliente',0)->0;
   if client_row->>'customer' is distinct from customer::text then raise exception 'Clientes de recepción';end if;
   body:=jsonb_build_object('customer',customer,'mode','pickup','legs',jsonb_build_array(jsonb_build_object(
    'courier',courier,'contact','Persona de retiro','phone','8095550230','address','Calle del Norte 3','day',current_date+2,
    'start','10:00','end','11:00','landmark','Centro','instructions','Puerta principal')));
   declare k uuid; r uuid; quote_data jsonb;
   begin
       k:=nuvora_private.delivery_definition(shop,branch_a,'zone','{"code":"Z1","name":"Primera","priority":1,"sectors":"Los Pinos","active":true}');
       r:=nuvora_private.delivery_definition(shop,branch_a,'rate',jsonb_build_object('zone',k,'mode','both','active',true,'amount',150,'authorized',true,'service',service,'start',current_date));
   body:=jsonb_set(body,'{mode}','"both"')||jsonb_build_object('legs',(body->'legs')||jsonb_build_array(body->'legs'->0||jsonb_build_object('day',current_date+4)),'zone',k);
   quote_data:=nuvora_private.delivery_offer(shop,branch_a,body||'{"order":null}');
   body:=body||jsonb_build_object('confirmation',quote_data->>'confirmation');
   end;
   select count(*) into n from public.orders where laundry_id=shop;
   id_leg:=public.custody_write(shop,branch_a,nonce,'book',body);
   if public.custody_result(shop,branch_a,nonce) is distinct from id_leg
     or public.custody_result(shop,branch_b,nonce) is not null
     or public.custody_result(shop,branch_a,gen_random_uuid()) is not null then
      raise exception 'Recuperación fuera de alcance o inexistente';
   end if;
   if id_leg is null or id_leg is distinct from public.custody_write(shop,branch_a,nonce,'book',body)
     or (select count(*) from public.orders where laundry_id=shop)<>n then raise exception 'Orden ficticia o duplicado';end if;
   if exists(select from public.deliveries d where d.id=id_leg and d.order_id is not null) then raise exception 'Orden desconocida';end if;
   seen:=public.custody_read(shop,branch_a,'planned','',0)->'rows'->0;
   if seen->>'id' is distinct from id_leg::text then raise exception 'Sin retiro';end if;
   reset role;
   if exists(select from nuvora_private.delivery_charges where run_id=(select run_id from public.deliveries where id=id_leg)) then raise exception 'Cargo prematuro';end if;
   perform public.delivery_commerce(shop,branch_a,'rate',(select jsonb_build_object('id',id,'revision',revision,'mode',mode,'zone',zone_id,'start',start_day,'service',service_id,'amount',190,'authorized',true,'active',true) from nuvora_private.delivery_rates where branch_id=branch_a and mode='both'));
   set local role authenticated;
   proof:=public.issue_delivery_code(shop,id_leg);
   perform set_config('request.jwt.claim.sub',courier::text,true);
   if not exists(select from jsonb_array_elements(public.courier_agenda(shop,branch_a,'{}',0)->'rows') x where x->>'id'=id_leg::text and (x->>'can_start')::bool) then raise exception 'No figura en la agenda';end if;
   perform public.delivery_action(shop,branch_a,gen_random_uuid(),'start',jsonb_build_object('id',id_leg,'revision',0,'status','scheduled'));
   if public.confirm_packages(shop,branch_a,id_leg,1,driver_token,proof,3)<>'confirmed' or public.confirm_packages(shop,branch_a,id_leg,1,driver_token,null,null)<>'confirmed' then raise exception 'Sin confirmación del retiro';end if;
   begin
     perform public.custody_write(shop,branch_a,gen_random_uuid(),'receive',jsonb_build_object('leg',id_leg,'revision',2,'visit_revision',2,'count',3));
     raise exception 'Recepción propia';
   exception when insufficient_privilege then null;end;
   perform set_config('request.jwt.claim.sub',owner_id::text,true);
   seen:=public.custody_read(shop,branch_a,'queue','',0)->'rows'->0;
   if (seen->>'bags')::integer is distinct from 3 or seen->>'arrived' is not null then raise exception 'Confundió retiro con recepción';end if;
   body:=jsonb_build_object('leg',id_leg,'revision',seen->'revision','visit_revision',seen->'route_version','count',2,'note','Se recibieron dos bultos','issue','Parcial');
   begin
    perform public.custody_write(shop,branch_b,gen_random_uuid(),'receive',body);
    raise exception 'Otra sucursal';
   exception when insufficient_privilege then null;end;
   nonce:=gen_random_uuid();
   perform public.custody_write(shop,branch_a,nonce,'receive',body);
   perform public.custody_write(shop,branch_a,nonce,'receive',body);
   seen:=public.custody_read(shop,branch_a,'review','',0)->'rows'->0;
   if (seen->>'bags')::int<>3 or (seen->>'counted')::int<>2 or seen->>'arrived' is null then raise exception 'Conteos alterados';end if;
   begin
    perform public.custody_write(shop,branch_a,gen_random_uuid(),'convert',body||jsonb_build_object('revision',seen->'revision','customer',customer));
    raise exception 'Se aceptó una orden con incidencia abierta';
   exception when raise_exception then if sqlerrm='Se aceptó una orden con incidencia abierta' then raise;end if;end;
   perform public.custody_write(shop,branch_a,gen_random_uuid(),'resolve',jsonb_build_object('leg',id_leg,
     'revision',seen->'revision','visit_revision',seen->'route_version','note','Cliente confirma dos bultos, registro revisado'));
   seen:=public.custody_read(shop,branch_a,'convert','',0)->'rows'->0;
   if seen->>'id' is distinct from id_leg::text then raise exception 'Sin conversión disponible';end if;
   if jsonb_array_length(public.custody_read(shop,branch_a,'trail',id_leg::text,0))<5 then raise exception 'Historial sin transiciones';end if;
   nonce:=gen_random_uuid();
   body:=jsonb_build_object('leg',id_leg,'visit_revision',seen->'route_version','revision',seen->'revision','customer',customer,
      'due',now()+interval '3 days','priority','normal','notes',seen->>'tag',
      'lines',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1,'article','Camisa de prueba',
      'quote_key',(select x.quote_key from public.quote_catalog_order(shop,branch_a,customer) x where x.id=service))));
   new_ticket:=public.custody_write(shop,branch_a,nonce,'convert',body);
   if public.custody_result(shop,branch_a,nonce) is distinct from id_leg then
     raise exception 'Falta la visita vinculada tras convertir';
   end if;
   if new_ticket is null or new_ticket is distinct from public.custody_write(shop,branch_a,nonce,'convert',body) then raise exception 'Respuesta repetida';end if;
   if not exists(select from public.orders where id=new_ticket and customer_id=customer and branch_id=branch_a and laundry_id=shop)
     or (select count(*) from public.orders where laundry_id=shop)<>n+1 or not exists(select from public.order_items where order_id=new_ticket and quantity=1)
     or not exists(select from public.deliveries where id=id_leg and order_id=new_ticket) then raise exception 'Conversión incompleta';end if;
   begin
    perform public.custody_write(shop,branch_a,gen_random_uuid(),'convert',body||jsonb_build_object('revision',(seen->>'revision')::integer+1));
    raise exception 'Doble conversión';
   exception when raise_exception then if sqlerrm='Doble conversión' then raise;end if;end;
   reset role;
   if (select count(*) from nuvora_private.delivery_charges where order_id=new_ticket and amount=150 and revoked_at is null)<>1
    or (select count(*) from public.deliveries where order_id=new_ticket)<>2
    or exists(select from public.invoices where order_id=new_ticket)
    or exists(select from public.payments where order_id=new_ticket) then raise exception 'Desvío de tarifa o financiera';end if;
   if not exists(select from public.orders where id=new_ticket and revision=0) then raise exception 'La vinculación modificó los renglones';end if;
   set local role authenticated;
  end;
end $$;
rollback;
