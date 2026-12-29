begin;
set local time zone 'America/Santo_Domingo';
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); courier_id uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
  shop uuid; main_seat uuid; second_seat uuid; customer uuid; service uuid; ticket uuid;
  first_page jsonb; second_page jsonb; result jsonb; n integer;
begin
  insert into auth.users(id,email,email_confirmed_at) values(owner_id,'pages-owner@example.invalid',now()),(manager_id,'pages-manager@example.invalid',now()),(courier_id,'pages-courier@example.invalid',now()),(outsider,'pages-outsider@example.invalid',now());
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  set local role authenticated;
  shop:=public.create_laundry('Agenda sintética','DOP');
  reset role;
  insert into nuvora_private.billing_enabled(laundry_id) values(shop) on conflict do nothing;
  select id into main_seat from public.branches where laundry_id=shop and is_main;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claims','{"aal":"aal2","amr":[{"method":"totp"}]}',true);
  set local role authenticated;
  perform public.assign_staff(shop,manager_id,'manager');
  second_seat:=public.open_branch(shop,'Segunda sede',null,null,null,manager_id);
  perform public.assign_staff_branches(shop,manager_id,array[second_seat]);
  perform public.assign_staff(shop,courier_id,'courier');
  perform public.assign_staff_branches(shop,courier_id,array[main_seat]);
  customer:=public.customer_change(shop,main_seat,null,null,'create','{"name":"María García","phone":"8095550123","document_type":"cedula"}',false);
  service:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado','price','25',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='kg')));
  perform public.delivery_commerce(shop,main_seat,'coverage','{}',0);
  perform public.delivery_commerce(shop,main_seat,'services','{}',0);
  perform public.delivery_commerce(shop,main_seat,'selectors','{}',0);
  perform public.delivery_commerce(shop,main_seat,'changes','{}',0);
  perform public.delivery_commerce(shop,main_seat,'costs','{}',0);
  reset role;

  declare k uuid; r uuid; zone_req jsonb; rate_req jsonb; original jsonb; payroll uuid; rogue uuid; service_order uuid; auth_check jsonb; before_amount numeric; drawer uuid;payment jsonb;line uuid;reversal uuid; draft uuid; charged uuid; args jsonb; offer jsonb;rid uuid:=gen_random_uuid();
  begin
    k:=nuvora_private.delivery_definition(shop,main_seat,'zone','{"code":"Z1","name":"Primera","priority":1,"sectors":"Los Pinos","active":true}');
    r:=nuvora_private.delivery_definition(shop,main_seat,'rate',jsonb_build_object('zone',k,'mode','both','active',true,'amount',150,'authorized',true,'service',service,'start',current_date));
    zone_req:=jsonb_build_object('code','Z2','name','Secundaria','sectors','Los Arcos','priority',2,'active',true,'km_from',1,'km_to',4);
    perform public.delivery_commerce(shop,main_seat,'zone',zone_req);
    begin
     perform public.delivery_commerce(shop,main_seat,'zone',zone_req||'{"code":"Z3","km_from":3}');
     raise exception 'Rango duplicado aceptado';
    exception when raise_exception then if sqlerrm='Rango duplicado aceptado' then raise;end if;end;
    rate_req:=jsonb_build_object('zone',k,'mode','both','active',true,'amount',155,'authorized',true,'service',service,'start',current_date);
    begin
     perform public.delivery_commerce(shop,main_seat,'rate',rate_req);
     raise exception 'Tarifas superpuestas';
    exception when raise_exception then if sqlerrm='Tarifas superpuestas' then raise;end if;end;
    perform public.delivery_commerce(shop,main_seat,'rate',rate_req||jsonb_build_object('mode','pickup','amount',0,'reason','Cortesía autorizada'));
    perform public.delivery_commerce(shop,main_seat,'rate',rate_req||jsonb_build_object('mode','dropoff','start',current_date+4));
    perform public.delivery_commerce(shop,main_seat,'rate',rate_req||jsonb_build_object('mode','dropoff','start',current_date-6,'end',current_date-1));
    if jsonb_array_length(public.delivery_commerce(shop,main_seat,'coverage','{"period":"future"}')->'items')<>1 then raise exception 'Filtro futuro'; end if;
    if jsonb_array_length(public.delivery_commerce(shop,main_seat,'coverage','{"period":"expired"}')->'items')<>1 then raise exception 'Filtro vencido'; end if;
    set local role authenticated;
    foreach rogue in array array[manager_id,courier_id,outsider] loop
      perform set_config('request.jwt.claim.sub',rogue::text,true);
      begin perform public.delivery_commerce(shop,main_seat,'coverage');raise exception 'Acceso indebido';
      exception when insufficient_privilege then null;end;
      begin perform public.delivery_commerce(shop,main_seat,'rate',rate_req);raise exception 'Escritura indebida';
      exception when insufficient_privilege then null;end;
    end loop;
    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    reset role;
    ticket:=public.create_branch_order(shop,main_seat,customer,now()+interval '2 days','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    args:=jsonb_build_object('order',ticket,'customer',customer,'mode','both','zone',k,'legs',jsonb_build_array(
       jsonb_build_object('contact','María','address','Calle Principal 1','phone','8095550123','day',current_date+1,'start','08:00','end','09:00'),
       jsonb_build_object('contact','María','address','Calle Principal 1','phone','8095550123','day',current_date+1,'start','10:00','end','11:00')));
    offer:=nuvora_private.delivery_offer(shop,main_seat,args);
    original:=offer;
    if (nuvora_private.delivery_offer(shop,main_seat,jsonb_set(args,'{legs,1,day}',to_jsonb(current_date+2)))->>'confirmation') is not distinct from (offer->>'confirmation') then
      raise exception 'Fecha de entrega sin proteger';
    end if;
    perform public.delivery_commerce(shop,main_seat,'rate',rate_req||jsonb_build_object('id',r,'revision',0,'amount',160));
    begin
      perform public.delivery_action(shop,main_seat,rid,'create',args||jsonb_build_object('confirmation',offer->>'confirmation'));
      raise exception 'Aceptó la cotización anterior';
    exception when sqlstate 'P4095' then null;end;
    perform public.delivery_commerce(shop,main_seat,'rate',rate_req||jsonb_build_object('id',r,'revision',1,'amount',150));
    offer:=nuvora_private.delivery_offer(shop,main_seat,args);
    if original->>'confirmation'=offer->>'confirmation' then raise exception 'Revisión sin cambiar';end if;
    begin
      perform public.delivery_action(shop,main_seat,rid,'create',args||jsonb_build_object('confirmation',offer->>'confirmation','amount',1));
      raise exception 'Aceptó el precio del navegador';
    exception when invalid_parameter_value then null;end;
    charged:=public.delivery_action(shop,main_seat,rid,'create',args||jsonb_build_object('confirmation',offer->>'confirmation'));
    if (public.delivery_view(shop,main_seat,'board','{}',0)->'rows'->0->>'amount')::numeric is distinct from 150 then raise exception 'Sin precio de tarjeta';end if;
    if charged is distinct from public.delivery_action(shop,main_seat,rid,'create',args||jsonb_build_object('confirmation',offer->>'confirmation')) then raise exception 'Reintento incorrecto';end if;
    if (select count(*) from nuvora_private.delivery_charges where order_id=ticket)<>1
      or exists(select from public.payments where order_id=ticket) then raise exception 'Efecto duplicado';end if;
    perform public.delivery_commerce(shop,main_seat,'rate',rate_req||jsonb_build_object('id',r,'revision',2,'amount',250));
    select id into strict payroll from public.expense_categories where laundry_id=shop and legacy_code='servicios';
    payroll:=(public.expense_command(shop,main_seat,'create',jsonb_build_object('category_id',payroll,'concept','Prueba de combustible','amount','75.00','spent_on',current_date-1,'due_on',current_date,'key',gen_random_uuid()))#>>'{}')::uuid;
    perform public.delivery_commerce(shop,main_seat,'link_cost',jsonb_build_object('id',payroll,'active',true));
    perform public.delivery_commerce(shop,main_seat,'link_cost',jsonb_build_object('id',payroll,'active',true));
    if jsonb_array_length(public.delivery_commerce(shop,main_seat,'costs','{"linked":true}'))<>1 then raise exception 'Gasto duplicado'; end if;
    if (select amount from public.expenses where id=payroll)<>75 then raise exception 'Importe afectado';end if;
    drawer:=public.cash_command(shop,'save',null,jsonb_build_object('branch',main_seat,'name','Caja de prueba operativa'));
    perform public.cash_command(shop,'open',drawer,jsonb_build_object('request',gen_random_uuid(),'fund','0'));
    perform nuvora_private.collect_order(shop,ticket,null,'[{"method":"cash","amount":10}]',25,gen_random_uuid());
    -- El cambio de precio posterior no modifica lo contratado.
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'schedule',jsonb_build_object(
      'id',charged,'revision',0,'status','scheduled','day',current_date+1,'start','07:00','end','08:00'));
    if (select amount from nuvora_private.delivery_charges where order_id=ticket)<>150 then raise exception 'Recotización indebida';end if;
    draft:=nuvora_private.prepare_invoice(shop,ticket,0,'cash',null);
    perform nuvora_private.reprice_draft(draft);
    if jsonb_typeof(nuvora_private.delivery_financial(shop,main_seat,array[(select run_id from public.deliveries where id=charged)]))<>'object' then raise exception 'Cargo ausente';end if;
    if (select total from public.invoices where id=draft)<>175 then raise exception 'Total'; end if;
    perform nuvora_private.issue_invoice(shop,ticket,draft);
    if nuvora_private.billing_applied(draft)<>10 then raise exception 'Anticipo perdido';end if;
    begin
     perform public.delivery_action(shop,main_seat,gen_random_uuid(),'cancel',jsonb_build_object('id',charged,'revision',1,'status','scheduled','reason','Prueba de cancelación emitida'));
     raise exception 'Cancelación retroactiva aceptada';
    exception when sqlstate 'P4094' then null;end;
    payment:=nuvora_private.collect_order(shop,ticket,draft,'[{"method":"cash","amount":45}]',165,gen_random_uuid());
    if nuvora_private.billing_applied(draft)<>55 then raise exception 'Abono incorrecto';end if;
    perform nuvora_private.void_collection(shop,(payment->>'id')::uuid,'Reversión sintética de prueba');
    if nuvora_private.billing_applied(draft)<>10 then raise exception 'Corrección alteró el anticipo';end if;
    perform nuvora_private.collect_order(shop,ticket,draft,'[{"method":"cash","amount":165}]',165,gen_random_uuid());
    if nuvora_private.billing_applied(draft)<>175 then raise exception 'Cobro duplicado';end if;
    select id into strict line from public.invoice_items where invoice_id=draft and delivery_run_id is not null;
    if (public.delivery_commerce(shop,main_seat,'statement','{}',0)->'totals'->>'invoiced')::numeric is distinct from 150 then raise exception 'Reporte antes del crédito';end if;
    reversal:=nuvora_private.credit_line(shop,draft,line,'27','Corrección de Delivery controlada',gen_random_uuid());
    if nuvora_private.invoice_credits(draft)<>27 then raise exception 'Crédito incorrecto';end if;
    if (select count(*) from public.invoice_items where invoice_id=draft and delivery_run_id is not null)<>1 then raise exception 'Doble trayecto cobrado';end if;
    if (public.delivery_commerce(shop,main_seat,'statement','{}',0)->'totals'->>'credited')::numeric is distinct from 27 then raise exception 'Crédito omitido del resumen';end if;
    if (select amount from nuvora_private.delivery_charges where order_id=ticket)<>150 then raise exception 'Precio histórico alterado';end if;
    if (nuvora_private.delivery_financial(shop,main_seat,array[(select run_id from public.deliveries where id=charged)])->(select run_id::text from public.deliveries where id=charged)->>'invoiced')::numeric is distinct from 150 then raise exception 'Factura no registrada';end if;
    perform public.delivery_commerce(shop,main_seat,'rate',rate_req||jsonb_build_object('mode','pickup','id',(select id from nuvora_private.delivery_rates where zone_id=k and mode='pickup'),'revision',0,'amount',0,'reason','Bonificación vigente','active',false));
  end;
end $$;
rollback;
