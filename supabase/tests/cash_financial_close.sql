begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); cashier_id uuid:=gen_random_uuid();
  shop uuid; branch uuid; customer uuid; service uuid; ord uuid; box uuid; turn uuid; spare uuid; spare_turn uuid;
  payment uuid; item uuid; refund uuid; manual uuid; request uuid:=gen_random_uuid(); blocked uuid:=gen_random_uuid();
  refused uuid:=gen_random_uuid(); refund_payload jsonb; collection jsonb; manual_payload jsonb; view jsonb;
  correction uuid:=gen_random_uuid(); charge_to_void uuid;
begin
  insert into auth.users(id,email) values(owner_id,'cash-close-owner@example.invalid'),(manager_id,'cash-close-manager@example.invalid'),
    (cashier_id,'cash-close-cashier@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Refuerzo financiero de caja','DOP');
  select id into strict branch from public.branches where laundry_id=shop and is_main;
  insert into public.customers(laundry_id,name) values(shop,'Cliente de devoluciones') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado de prueba','pieza',100) returning id into service;
  ord:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  set local role authenticated;
  begin
    perform public.record_reviewed_payment(shop,ord,'cash',0);
    raise exception 'La creación de lavandería dejó abierta la ruta anterior';
  exception when raise_exception then if sqlerrm<>'Utiliza Facturación para registrar el cobro' then raise; end if; end;
  reset role;
  insert into nuvora_private.billing_enabled(laundry_id) values(shop);
  if not nuvora_private.cash_ledger_active(shop) then raise exception 'Facturación se habilitó sin Caja'; end if;
  collection:=jsonb_build_object('order',ord,'balance',100,'expected_revision',0,'mode','partial','key',gen_random_uuid(),
    'methods','[{"method":"debit","amount":40}]'::jsonb);
  set local role authenticated;
  begin
    perform public.internal_billing(shop,branch,'collect',collection);
    raise exception 'Cobro autorizado sin turno';
  exception when sqlstate 'NV005' then if sqlerrm not like 'Abre o selecciona%' then raise; end if; end;
  reset role;
  if exists(select from public.payments where order_id=ord) then raise exception 'Se conservó un cobro rechazado'; end if;
  delete from nuvora_private.cash_ledger_enabled where laundry_id=shop;
  set local role authenticated;
  begin
    perform public.internal_billing(shop,branch,'collect',collection);
    raise exception 'Facturación cobró durante una reconciliación pendiente';
  exception when sqlstate 'NV005' then if sqlerrm not like 'Caja requiere reconciliación%' then raise; end if; end;
  reset role;
  insert into nuvora_private.cash_ledger_enabled(laundry_id) values(shop);

  insert into public.memberships(laundry_id,user_id,role,staff_name)
    values(shop,manager_id,'manager','Gerente de prueba'),(shop,cashier_id,'cashier','Cajero de prueba');
  insert into public.membership_branches values(shop,manager_id,branch),(shop,cashier_id,branch) on conflict do nothing;
  box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja de devoluciones','branch',branch));
  spare:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja secundaria','branch',branch));
  perform public.cash_command(shop,'assign',spare,jsonb_build_object('revision',0,'users',array[cashier_id]));
  turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund',5));
  spare_turn:=public.cash_command(shop,'open',spare,jsonb_build_object('request',gen_random_uuid(),'fund',3,'responsible',cashier_id));
  set local role authenticated;
  begin
    perform public.internal_billing(shop,branch,'collect',collection);
    raise exception 'Se seleccionó una caja implícita entre dos turnos';
  exception when sqlstate 'NV005' then if sqlerrm not like 'Selecciona la caja%' then raise; end if; end;
  payment:=(public.internal_billing(shop,branch,'collect',collection||jsonb_build_object('cash_shift',turn))->>'id')::uuid;
  reset role;
  select id into strict item from public.payment_items where payment_id=payment;
  refund_payload:=jsonb_build_object('payment',payment,'line',item,'amount','8.00','reason','Devolución revisada',
    'reference','PRUEBA-FONDOS','cash_shift',turn,'key',refused,'refund_method','cash');
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  set local role authenticated;
  begin
    perform public.internal_billing(shop,branch,'refund_item',refund_payload);
    raise exception 'Devolución mayor al efectivo aceptada';
  exception when sqlstate 'NV005' then if sqlerrm<>'La devolución supera el efectivo disponible del turno' then raise; end if; end;
  if public.resolve_cash_request(shop,'correction',refused,false)->>'status'<>'unknown' then
    raise exception 'Un rollback local se presentó como un resultado definitivo'; end if;
  reset role;
  if exists(select from public.refunds where payment_id=payment)
    or exists(select from public.cash_movements where payment_id=payment and direction=-1)
    or exists(select from public.billing_events where laundry_id=shop and action='payment_refunded') then
    raise exception 'El error dejó efectos financieros'; end if;

  refund_payload:=refund_payload||jsonb_build_object('key',request,'refund_method','transfer');
  manual_payload:=jsonb_build_object('key',correction,'kind','manual_in','amount','11','reason','Entrada confirmada');
  set local role authenticated;
  refund:=(public.internal_billing(shop,branch,'refund_item',refund_payload)#>>'{}')::uuid;
  if public.internal_billing(shop,branch,'refund_item',refund_payload) is distinct from to_jsonb(refund) then raise exception 'Reintento financiero inconsistente'; end if;
  manual:=public.cash_manual_movement(shop,branch,turn,manual_payload);
  if public.cash_manual_movement(shop,branch,turn,manual_payload) is distinct from manual then raise exception 'Movimiento duplicado'; end if;
  begin
    perform public.cash_manual_movement(shop,branch,turn,manual_payload||'{"amount":"12"}');
    raise exception 'Se cambió un movimiento confirmado';
  exception when sqlstate 'NV003' then null; end;
  view:=public.cash_movements_read(shop,branch,jsonb_build_object('shift',spare_turn,'summary_shift',turn));
  if view#>>'{summary,id}' is distinct from turn::text or (view#>>'{summary,expected}')::numeric is distinct from 16::numeric
    or (view#>>'{summary,electronic_refunds}')::numeric<>8 or jsonb_array_length(view->'rows')<>0 then
    raise exception 'Los filtros históricos afectaron el saldo operativo: %',view; end if;
  if public.cash_movements_read(shop,branch,'{}')->'summary' is distinct from 'null'::jsonb then raise exception 'Saldo sin turno seleccionado'; end if;
  if (public.internal_billing(shop,branch,'refund_document',jsonb_build_object('id',refund))->>'method') is distinct from
    'Transferencia' then raise exception 'Método incorrecto en comprobante'; end if;
  reset role;
  if (select count(*) from public.cash_movements where refund_id=refund and not physical_cash and method_code='transfer')<>1
    or (select count(*) from public.billing_events where entity_id=refund and action='payment_refunded')<>1 then
    raise exception 'La devolución electrónica alteró el efectivo o duplicó auditoría'; end if;

  delete from public.membership_branches where (laundry_id,branch_id,user_id)=(shop,branch,manager_id);
  set local role authenticated;
  if public.resolve_cash_request(shop,'movement',correction,false) is distinct from '{"status":"confirmed"}'::jsonb
    or public.resolve_cash_request(shop,'correction',request,true) is distinct from '{"status":"confirmed"}'::jsonb
    or public.cash_movements_read(shop,null,jsonb_build_object('request',correction)) is distinct from '{"status":"confirmed"}'::jsonb then
    raise exception 'El comprobante propio perdió alcance o filtró datos'; end if;
  if public.resolve_cash_request(shop,'movement',blocked,false)->>'status'<>'unknown'
    or public.resolve_cash_request(shop,'movement',blocked,true)->>'status'<>'rejected' then raise exception 'Cierre incorrecto'; end if;
  if public.resolve_cash_request(shop,'correction',refused,true)->>'status'<>'rejected' then raise exception 'No se cerró la devolución anterior'; end if;
  reset role;
  insert into public.membership_branches values(shop,manager_id,branch);
  set local role authenticated;
  begin
    perform public.cash_manual_movement(shop,branch,turn,manual_payload||jsonb_build_object('key',blocked));
    raise exception 'Una solicitud cerrada registró dinero';
  exception when sqlstate 'NV003' then null; end;
  begin
    perform public.internal_billing(shop,branch,'refund_item',refund_payload||jsonb_build_object('key',refused));
    raise exception 'Una devolución cerrada registró dinero';
  exception when sqlstate 'NV003' then null; end;
  reset role;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  if public.resolve_cash_request(shop,'movement',correction,false)->>'status'<>'unknown' then
    raise exception 'Otro usuario pudo consultar una solicitud privada'; end if;
  charge_to_void:=(public.internal_billing(shop,branch,'collect',collection||jsonb_build_object('balance',68,'key',gen_random_uuid(),
    'cash_shift',turn,'methods','[{"method":"cash","amount":8}]'::jsonb))->>'id')::uuid;
  request:=gen_random_uuid();
  if public.internal_billing(shop,branch,'void_payment',jsonb_build_object('payment',charge_to_void,'key',request,'reason','Cobro que no ocurrió'))<>'true'::jsonb
    or public.resolve_cash_request(shop,'correction',request,true)->>'status'<>'confirmed' then raise exception 'Anulación irrecuperable'; end if;
  if (select count(*) from public.cash_movements where payment_id=charge_to_void and kind='void')<>1 then
    raise exception 'Anulación administrativa sin compensación'; end if;
  begin
    update public.cash_movements set reason='Alterado' where id=manual;
    raise exception 'El movimiento se pudo reescribir';
  exception when raise_exception then if sqlerrm not like 'Los movimientos confirmados%' then raise; end if; end;
end $$;
rollback;
