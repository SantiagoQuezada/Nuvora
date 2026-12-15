begin;
do $$
declare owner_id uuid:=gen_random_uuid(); cashier_id uuid:=gen_random_uuid(); stranger uuid:=gen_random_uuid();
  shop uuid; branch uuid; remote_branch uuid; foreign_shop uuid; foreign_branch uuid; customer uuid; service uuid;
  historical_order uuid; historical_payment uuid; order_a uuid; order_b uuid; order_c uuid; order_zero uuid; funds_invoice uuid;
  inv_a uuid; inv_b uuid; inv_c uuid; inv_zero uuid; box uuid; usd_box uuid; away_box uuid; foreign_box uuid;
  turn uuid; usd_turn uuid; away_turn uuid; foreign_turn uuid; key uuid:=gen_random_uuid(); payload jsonb; receipt jsonb; quote jsonb;
  refund_payload jsonb; pid uuid; advance_id uuid; refund_id uuid; manual_id uuid; withdrawal uuid; cnt integer;
  ord uuid; line uuid; packed jsonb; response jsonb; expected numeric;
begin
  insert into auth.users(id,email) values(owner_id,'cash-ledger-owner@example.invalid'),(cashier_id,'cash-ledger-cashier@example.invalid'),
    (stranger,'cash-ledger-other@example.invalid');
  perform set_config('request.jwt.claim.sub',stranger::text,true);
  foreign_shop:=public.create_laundry('Caja externa','DOP');
  select id into foreign_branch from public.branches where laundry_id=foreign_shop and is_main;
  foreign_box:=public.cash_command(foreign_shop,'save',null,jsonb_build_object('name','Caja externa','branch',foreign_branch));
  foreign_turn:=public.cash_command(foreign_shop,'open',foreign_box,jsonb_build_object('request',gen_random_uuid(),'fund',0));
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Movimientos de caja','DOP');
  -- Modela una lavandería anterior a la integración de Caja.
  delete from nuvora_private.cash_ledger_enabled where laundry_id=shop;
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Otra sede') returning id into remote_branch;
  insert into public.memberships(laundry_id,user_id,role,staff_name) values(shop,cashier_id,'cashier','Cajero de prueba');
  insert into public.membership_branches values(shop,cashier_id,branch),(shop,cashier_id,remote_branch) on conflict do nothing;

  insert into public.customers(laundry_id,name) values(shop,'Cliente de movimientos') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado de prueba','pieza',100) returning id into service;
  packed:=jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1));
  historical_order:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',packed);
  order_a:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',packed);
  order_b:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',packed);
  order_c:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',packed);
  order_zero:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',packed);
  receipt:=nuvora_private.collect_order(shop,historical_order,null,'[{"method":"cash","amount":20}]'::jsonb,100,gen_random_uuid());
  historical_payment:=(receipt->>'id')::uuid;
  set constraints cash_payment_reconciled immediate;
  set constraints cash_payment_reconciled deferred;
  insert into nuvora_private.billing_enabled values(shop);
  insert into nuvora_private.cash_ledger_enabled(laundry_id) values(shop);

  foreach ord in array array[order_a,order_b,order_zero] loop
    quote:=jsonb_build_object('order',ord,'revision',0,'condition','cash');
    line:=(public.internal_billing(shop,branch,'draft',quote)#>>'{}')::uuid;
    quote:=quote||jsonb_build_object('invoice',line);
    if ord=order_zero then
      perform public.internal_billing(shop,branch,'draft_discount',quote||'{"kind":"percent","value":"100","reason":"Cortesía autorizada"}');
      inv_zero:=line;
    elsif ord=order_a then inv_a:=line;
    else inv_b:=line;
    end if;
    response:=public.internal_billing(shop,branch,'draft_review',quote);
    perform public.internal_billing(shop,branch,'issue',quote||jsonb_build_object('review',response->>'review'));
  end loop;
  if exists(select 1 from public.cash_movements where laundry_id=shop) or (select total from public.invoices where id=inv_zero)<>0 then
    raise exception 'La emisión o el histórico generó un movimiento ficticio'; end if;

  begin
    perform public.record_reviewed_payment(shop,order_c,'cash',0);
    raise exception 'Se aceptó un cobro por la ruta anterior';
  exception when raise_exception then if sqlerrm<>'Utiliza Facturación para registrar el cobro' then raise; end if; end;

  payload:=jsonb_build_object('order',order_a,'invoice',inv_a,'balance',100,'expected_revision',0,'mode','partial','key',key,
    'methods','[{"method":"cash","amount":20},{"method":"debit","amount":10}]'::jsonb);
  begin
    perform public.internal_billing(shop,branch,'collect',payload);
    raise exception 'Cobro sin turno aceptado';
  exception when sqlstate 'NV005' then
    if sqlerrm<>'Abre o selecciona un turno de caja autorizado en esta sucursal y moneda' then raise; end if;
  end;
  if exists(select 1 from public.payments where laundry_id=shop and idempotency_key=key)
    or exists(select 1 from public.payment_allocations where invoice_id=inv_a) then raise exception 'Falló rollback de cobro'; end if;

  box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja local','branch',branch));
  away_box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja secundaria','branch',remote_branch));
  perform public.cash_command(shop,'assign',away_box,jsonb_build_object('revision',0,'users',array[cashier_id]));
  away_turn:=public.cash_command(shop,'open',away_box,jsonb_build_object('request',gen_random_uuid(),'fund','0','responsible',cashier_id));
  turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund','50'));
  foreach line in array array[away_turn,foreign_turn] loop
    begin
      perform public.internal_billing(shop,branch,'collect',payload||jsonb_build_object('cash_shift',line));
      raise exception 'Cruce de caja aceptado';
    exception when sqlstate 'NV005' then
      if sqlerrm<>'Abre o selecciona un turno de caja autorizado en esta sucursal y moneda' then raise; end if;
    end;
  end loop;
  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  begin
    perform public.internal_billing(shop,branch,'collect',payload||jsonb_build_object('cash_shift',turn));
    raise exception 'Cajero utilizó un turno ajeno';
  exception when sqlstate 'NV005' then
    if sqlerrm not like 'Abre o selecciona%' then raise; end if;
  end;
  begin
    perform public.cash_manual_movement(shop,branch,turn,jsonb_build_object('key',gen_random_uuid(),'kind','manual_in','amount','2','reason','No autorizado'));
    raise exception 'Cajero autorizó movimiento manual';
  exception when insufficient_privilege then if sqlerrm<>'insufficient_privilege' then raise; end if; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.set_staff_active(shop,cashier_id,false);
  begin
    perform public.cash_manual_movement(shop,remote_branch,away_turn,jsonb_build_object('key',gen_random_uuid(),'kind','manual_in','amount','2','reason','Sin responsable'));
    raise exception 'Se operó un turno que requiere supervisión';
  exception when sqlstate 'NV005' then if sqlerrm not like 'Abre o selecciona%' then raise; end if; end;
  perform public.set_staff_active(shop,cashier_id,true);
  perform public.cash_command(shop,'finish',away_turn,'{"reason":"Prueba previa a los movimientos"}');
  update public.laundries set currency='USD' where id=shop;
  usd_box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja USD','branch',branch));
  perform public.cash_command(shop,'assign',usd_box,jsonb_build_object('revision',0,'users',array[cashier_id]));
  usd_turn:=public.cash_command(shop,'open',usd_box,jsonb_build_object('request',gen_random_uuid(),'fund','30','responsible',cashier_id));
  update public.laundries set currency='DOP' where id=shop;
  foreach line in array array[away_turn,usd_turn] loop
    begin
      perform public.internal_billing(shop,branch,'collect',payload||jsonb_build_object('cash_shift',line));
      raise exception 'Se usó un turno finalizado o de otra moneda';
    exception when sqlstate 'NV005' then if sqlerrm not like 'Abre o selecciona%' then raise; end if; end;
  end loop;

  payload:=payload||jsonb_build_object('cash_shift',turn);
  receipt:=public.internal_billing(shop,branch,'collect',payload);
  pid:=(receipt->>'id')::uuid;
  if public.internal_billing(shop,branch,'collect',payload) is distinct from receipt
    or receipt->>'cash_register' is distinct from 'Caja local'
    or (select count(*) from public.cash_movements where payment_id=pid)<>2 then raise exception 'Cobro mixto o reintento incorrecto'; end if;
  response:=public.internal_billing(shop,branch,'collection_status',jsonb_build_object('key',key));
  if response#>>'{receipt,id}' is distinct from pid::text then raise exception 'Recuperación incorrecta'; end if;

  receipt:=public.internal_billing(shop,branch,'collect',jsonb_build_object('order',order_c,'balance',100,'expected_revision',0,
    'mode','partial','key',gen_random_uuid(),'methods','[{"method":"cash","amount":15}]'::jsonb));
  advance_id:=(receipt->>'id')::uuid;
  select i.id into strict line from public.payment_items i where i.payment_id=advance_id;
  refund_payload:=jsonb_build_object('payment',advance_id,'line',line,'amount',3,'reason','Devolución parcial',
    'reference','REF-LOCAL','key',gen_random_uuid(),'refund_method','cash','cash_shift',turn);
  refund_id:=(public.internal_billing(shop,branch,'refund_item',refund_payload)#>>'{}')::uuid;
  if (public.internal_billing(shop,branch,'refund_item',refund_payload)#>>'{}')::uuid is distinct from refund_id then
    raise exception 'Se duplicó una devolución'; end if;
  begin
    perform public.internal_billing(shop,branch,'refund_item',refund_payload||'{"refund_method":"transfer"}');
    raise exception 'Se cambió el medio de devolución confirmado';
  exception when sqlstate 'NV003' then if sqlerrm<>'La corrección ya se confirmó con otros datos' then raise; end if; end;
  begin
    perform public.internal_billing(shop,branch,'refund_item',refund_payload||jsonb_build_object('amount',13,'key',gen_random_uuid()));
    raise exception 'Se excedió la devolución autorizada';
  exception when raise_exception then if sqlerrm<>'La devolución supera los fondos disponibles' then raise; end if; end;

  select id into strict line from public.payment_items where payment_id=historical_payment;
  perform public.internal_billing(shop,branch,'refund_item',jsonb_build_object('payment',historical_payment,'line',line,
    'amount',20,'reason','Devuelve un pago anterior','reference','TRANSFER-HIST','key',gen_random_uuid(),'refund_method','transfer','cash_shift',turn));
  if exists(select 1 from public.cash_movements where payment_id=historical_payment and kind<>'refund') then
    raise exception 'El cobro histórico se asignó retroactivamente'; end if;
  response:=public.cash_movements_read(shop,branch,jsonb_build_object('shift',turn,'summary_shift',turn,'kind','refund','method','transfer'));
  if response#>>'{rows,0,historical_origin}' is distinct from 'true' then raise exception 'No se identificó el cobro anterior'; end if;

  select count(*) into cnt from public.cash_movements where laundry_id=shop;
  inv_c:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',order_c,'revision',0,'condition','cash'))#>>'{}')::uuid;
  quote:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',order_c,'invoice',inv_c));
  perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',order_c,'invoice',inv_c,'review',quote->>'review'));
  if nuvora_private.billing_applied(inv_c)<>12 or (select count(*) from public.cash_movements where laundry_id=shop)<>cnt then
    raise exception 'Se volvió a contabilizar el anticipo aplicado'; end if;
  select id into strict line from public.invoice_items where invoice_id=inv_a;
  perform public.internal_billing(shop,branch,'credit_line',jsonb_build_object('invoice',inv_a,'line',line,'amount',1,'reason','Crédito sin reembolso','key',gen_random_uuid()));
  if (select count(*) from public.cash_movements where laundry_id=shop)<>cnt then raise exception 'El crédito generó una salida'; end if;

  ord:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',packed);
  receipt:=public.internal_billing(shop,branch,'collect',jsonb_build_object('order',ord,'balance',100,'expected_revision',0,
    'mode','partial','key',gen_random_uuid(),'methods','[{"method":"transfer","amount":6,"reference":"REF-FONDOS"}]'::jsonb));
  select count(*) into cnt from public.cash_movements where laundry_id=shop;
  funds_invoice:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ord,'revision',0,'condition','cash'))#>>'{}')::uuid;
  quote:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ord,'invoice',funds_invoice));
  perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',ord,'invoice',funds_invoice,'review',quote->>'review'));
  select id into strict line from public.invoice_items where invoice_id=funds_invoice;
  perform public.internal_billing(shop,branch,'credit_line',jsonb_build_object('invoice',funds_invoice,'line',line,'amount',100,'reason','Libera fondos ya cobrados','key',gen_random_uuid()));
  payload:=jsonb_build_object('customer',customer,'currency','DOP','payment',receipt->>'id','available','6.00',
    'key',gen_random_uuid(),'targets',jsonb_build_array(jsonb_build_object('invoice',inv_b,'balance',100,'amount',6)));
  response:=public.internal_billing(shop,branch,'apply_funds',payload);
  if public.internal_billing(shop,branch,'apply_funds',payload) is distinct from response
    or (select count(*) from public.cash_movements where laundry_id=shop)<>cnt then raise exception 'Aplicar fondos duplicó la entrada'; end if;

  payload:=jsonb_build_object('key',gen_random_uuid(),'customer',customer,'currency','DOP','cash_shift',turn,'targets',
    jsonb_build_array(jsonb_build_object('invoice',inv_a,'balance',69,'amount',9),jsonb_build_object('invoice',inv_b,'balance',94,'amount',11)),
    'methods','[{"method":"debit","amount":15},{"method":"transfer","amount":5,"reference":"REF-LOTE"}]'::jsonb);
  receipt:=public.internal_billing(shop,branch,'collect_batch',payload);
  pid:=(receipt->>'id')::uuid;
  if (select sum(amount) from public.cash_movements where payment_id=pid)<>20
    or (select sum(amount) from public.payment_allocations where payment_id=pid)<>20 then raise exception 'Lote duplicado por distribución'; end if;
  perform public.internal_billing(shop,branch,'void_payment',jsonb_build_object('key',gen_random_uuid(),'payment',pid,'reason','El cobro electrónico no ocurrió'));
  if (select sum(direction*amount) from public.cash_movements where payment_id=pid)<>0 then
    raise exception 'La anulación omitió las compensaciones'; end if;

  payload:=jsonb_build_object('kind','manual_in','amount','10','reason','Efectivo de operación','key',gen_random_uuid());
  manual_id:=public.cash_manual_movement(shop,branch,turn,payload);
  if public.cash_manual_movement(shop,branch,turn,payload)<>manual_id then raise exception 'Duplicó la entrada manual'; end if;
  withdrawal:=public.cash_manual_movement(shop,branch,turn,'{"kind":"manual_out","amount":"5","reason":"Retiro de prueba","key":"093230ea-1c28-4f77-904c-04ebd55d0321"}');
  perform public.cash_manual_movement(shop,branch,turn,jsonb_build_object('kind','compensation','compensates',withdrawal,'reason','Corrección de retiro','key',gen_random_uuid()));
  response:=public.cash_movements_read(shop,branch,jsonb_build_object('shift',turn,'summary_shift',turn));
  if (response#>>'{summary,expected}')::numeric is distinct from 92::numeric
    or (response#>>'{summary,opening_fund}')::numeric<>50 then raise exception 'Efectivo esperado incorrecto: %',response->'summary'; end if;
  perform public.cash_manual_movement(shop,branch,usd_turn,jsonb_build_object('kind','manual_in','amount','10','reason','Caja en dólares','key',gen_random_uuid()));
  perform public.cash_manual_movement(shop,branch,usd_turn,jsonb_build_object('kind','manual_out','amount','10','reason','Caja en dólares','key',gen_random_uuid()));
  if (public.cash_movements_read(shop,branch,jsonb_build_object('shift',usd_turn,'summary_shift',usd_turn))#>>'{summary,expected}')::numeric<>30 then
    raise exception 'El saldo mezcló monedas'; end if;
  begin
    perform public.cash_command(shop,'finish',usd_turn,'{"reason":"Turno con saldo neto cero"}');
    raise exception 'Se finalizó provisionalmente un turno con movimientos compensados';
  exception when raise_exception then if sqlerrm<>'El turno contiene movimientos y requiere un cierre financiero' then raise; end if; end;
  begin
    update public.cash_movements set amount=1 where id=manual_id;
    raise exception 'Se modificó un movimiento histórico';
  exception when raise_exception then if sqlerrm<>'Los movimientos confirmados se corrigen mediante compensaciones' then raise; end if; end;
  if has_table_privilege('authenticated','public.cash_movements','INSERT') or has_table_privilege('authenticated','public.cash_movements','DELETE')
    or has_function_privilege('authenticated','nuvora_private.bill_operations(uuid,uuid,text,jsonb)','EXECUTE') then
    raise exception 'Existe un acceso directo que evita Caja'; end if;
  set constraints cash_payment_reconciled immediate;
  response:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'status','all'));
  if (response#>>'{counts,difference}')::int is distinct from 0
    or (response#>>'{counts,historical}')::int<1
    or not exists(select from jsonb_array_elements(response->'totals') t where t->>'currency'='USD'
        and t->>'method_code' is null and (t->>'gross')::numeric=0 and (t->>'entries')::numeric=10)
    or not exists(select from jsonb_array_elements(response->'totals') t where t->>'currency'='DOP'
        and t->>'method_code' is null and (t->>'advances')::numeric>0 and (t->>'compensations')::numeric=5)
    then raise exception 'Conciliación de cobros, anticipos, compensaciones o egresos incorrecta: %',response->'counts'; end if;
  response:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'status','matched','kind','allocation'));
  if not exists(select from jsonb_array_elements(response->'rows') x where x->'detail'->>'payment'=advance_id::text)
    then raise exception 'La aplicación del anticipo no aparece separada del cobro'; end if;
  alter table public.cash_movements disable trigger cash_movements_immutable;
  update public.cash_movements set amount=4.99 where compensates=withdrawal;
  alter table public.cash_movements enable trigger cash_movements_immutable;
  response:=public.cash_reconciliation(shop,jsonb_build_object('shift',turn,'status','difference','kind','compensation'));
  if jsonb_array_length(response->'rows')<>1 or response#>>'{rows,0,detail,original_movement}' is distinct from withdrawal::text then
    raise exception 'La compensación incorrecta no se informó en el turno original'; end if;
end $$;
rollback;
