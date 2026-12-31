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
  foreach actor_id in array array[branch_a,branch_b] loop
    perform public.expense_command(shop,actor_id,'create',jsonb_build_object('key',gen_random_uuid(),'concept','Gasto de prueba',
      'category_id',public.expense_read(shop,actor_id,'categories','{}')->0->>'id','amount','10',
      'spent_on',(now() at time zone 'America/Santo_Domingo')::date));
  end loop;
  perform public.delivery_action(shop,branch_a,gen_random_uuid(),'create',jsonb_build_object('order',order_a,'customer',customer,'mode','both','legs',jsonb_build_array(jsonb_build_object('contact','Cliente sintético','address','Calle sintética 1','phone','8095550111','day',current_date+2,'start','09:00','end','10:00','courier',courier),jsonb_build_object('contact','Cliente sintético','address','Calle sintética 1','phone','8095550111','day',current_date+2,'start','15:00','end','17:00','courier',courier))));
  select id into strict delivery_a from public.deliveries where order_id=order_a and direction='dropoff';
  -- Delivery 2.4 requires physical handover before branch processing.
  declare pickup_leg uuid; handoff text;
  begin
   select id into strict pickup_leg from public.deliveries where order_id=order_a and direction='pickup';
   handoff:=public.issue_delivery_code(shop,pickup_leg);
   perform set_config('request.jwt.claim.sub',courier::text,true);
   perform public.delivery_action(shop,branch_a,gen_random_uuid(),'start',jsonb_build_object('id',pickup_leg,'revision',0,'status','scheduled'));
   if public.confirm_packages(shop,branch_a,pickup_leg,1,gen_random_uuid(),handoff,1)<>'confirmed' then raise exception 'Retiro de prueba';end if;
   perform set_config('request.jwt.claim.sub',owner_id::text,true);
   perform public.custody_write(shop,branch_a,gen_random_uuid(),'receive',jsonb_build_object('leg',pickup_leg,'revision',(select (item->>'revision')::int from jsonb_array_elements(public.custody_read(shop,branch_a,'queue')->'rows') item where item->>'id'=pickup_leg::text),'visit_revision',2,'count',1));
  end;
  update public.orders set status='washing' where id=order_a;
  update public.orders set status='ready' where id=order_a;
  perform public.delivery_action(shop,branch_b,gen_random_uuid(),'create',jsonb_build_object('order',order_b,'customer',customer,'mode','dropoff','legs',jsonb_build_array(jsonb_build_object('contact','Cliente sintético','address','Calle sintética 1','phone','8095550111','day',current_date+2,'start','09:00','end','10:00','courier',null))));
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  foreign_shop:=public.create_laundry('Empresa independiente','DOP');
  set local role authenticated;
  if exists(select 1 from public.branches where laundry_id=shop) then raise exception 'Sucursal de otra empresa visible'; end if;
  perform set_config('request.jwt.claim.sub',manager_a::text,true);
  if (select count(*) from public.orders where laundry_id=shop)<>1 or (select count(*) from public.expenses where laundry_id=shop)<>1
    or (select count(*) from public.deliveries where laundry_id=shop)<>2 then raise exception 'Alcance A incorrecto'; end if;
  update public.orders set status='washing' where id=order_b;
  if found then raise exception 'Actualización fuera de alcance'; end if;
  begin
    delete from public.expenses where laundry_id=shop and branch_id=branch_b;
    raise exception 'El borrado directo de gastos está disponible';
  exception when insufficient_privilege then null; end;
  begin
    perform public.expense_read(shop,branch_b,'list','{}');
    raise exception 'Gasto fuera de alcance';
  exception when insufficient_privilege then null; end;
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
  if not exists(select from public.orders where id=order_a and paid_at is not null)
    or public.billing_overview(shop,branch_a)->>'enabled' is distinct from 'false' then
    raise exception 'El comercio sin facturación perdió el flujo anterior';
  end if;
  update public.orders set status='completed' where id=order_a;
  perform set_config('request.jwt.claim.sub',courier::text,true);
  if (select count(*) from public.deliveries where laundry_id=shop)<>1 or not exists(select 1 from public.deliveries where id=delivery_a)
    then raise exception 'Repartidor puede ver entregas ajenas'; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  reset role;
  if exists(select from public.payments where laundry_id=shop) then
    raise exception 'El cobro anterior creó un pago en el registro nuevo';
  end if;
  begin
    insert into nuvora_private.billing_enabled values(shop);
  perform public.cash_command(shop,'open',public.cash_command(shop,'save',null,
    jsonb_build_object('name','Caja de pruebas','branch',branch_b)),jsonb_build_object('request',gen_random_uuid(),'fund',10000));
    set local role authenticated;
    begin
      perform public.record_payment(shop,order_b,'cash');
      raise exception 'El RPC antiguo registró un cobro';
    exception when raise_exception then
      if sqlerrm<>'Utiliza Facturación para registrar el cobro' then raise; end if;
    end;
    begin
      perform public.record_reviewed_payment(shop,order_b,'cash',0);
      raise exception 'El RPC antiguo con revisión registró un cobro';
    exception when raise_exception then
      if sqlerrm<>'Utiliza Facturación para registrar el cobro' then raise; end if;
    end;
    context:=jsonb_build_object('order',order_b,'revision',0,'condition','cash');
    invoice_key:=(public.internal_billing(shop,branch_b,'draft',context)#>>'{}')::uuid;
    context:=context||jsonb_build_object('invoice',invoice_key);
    quote:=public.internal_billing(shop,branch_b,'draft_review',context);
    perform public.internal_billing(shop,branch_b,'issue',context||jsonb_build_object('review',quote->>'review'));
    context:=context||jsonb_build_object('balance','10','expected_revision',0,'mode','full','key',gen_random_uuid(),
      'methods','[{"method":"cash","amount":"10"}]'::jsonb);
    receipt:=public.internal_billing(shop,branch_b,'collect',context);
    context:=context||jsonb_build_object('payment',receipt->>'id','key',gen_random_uuid());

    foreach actor_id in array array[outsider,manager_a,cashier,operator,courier] loop
      perform set_config('request.jwt.claim.sub',actor_id::text,true);
      foreach command in array array['sales_history','receipt','collect'] loop
        begin
          perform public.internal_billing(shop,branch_b,command,context);
          raise exception 'Permitió % fuera del alcance del usuario %',command,actor_id;
        exception when insufficient_privilege then null; end;
      end loop;
      begin
        perform public.billing_overview(shop,branch_b);
        raise exception 'El reporte mostró una sucursal fuera de alcance';
      exception when insufficient_privilege then null; end;
      if actor_id in (outsider,operator,courier) then
        begin
          perform public.billing_overview(shop);
          raise exception 'El usuario pudo consultar el reporte general';
        exception when insufficient_privilege then null; end;
      elsif public.billing_overview(shop)->'rows' is distinct from '[]'::jsonb then
        raise exception 'El reporte general incluyó una sucursal sin acceso';
      end if;
      if actor_id=outsider then
        if has_table_privilege('authenticated','public.invoices','select') then
          if exists(select from public.invoices where id=invoice_key) then raise exception 'Otra lavandería puede leer facturas'; end if;
        end if;
        if has_table_privilege('authenticated','public.payments','select') then
          if exists(select from public.payments where id=(receipt->>'id')::uuid) then raise exception 'Otra lavandería puede leer pagos'; end if;
        end if;
        if has_schema_privilege('authenticated','nuvora_private','usage') and
          has_table_privilege('authenticated','nuvora_private.collection_candidates','select') then
          raise exception 'La vista de cobros permite acceso directo';
        end if;
        begin
          update public.payments set paid_at=now() where id=(receipt->>'id')::uuid;
          if found then raise exception 'Otra lavandería puede editar cobros'; end if;
        exception when insufficient_privilege then null; end;
      end if;
    end loop;

    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    order_cashier:=public.create_branch_order(shop,branch_a,customer,now()+interval '1 day','normal','',
      jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    context:=jsonb_build_object('order',order_cashier,'revision',0,'condition','cash');
    invoice_key:=(public.internal_billing(shop,branch_a,'draft',context)#>>'{}')::uuid;
    context:=context||jsonb_build_object('invoice',invoice_key,'payment',receipt->>'id');
    perform set_config('request.jwt.claim.sub',cashier::text,true);
    foreach command in array array['draft_update_terms','credit_batch','void_payment','refund_item','draft_discount'] loop
      begin
        perform public.internal_billing(shop,branch_a,command,context||'{"condition":"credit","due":"2099-01-01"}');
        raise exception 'El cajero pudo ejecutar %',command;
      exception when insufficient_privilege then null; end;
    end loop;
    reset role;
    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    update public.memberships set active=false where laundry_id=shop and user_id=manager_b;
    set local role authenticated;
    perform set_config('request.jwt.claim.sub',manager_b::text,true);
    begin
      perform public.internal_billing(shop,branch_b,'collect',context);
      raise exception 'El usuario inactivo pudo cobrar';
    exception when insufficient_privilege then null; end;
    reset role;
    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    update public.memberships set active=true where laundry_id=shop and user_id=manager_b;
    delete from public.membership_branches where laundry_id=shop and user_id=manager_b and branch_id=branch_b;
    set local role authenticated;
    perform set_config('request.jwt.claim.sub',manager_b::text,true);
    begin
      perform public.internal_billing(shop,branch_b,'sales_history','{}');
      raise exception 'El usuario revocado pudo consultar cobros';
    exception when insufficient_privilege then null; end;
    raise exception using errcode='NV099',message='Restaurar datos de la prueba operativa';
  exception when sqlstate 'NV099' then null;
  end;
  set local role authenticated;
  update public.orders set status='cancelled' where id=order_b;
  perform public.delivery_action(shop,branch_b,gen_random_uuid(),'cancel',jsonb_build_object('id',(select id from public.deliveries where order_id=order_b),'revision',0,'status','scheduled','reason','Cambio solicitado'));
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
