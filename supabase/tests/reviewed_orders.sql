begin;
do $$
declare
  actor uuid:=gen_random_uuid(); cashier uuid:=gen_random_uuid(); operator_id uuid:=gen_random_uuid();
  shop uuid; branch uuid; first_client uuid; second_client uuid; first_service uuid; second_service uuid;
  ord uuid; another uuid; cancelled_order uuid; draft uuid; old_draft uuid; credit_line uuid;
  review jsonb; intent jsonb; receipt jsonb; reprint jsonb; financial jsonb;
  sample_order uuid; sample_invoice uuid; original_invoice jsonb; method_case jsonb;
  bad_amount text; balance_before numeric:=2000; installment numeric;
  due date:=(now() at time zone 'America/Santo_Domingo')::date+30;
  promised timestamptz:=now()+interval '2 days';
begin
  insert into auth.users(id,email) values(actor,'order-review@example.invalid'),(cashier,'cashier-review@example.invalid'),
    (operator_id,'operator-review@example.invalid');
  perform set_config('request.jwt.claim.sub',actor::text,true);
  shop:=public.create_laundry('Verificación de órdenes','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  perform public.cash_command(shop,'open',public.cash_command(shop,'save',null,
    jsonb_build_object('name','Caja de pruebas','branch',branch)),jsonb_build_object('request',gen_random_uuid(),'fund',10000));
  set local role authenticated;
  begin
    insert into public.store_settings(laundry_id,legal_name,invoice_logo) values
      (shop,'Razón inicial','data:image/jpeg;base64,/9j/AAAAAAAAAAAA');
    raise exception 'La API aceptó un logo sin inspección';
  exception when insufficient_privilege then null; end;
  reset role;
  perform public.record_logo_scan(shop,actor,encode(sha256(decode('/9j/AAAAAAAAAAAA','base64')),'hex'));
  insert into public.store_settings(laundry_id,legal_name,invoice_logo) values
    (shop,'Razón inicial','data:image/jpeg;base64,/9j/AAAAAAAAAAAA');
  insert into public.memberships(laundry_id,user_id,role) values(shop,cashier,'cashier'),(shop,operator_id,'operator');
  insert into public.customers(laundry_id,name) values(shop,'Cliente inicial') returning id into first_client;
  insert into public.customers(laundry_id,name) values(shop,'Cliente corregido') returning id into second_client;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado','pieza',2000) returning id into first_service;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Planchado','pieza',2000) returning id into second_service;
  ord:=public.create_branch_order(shop,branch,first_client,promised,'normal','',jsonb_build_array(jsonb_build_object('service_id',first_service,'quantity',1)));
  another:=public.create_branch_order(shop,branch,first_client,promised,'normal','',jsonb_build_array(jsonb_build_object('service_id',first_service,'quantity',1)));
  if (select order_number from public.orders where id=ord) is distinct from 'ORD-000001'
    or (select order_number from public.orders where id=another) is distinct from 'ORD-000002' then raise exception 'Numeración incorrecta'; end if;

  intent:=jsonb_build_object('order',ord,'balance',2000,'expected_revision',0,'mode','partial','key',gen_random_uuid(),
    'methods','[{"method":"cash","amount":"500.00"}]'::jsonb);
  old_draft:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ord,'revision',0,'condition','cash'))#>>'{}')::uuid;
  review:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ord,'invoice',old_draft));
  perform public.edit_item_order(shop,ord,0,second_client,promised,'normal','',jsonb_build_array(jsonb_build_object('service_id',first_service,'quantity',1)));
  if exists(select from public.invoices where id=old_draft) or not exists(select from public.billing_events where entity_id=old_draft and action='invoice_draft_discarded')
    then raise exception 'No se descartó el borrador con auditoría'; end if;
  begin
    perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',ord,'invoice',old_draft,'review',review->>'review'));
    raise exception 'Se emitió un borrador de una revisión obsoleta';
  exception when raise_exception then if sqlerrm<>'Factura no disponible' then raise; end if; end;
  begin
    perform public.internal_billing(shop,branch,'collect',intent);
    raise exception 'Se cobró una revisión de cliente obsoleta';
  exception when sqlstate 'NV001' then null;
  end;

  intent:=intent||jsonb_build_object('expected_revision',1);
  perform public.edit_item_order(shop,ord,1,second_client,promised,'normal','',jsonb_build_array(jsonb_build_object('service_id',second_service,'quantity',1)));
  begin
    perform public.internal_billing(shop,branch,'collect',intent);
    raise exception 'Se cobró una revisión de servicios obsoleta';
  exception when sqlstate 'NV001' then null;
  end;
  begin
    perform public.internal_billing(shop,branch,'collect',intent||'{"expected_revision":2,"mode":"full"}'::jsonb);
    raise exception 'Se aceptó liquidación incompleta';
  exception when raise_exception then
    if sqlerrm<>'El pago completo debe cubrir el saldo exacto' then raise; end if;
  end;
  if exists(select from public.payments where order_id=ord) then raise exception 'El rechazo dejó dinero registrado'; end if;

  perform set_config('request.jwt.claim.sub',cashier::text,true);
  begin
    perform public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ord,'revision',2,'condition','credit','due',due));
    raise exception 'Cajero pudo autorizar crédito';
  exception when insufficient_privilege then null;
  end;
  perform set_config('request.jwt.claim.sub',actor::text,true);
  draft:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ord,'revision',2,'condition','cash'))#>>'{}')::uuid;
  review:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ord,'invoice',draft));
  perform public.internal_billing(shop,branch,'draft_update_terms',jsonb_build_object('order',ord,'invoice',draft,'condition','credit','due',due));
  begin
    perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',ord,'invoice',draft,'review',review->>'review'));
    raise exception 'La condición nueva no invalidó la revisión';
  exception when raise_exception then if sqlerrm not like 'Los importes cambiaron%' then raise; end if; end;
  review:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ord,'invoice',draft));
  intent:=intent||'{"expected_revision":2}'::jsonb;
  receipt:=public.internal_billing(shop,branch,'collect',intent);
  if public.internal_billing(shop,branch,'collect',intent) is distinct from receipt then raise exception 'Reintento duplicado'; end if;
  begin
    perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',ord,'invoice',draft,'review',review->>'review'));
    raise exception 'Un anticipo nuevo no invalidó la revisión';
  exception when raise_exception then if sqlerrm not like 'Los importes cambiaron%' then raise; end if; end;
  review:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ord,'invoice',draft));
  perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',ord,'invoice',draft,'review',review->>'review'));
  if not exists(select from public.invoices where id=draft and payment_condition='credit' and due_at=due and status='issued')
    then raise exception 'Crédito emitido incorrectamente'; end if;

  financial:=public.order_financial_statuses(shop,branch,array[ord])->'rows'->0;
  if financial->>'financial_status'<>'partial' or (financial->>'balance')::numeric<>1500
    or (financial->>'can_edit')::boolean is distinct from false
    or (financial->>'can_cancel')::boolean is distinct from false then raise exception 'Resumen parcial incorrecto'; end if;
  set local role authenticated;
  begin
    perform public.edit_item_order(shop,ord,2,first_client,promised,'normal','',
      jsonb_build_array(jsonb_build_object('service_id',first_service,'quantity',1)));
    raise exception 'Se editó una orden con factura y abono';
  exception when raise_exception then if sqlerrm<>'La orden tiene movimientos financieros' then raise; end if; end;
  begin
    update public.orders set status='cancelled' where id=ord;
    raise exception 'Se canceló una orden con factura y abono';
  exception when raise_exception then if sqlerrm<>'La orden tiene movimientos financieros' then raise; end if; end;
  perform set_config('request.jwt.claim.sub',operator_id::text,true);
  update public.orders set status='washing' where id=ord;
  if not found then raise exception 'El operador no pudo iniciar el lavado con un abono pendiente'; end if;
  perform set_config('request.jwt.claim.sub',actor::text,true);
  if public.order_financial_statuses(shop,branch,array[ord])->'rows'->0 is distinct from financial then
    raise exception 'Avanzar el lavado alteró el resumen financiero';
  end if;
  reset role;
  perform public.internal_billing(shop,branch,'collect',jsonb_build_object('order',ord,'invoice',draft,'expected_revision',2,
    'mode','full','key',gen_random_uuid(),'balance',1500,'methods','[{"method":"cash","amount":"1500"}]'::jsonb));
  financial:=public.order_financial_statuses(shop,branch,array[ord])->'rows'->0;
  if financial->>'financial_status'<>'settled' or (financial->>'balance')::numeric<>0
    or (financial->>'applied')::numeric<>2000 then raise exception 'Resumen de liquidación incorrecto'; end if;
  reprint:=public.internal_billing(shop,branch,'receipt',jsonb_build_object('payment',receipt->>'id'));
  if reprint->>'status' is distinct from 'confirmed'
    or (reprint-'status'-'voided_at'-'void_reason') is distinct from (receipt-'status')
    or (reprint->>'balance_after')::numeric is distinct from 1500::numeric then
    raise exception 'La liquidación alteró el saldo histórico del primer recibo';
  end if;

  draft:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',another,'revision',0,'condition','cash'))#>>'{}')::uuid;
  perform public.internal_billing(shop,branch,'draft_discard',jsonb_build_object('order',another,'invoice',draft));
  if exists(select from public.invoices where id=draft) then raise exception 'No se descartó borrador explícito'; end if;
  draft:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',another,'revision',0,'condition','cash'))#>>'{}')::uuid;
  review:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',another,'invoice',draft));
  perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',another,'invoice',draft,'review',review->>'review'));
  select id into credit_line from public.invoice_items where invoice_id=draft;
  perform public.internal_billing(shop,branch,'credit_line',jsonb_build_object('invoice',draft,'line',credit_line,'amount','500','reason','Ajuste autorizado','key',gen_random_uuid()));
  financial:=public.internal_billing(shop,branch,'orders','{"search":"ORD-000002"}')->0->'financial';
  if financial->>'financial_status'<>'unpaid' or (financial->>'balance')::numeric<>1500 then
    raise exception 'Un descuento documental se interpretó como un pago';
  end if;
  perform public.internal_billing(shop,branch,'credit_line',jsonb_build_object('invoice',draft,'line',credit_line,'amount','1500','reason','Ajuste total autorizado','key',gen_random_uuid()));
  financial:=public.order_financial_statuses(shop,branch,array[another])->'rows'->0;
  if financial->>'financial_status'<>'compensated' or (financial->>'balance')::numeric<>0 then
    raise exception 'La compensación total se interpretó como cobro';
  end if;

  cancelled_order:=public.create_branch_order(shop,branch,first_client,promised,'normal','',
    jsonb_build_array(jsonb_build_object('service_id',first_service,'quantity',1)));
  draft:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',cancelled_order,'revision',0,'condition','cash'))#>>'{}')::uuid;
  review:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',cancelled_order,'invoice',draft));
  set local role authenticated;
  update public.orders set status='cancelled' where id=cancelled_order;
  if not found then raise exception 'El propietario no pudo cancelar una orden sin movimientos'; end if;
  begin
    perform public.internal_billing(shop,branch,'collect',intent||jsonb_build_object('order',cancelled_order,'expected_revision',0,'key',gen_random_uuid()));
    raise exception 'Se cobró una orden cancelada';
  exception when sqlstate 'NV001' then null; end;
  begin
    perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',cancelled_order,'invoice',draft,'review',review->>'review'));
    raise exception 'Se emitió la factura de una orden cancelada';
  exception when raise_exception then if sqlerrm<>'El borrador necesita revisión' then raise; end if; end;
  reset role;
  if exists(select from public.payments where order_id=cancelled_order)
    or exists(select from public.invoices where order_id=cancelled_order and status='issued') then
    raise exception 'Quedó un movimiento en la orden cancelada';
  end if;

  sample_order:=public.create_branch_order(shop,branch,first_client,promised,'normal','',
    jsonb_build_array(jsonb_build_object('service_id',first_service,'quantity',1)));
  sample_invoice:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',sample_order,'revision',0,'condition','cash'))#>>'{}')::uuid;
  review:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',sample_order,'invoice',sample_invoice));
  perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',sample_order,'invoice',sample_invoice,'review',review->>'review'));
  original_invoice:=public.internal_billing(shop,branch,'invoice',jsonb_build_object('order',sample_order,'invoice',sample_invoice));
  update public.customers set name='Cliente renombrado' where id=first_client;
  update public.services set name='Servicio renombrado',price=2100 where id=first_service;
  perform public.record_logo_scan(shop,actor,encode(sha256(decode('/9j/BBBBBBBBBBBB','base64')),'hex'));
  update public.store_settings set legal_name='Nueva razón',invoice_logo='data:image/jpeg;base64,/9j/BBBBBBBBBBBB' where laundry_id=shop;
  perform public.internal_billing(shop,branch,'tax_save',jsonb_build_object('service',first_service,
    'classification','taxable','code','PRUEBA','name','Tasa de prueba','rate','18','included',false));
  if public.internal_billing(shop,branch,'invoice',jsonb_build_object('order',sample_order,'invoice',sample_invoice)) is distinct from original_invoice then
    raise exception 'Los datos nuevos modificaron la factura emitida';
  end if;

  intent:=jsonb_build_object('order',sample_order,'invoice',sample_invoice,'balance',2000,'expected_revision',0,'mode','partial');
  foreach bad_amount in array array['2000.01','0','-1','NaN','Infinity','1.001','999999999999999999999.99'] loop
    begin
      perform public.internal_billing(shop,branch,'collect',intent||jsonb_build_object('key',gen_random_uuid(),
        'methods',jsonb_build_array(jsonb_build_object('method','cash','amount',bad_amount))));
      raise exception 'Se aceptó el importe inválido %',bad_amount;
    exception when raise_exception then
      if sqlerrm not in ('Importe inválido','El importe supera el saldo') then raise; end if;
    end;
  end loop;
  foreach method_case in array array['null'::jsonb,'[]'::jsonb] loop
    begin
      perform public.internal_billing(shop,branch,'collect',intent||jsonb_build_object('key',gen_random_uuid(),'methods',method_case));
      raise exception 'Se aceptó un pago sin métodos';
    exception when raise_exception then if sqlerrm<>'Selecciona los métodos de pago' then raise; end if; end;
  end loop;
  foreach method_case in array array[
    '[{"method":"otro","amount":"1"}]'::jsonb,
    '[{"method":"card","amount":"1"}]'::jsonb,
    '[{"method":"transfer","amount":"1","reference":" "}]'::jsonb,
    '[{"method":"transfer","amount":"1","reference":"0000 0000 0000 0000"}]'::jsonb,
    '[{"method":"transfer","amount":"1","reference":"Banco, CVV: 000"}]'::jsonb,
    '[{"method":"transfer","amount":"1","reference":"Ref: cuenta=00000000"}]'::jsonb
  ] loop
    begin
      perform public.internal_billing(shop,branch,'collect',intent||jsonb_build_object('key',gen_random_uuid(),'methods',method_case));
      raise exception 'Se aceptó un método o referencia inválidos';
    exception when raise_exception then
      if sqlerrm not in ('Método de pago no disponible','Referencia inválida',
        'Usa una referencia de operación sin números completos de cuentas o tarjetas',
        'Usa el identificador de operación sin datos bancarios ni credenciales') then raise; end if;
    end;
  end loop;
  if exists(select from public.payments where order_id=sample_order) then raise exception 'Un rechazo dejó dinero registrado'; end if;
  foreach installment in array array[500,800,700]::numeric[] loop
    receipt:=public.internal_billing(shop,branch,'collect',intent||jsonb_build_object('balance',balance_before,'key',gen_random_uuid(),
      'methods',jsonb_build_array(jsonb_build_object('method','transfer','amount',installment,'reference','PRUEBA-1234'))));
    balance_before:=balance_before-installment;
    if (receipt->>'balance_after')::numeric is distinct from balance_before
      or receipt->'methods'->0->>'reference_suffix' is distinct from '1234'
      or receipt::text like '%PRUEBA-1234%' then raise exception 'Saldo o referencia del recibo incorrectos'; end if;
  end loop;
  if (select count(*) from public.payments where order_id=sample_order)<>3
    or (select count(*) from public.payment_receipts r join public.payments p on p.id=r.payment_id where p.order_id=sample_order)<>3
    or (select balance from nuvora_private.receivable_balances where id=sample_invoice) is distinct from 0::numeric then
    raise exception 'Los tres abonos no liquidaron exactamente la factura';
  end if;
end $$;
rollback;
