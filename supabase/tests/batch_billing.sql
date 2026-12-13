begin;
do $$
declare
  owner_key uuid:=gen_random_uuid(); shop uuid; branch uuid; customer uuid; another_customer uuid;
  service uuid; ord uuid; iid uuid; third_invoice uuid; foreign_invoice uuid; destination uuid; line_key uuid;
  val numeric; quote jsonb; targets jsonb:='[]'; payload jsonb; receipt jsonb; first_payment uuid;
  payment_key uuid; credit_key uuid:=gen_random_uuid(); reference_key uuid:=gen_random_uuid(); refund_key uuid:=gen_random_uuid();
  paging_branch uuid; void_key uuid:=gen_random_uuid(); result jsonb; recovery jsonb; grouped_lines jsonb; grouped_note uuid; case_key uuid:=gen_random_uuid();
  initial_receipt jsonb; advance_payment uuid; payment_count integer;
  other_owner uuid:=gen_random_uuid(); other_shop uuid; other_branch uuid; other_service uuid; other_contact uuid;
  scope_branch uuid; scope_invoice uuid; tenant_invoice uuid; currency_invoice uuid; invalid_target uuid;
  history_customer uuid; first_day date:=date '2026-02-24'; third_day date:=date '2026-02-26';
  first_history_invoice uuid; second_history_invoice uuid; other_history_invoice uuid; other_history_order uuid;
  credit_limit numeric;
begin
  insert into auth.users(id,email) values(owner_key,'batch-owner@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_key::text,true);
  shop:=public.create_laundry('Prueba de lotes','DOP');
  select id into strict branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  perform public.cash_command(shop,'open',public.cash_command(shop,'save',null,
    jsonb_build_object('name','Caja de pruebas','branch',branch)),jsonb_build_object('request',gen_random_uuid(),'fund',10000));
  insert into public.store_settings(laundry_id,legal_name,tax_id) values(shop,'Razón social inicial','PRUEBA');
  insert into public.customers(laundry_id,name) values(shop,'María García de prueba') returning id into customer;
  insert into public.customers(laundry_id,name) values(shop,'Otro cliente') returning id into another_customer;
  foreach val in array array[5000,7000,3000,1000,800]::numeric[] loop
    insert into public.services(laundry_id,name,unit,price) values(shop,'Servicio '||val,'pieza',val) returning id into service;
    ord:=public.create_branch_order(shop,branch,case when val=800 then another_customer else customer end,
      now()+interval '2 days','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    iid:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ord,'revision',0,'condition','cash'))#>>'{}')::uuid;
    quote:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ord,'invoice',iid));
    perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',ord,'invoice',iid,'review',quote->>'review'));
    if val=1000 then destination:=iid;
    elsif val=800 then foreign_invoice:=iid;
    else
      targets:=targets||jsonb_build_array(jsonb_build_object('invoice',iid,'balance',val,'amount',val));
      if val=3000 then third_invoice:=iid; end if;
    end if;
  end loop;
  if jsonb_array_length(public.internal_billing(shop,branch,'batch_targets',jsonb_build_object('customer',customer,'currency','DOP')))<>4 then
    raise exception 'Opciones de factura incompletas';
  end if;

  payload:=jsonb_build_object('key',case_key,'customer',customer,'currency','DOP','targets',targets,
    'methods','[{"method":"cash","amount":"10000"},{"method":"debit","amount":"5000"}]'::jsonb);
  begin
    perform public.internal_billing(shop,branch,'collect_batch',payload||jsonb_build_object(
      'targets',(targets-2)||jsonb_build_array(jsonb_build_object('invoice',foreign_invoice,'balance',800,'amount',3000))));
    raise exception 'Cruce de clientes aceptado';
  exception when raise_exception then if sqlerrm not like 'Una factura no pertenece%' then raise; end if; end;
  begin
    perform public.internal_billing(shop,branch,'collect_batch',payload||jsonb_build_object(
      'targets',(targets-2)||jsonb_build_array(jsonb_build_object('invoice',third_invoice,'balance',2999,'amount',3000))));
    raise exception 'El lote con saldo obsoleto fue aceptado';
  exception when sqlstate 'NV002' then null; end;
  if exists(select from public.payments where laundry_id=shop) then raise exception 'Cobro parcial del lote'; end if;

  receipt:=public.internal_billing(shop,branch,'collect_batch',payload);
  first_payment:=(receipt->>'id')::uuid;
  if (select snapshot->>'issuer_legal_name' from public.payment_receipts where payment_id=first_payment) is distinct from 'Razón social inicial' then
    raise exception 'El recibo no conservó el emisor';
  end if;
  update public.store_settings set legal_name='Razón social modificada' where laundry_id=shop;
  if (select issuer_snapshot->>'legal_name' from public.invoices where id=third_invoice) is distinct from 'Razón social inicial' then
    raise exception 'Cambiar el perfil modificó la factura ya emitida';
  end if;
  if receipt is distinct from public.internal_billing(shop,branch,'collect_batch',payload)
    or jsonb_array_length(receipt->'allocations')<>3
    or jsonb_array_length(receipt->'methods')<>2
    or (select order_id from public.payments where id=first_payment) is not null
    or (select count(*) from public.payments where laundry_id=shop)<>1
    or (select sum(amount) from public.payment_allocations where payment_id=first_payment)<>15000 then
    raise exception 'El registro del lote no concilia';
  end if;
  recovery:=public.internal_billing(shop,branch,'collection_status',jsonb_build_object('key',case_key));
  if recovery->>'state'<>'processed' or recovery->'receipt'->>'id'<>receipt->>'id' then raise exception 'No se recuperó el recibo'; end if;
  perform public.internal_billing(shop,branch,'void_payment',jsonb_build_object('payment',first_payment,'reason','Cobro nunca realizado','key',void_key));
  if public.internal_billing(shop,branch,'void_payment',jsonb_build_object(
    'payment',first_payment,'reason','Cobro nunca realizado','key',void_key)) is distinct from 'true'::jsonb
    or (select count(*) from public.payment_voids where payment_id=first_payment)<>1 then
    raise exception 'La anulación se duplicó con el reintento';
  end if;
  if exists(select from nuvora_private.receivable_balances where id=third_invoice and balance<>3000) then
    raise exception 'Anular el lote no restauró el saldo';
  end if;

  payload:=payload||jsonb_build_object('key',reference_key);
  if public.internal_billing(shop,branch,'collection_status',jsonb_build_object('key',reference_key))->>'state'<>'unconfirmed' then
    raise exception 'El intento ausente se interpretó como cerrado';
  end if;
  if public.internal_billing(shop,branch,'collection_close',jsonb_build_object('key',reference_key))->>'state'<>'closed' then
    raise exception 'No se cerró el intento';
  end if;
  begin
    perform public.internal_billing(shop,branch,'collect_batch',payload);
    raise exception 'Se procesó un intento cerrado';
  exception when sqlstate 'NV003' then null; end;

  receipt:=public.internal_billing(shop,branch,'collect_batch',payload||jsonb_build_object('key',gen_random_uuid()));
  initial_receipt:=receipt;
  payment_key:=(receipt->>'id')::uuid;
  select id into line_key from public.invoice_items where invoice_id=third_invoice;
  perform public.internal_billing(shop,branch,'credit_line',jsonb_build_object(
    'invoice',third_invoice,'line',line_key,'amount','500','reason','Compensación autorizada','key',credit_key));
  select id into line_key from public.payment_items where payment_id=payment_key and position=1;
  begin
    perform public.internal_billing(shop,branch,'refund_item',jsonb_build_object(
      'payment',payment_key,'line',line_key,'amount','200','reason','Validar la referencia',
      'reference','CVV: 000','key',gen_random_uuid()));
    raise exception 'La devolución aceptó una referencia sensible';
  exception when raise_exception then
    if sqlerrm<>'Usa el identificador de operación sin datos bancarios ni credenciales' then raise; end if;
  end;
  perform public.internal_billing(shop,branch,'refund_item',jsonb_build_object(
    'payment',payment_key,'line',line_key,'amount','200','reason','Devolución registrada','reference','REF-PRUEBA','key',refund_key));
  if (public.internal_billing(shop,branch,'funds','{}')->0->>'available')::numeric is distinct from 300::numeric then
    raise exception 'No se calculó el saldo a favor neto';
  end if;
  payload:=jsonb_build_object('customer',customer,'currency','DOP','payment',payment_key,'available','300.00','key',gen_random_uuid(),
    'targets',jsonb_build_array(jsonb_build_object('invoice',destination,'balance','1000.00','amount','300.00')));
  result:=public.internal_billing(shop,branch,'apply_funds',payload);
  if result is distinct from public.internal_billing(shop,branch,'apply_funds',payload)
    or (select balance from nuvora_private.receivable_balances where id=destination)<>700
    or (select count(*) from public.payments where laundry_id=shop)<>2 then
    raise exception 'Reaplicación creó ingreso, no fue idempotente o no redujo la deuda';
  end if;
  begin
    perform public.internal_billing(shop,branch,'refund_item',jsonb_build_object(
      'payment',payment_key,'line',line_key,'amount','1','reason','No elegible','reference','REF-PRUEBA','key',gen_random_uuid()));
    raise exception 'Se devolvió dinero ya aplicado';
  exception when raise_exception then if sqlerrm<>'La devolución supera los fondos disponibles' then raise; end if; end;
  result:=public.internal_billing(shop,branch,'sales_metrics','{}')->'currencies'->0;
  if (result->>'net')::numeric is distinct from 14800::numeric or (result->>'pending')::integer is distinct from 2
    or (result->>'invoiced')::numeric is distinct from 1500::numeric then
    raise exception 'Indicadores de Ventas no concilian con el registro';
  end if;
  if jsonb_array_length(public.internal_billing(shop,branch,'sales_history','{"state":"refunded","method":"debit"}'))<>1
    or jsonb_array_length(public.internal_billing(shop,branch,'sales_history','{"state":"voided","method":"transfer"}'))<>0
    or jsonb_array_length(public.internal_billing(shop,branch,'sales_due','{"from":"2099-01-01"}'))<>0
    or jsonb_array_length(public.internal_billing(shop,branch,'sales_due','{"state":"partial"}'))<>1 then
    raise exception 'Los filtros de Ventas no respetan fecha, método o estado';
  end if;
  if jsonb_array_length(public.internal_billing(shop,branch,'sales_history','{"search":"maria garcia","state":"refunded"}'))<>1
    or jsonb_array_length(public.internal_billing(shop,branch,'sales_due','{"search":"garcia","operation":"received"}'))<>1
    or jsonb_array_length(public.internal_billing(shop,branch,'sales_due','{"search":"garcia","operation":"ready"}'))<>0
    or jsonb_array_length(public.internal_billing(shop,branch,'sales_history','{"search":"%"}'))<>0 then
    raise exception 'La búsqueda por nombre o estado operativo devolvió coincidencias incorrectas';
  end if;
  result:=public.internal_billing(shop,branch,'refund_documents',jsonb_build_object('payment',payment_key))->0;
  if result->>'number' not like 'DEV-%' or (result->>'total')::numeric<>200
    or result->>'reference_suffix' is distinct from 'UEBA' then raise exception 'El documento de devolución no coincide'; end if;
  result:=public.internal_billing(shop,branch,'receipt',jsonb_build_object('payment',payment_key));
  if result->>'status' is distinct from 'confirmed'
    or (result-'voided_at'-'void_reason') is distinct from initial_receipt then
    raise exception 'La reimpresión modificó el recibo después de devolver y volver a aplicar fondos';
  end if;
  if (select count(*) from public.billing_events where laundry_id=shop) is distinct from
    (select count(*) from public.audit_log where laundry_id=shop and billing_event_id is not null) then
    raise exception 'Eventos financieros duplicados o ausentes en actividad';
  end if;

  ord:=public.create_branch_order(shop,branch,customer,now()+interval '2 days','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1),
      jsonb_build_object('service_id',service,'quantity',1,'article','Otro artículo')));
  iid:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ord,'revision',0,'condition','cash'))#>>'{}')::uuid;
  quote:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ord,'invoice',iid));
  perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',ord,'invoice',iid,'review',quote->>'review'));
  select jsonb_agg(jsonb_build_object('line',id,'amount','50.00')) into grouped_lines
    from public.invoice_items where invoice_id=iid;
  payload:=jsonb_build_object('invoice',iid,'lines',grouped_lines,'reason','Ajuste conjunto','key',gen_random_uuid());
  begin
    perform public.internal_billing(shop,branch,'credit_batch',payload||jsonb_build_object('lines',
      jsonb_set(grouped_lines,'{1,amount}','"999999.00"')));
    raise exception 'La nota agrupada excedente fue aceptada';
  exception when raise_exception then
    if sqlerrm<>'Un crédito supera el importe disponible del concepto' then raise; end if;
  end;
  if exists(select from public.credit_notes where invoice_id=iid) then raise exception 'La nota inválida dejó movimientos'; end if;
  grouped_note:=(public.internal_billing(shop,branch,'credit_batch',payload)#>>'{}')::uuid;
  if (public.internal_billing(shop,branch,'credit_batch',payload)#>>'{}')::uuid is distinct from grouped_note then
    raise exception 'La nota agrupada no fue idempotente';
  end if;
  result:=public.internal_billing(shop,branch,'credit_document',jsonb_build_object('id',grouped_note));
  if (result->>'total')::numeric is distinct from 100::numeric or jsonb_array_length(result->'lines')<>2 then
    raise exception 'La nota agrupada no contiene todos los conceptos';
  end if;
  select id,total into strict line_key,credit_limit from public.invoice_items where invoice_id=iid and position=1;
  begin
    perform public.internal_billing(shop,branch,'credit_batch',payload||jsonb_build_object('key',gen_random_uuid(),
      'lines',jsonb_build_array(jsonb_build_object('line',line_key,'amount',credit_limit-49.99))));
    raise exception 'El acumulado del crédito superó el importe de la línea';
  exception when raise_exception then
    if sqlerrm<>'Un crédito supera el importe disponible del concepto' then raise; end if;
  end;
  perform public.internal_billing(shop,branch,'credit_batch',payload||jsonb_build_object('key',gen_random_uuid(),
    'lines',jsonb_build_array(jsonb_build_object('line',line_key,'amount',credit_limit-50))));
  if (select sum(total) from public.credit_note_items where invoice_item_id=line_key) is distinct from credit_limit then
    raise exception 'El límite exacto de crédito de la línea no se conservó';
  end if;
  update public.customers set archived=true where id=customer;
  if not exists(select from public.customer_account_directory(shop,branch,true,0) c
    where c.id=customer and c.archived and c.spent=14800 and c.amounts->0->>'currency'='DOP')
    or exists(select from public.customer_account_directory(shop,branch,false,0) c where c.id=customer) then
    raise exception 'El historial de un cliente archivado no preservó sus cobros';
  end if;
  paging_branch:=public.open_branch(shop,'Paginación de prueba',null,null,null,null);
  for idx in 1..50 loop
    perform public.create_branch_order(shop,paging_branch,another_customer,now()+interval '2 days','normal','',
      jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    if idx=25 and (jsonb_array_length(public.internal_billing(shop,paging_branch,'sales_advance','{"page":0}'))<>25
      or jsonb_array_length(public.internal_billing(shop,paging_branch,'sales_advance','{"page":1}'))<>0) then
      raise exception 'La página de exactamente 25 órdenes no concilia';
    end if;
  end loop;
  if jsonb_array_length(public.internal_billing(shop,paging_branch,'sales_advance','{"page":0}'))<>26
    or jsonb_array_length(public.internal_billing(shop,paging_branch,'sales_advance','{"page":1}'))<>25
    or jsonb_array_length(public.internal_billing(shop,paging_branch,'sales_advance','{"page":2}'))<>0
    or (public.internal_billing(shop,paging_branch,'sales_metrics','{}')->'currencies'->0->>'pending')::int<>50 then
    raise exception 'La paginación o el total de 50 órdenes no concilia';
  end if;

  ord:=public.create_branch_order(shop,branch,another_customer,now()+interval '2 days','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  receipt:=public.internal_billing(shop,branch,'collect',jsonb_build_object('order',ord,'expected_revision',0,'balance','800.00',
    'mode','partial','key',gen_random_uuid(),'methods','[{"method":"cash","amount":"100"}]'::jsonb));
  advance_payment:=(receipt->>'id')::uuid;
  iid:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ord,'revision',0,'condition','cash'))#>>'{}')::uuid;
  quote:=public.internal_billing(shop,branch,'draft_discount',jsonb_build_object('order',ord,'invoice',iid,
    'kind','percent','value','100','reason','Cortesía total de prueba'));
  begin
    perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',ord,'invoice',iid,'review',quote->>'review'));
    raise exception 'Se emitió con un anticipo superior al total';
  exception when raise_exception then
    if sqlerrm='Se emitió con un anticipo superior al total' then raise; end if;
  end;
  select id into strict line_key from public.payment_items where payment_id=advance_payment;
  perform public.internal_billing(shop,branch,'refund_item',jsonb_build_object('payment',advance_payment,'line',line_key,'amount','100',
    'reason','Devolución de anticipo excedente','reference','REF-ANTICIPO','key',gen_random_uuid()));
  quote:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ord,'invoice',iid));
  select count(*) into payment_count from public.payments where laundry_id=shop;
  perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',ord,'invoice',iid,'review',quote->>'review'));
  if not exists(select from public.invoices where id=iid and status='issued' and total=0)
    or (select count(*) from public.payments where laundry_id=shop)<>payment_count then
    raise exception 'Emitir una factura de cero creó un cobro o dejó el borrador sin emitir';
  end if;

  scope_branch:=public.open_branch(shop,'Segunda sede para aislamiento',null,null,null,null);
  ord:=public.create_branch_order(shop,scope_branch,another_customer,now()+interval '2 days','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  scope_invoice:=nuvora_private.prepare_invoice(shop,ord,0,'cash',null);
  perform nuvora_private.issue_invoice(shop,ord,scope_invoice);

  insert into auth.users(id,email) values(other_owner,'batch-isolation-owner@example.invalid');
  perform set_config('request.jwt.claim.sub',other_owner::text,true);
  other_shop:=public.create_laundry('Otro comercio de prueba','DOP');
  select id into strict other_branch from public.branches where laundry_id=other_shop and is_main;
  insert into nuvora_private.billing_enabled values(other_shop);
  insert into public.services(laundry_id,name,unit,price) values(other_shop,'Lavado','pieza',800) returning id into other_service;
  insert into public.customers(laundry_id,name) values(other_shop,'Cliente de otro comercio') returning id into other_contact;
  ord:=public.create_branch_order(other_shop,other_branch,other_contact,now()+interval '2 days','normal','',
    jsonb_build_array(jsonb_build_object('service_id',other_service,'quantity',1)));
  tenant_invoice:=nuvora_private.prepare_invoice(other_shop,ord,0,'cash',null);
  perform nuvora_private.issue_invoice(other_shop,ord,tenant_invoice);

  perform set_config('request.jwt.claim.sub',owner_key::text,true);
  update public.laundries set currency='USD' where id=shop;
  ord:=public.create_branch_order(shop,branch,another_customer,now()+interval '2 days','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  currency_invoice:=nuvora_private.prepare_invoice(shop,ord,0,'cash',null);
  perform nuvora_private.issue_invoice(shop,ord,currency_invoice);
  update public.laundries set currency='DOP' where id=shop;
  if (select currency from public.invoices where id=currency_invoice) is distinct from 'USD' then
    raise exception 'El escenario de monedas necesita una factura emitida en USD';
  end if;

  foreach invalid_target in array array[scope_invoice,tenant_invoice,currency_invoice] loop
    begin
      perform public.internal_billing(shop,branch,'collect_batch',jsonb_build_object(
        'key',gen_random_uuid(),'customer',another_customer,'currency','DOP',
        'methods','[{"method":"cash","amount":200}]'::jsonb,'targets',jsonb_build_array(
          jsonb_build_object('invoice',foreign_invoice,'balance',800,'amount',100),
          jsonb_build_object('invoice',invalid_target,'balance',800,'amount',100))));
      raise exception 'El lote cruzó el ámbito financiero';
    exception when raise_exception then
      if sqlerrm<>'Una factura no pertenece al cliente, la moneda o la sucursal del cobro' then raise; end if;
    end;
  end loop;
  if (select count(*) from public.payments where laundry_id=shop)<>payment_count
    or exists(select from public.payment_allocations where invoice_id in (foreign_invoice,scope_invoice,tenant_invoice,currency_invoice)) then
    raise exception 'Un lote fuera de ámbito dejó un cobro o aplicación parcial';
  end if;

  insert into public.customers(laundry_id,name) values(shop,'Cliente histórico de dos sedes') returning id into history_customer;
  for idx in 1..3 loop
    ord:=public.create_branch_order(shop,case when idx=3 then scope_branch else branch end,history_customer,now()+interval '2 days',
      'normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    iid:=nuvora_private.prepare_invoice(shop,ord,0,'cash',null);
    perform nuvora_private.issue_invoice(shop,ord,iid);
    if idx=1 then first_history_invoice:=iid;
    elsif idx=2 then second_history_invoice:=iid;
    else other_history_invoice:=iid; other_history_order:=ord; end if;
  end loop;
  receipt:=public.internal_billing(shop,branch,'collect_batch',jsonb_build_object(
    'key',gen_random_uuid(),'customer',history_customer,'currency','DOP','methods','[{"method":"cash","amount":200}]'::jsonb,
    'targets',jsonb_build_array(jsonb_build_object('invoice',first_history_invoice,'amount',100,'balance',800),
      jsonb_build_object('invoice',second_history_invoice,'amount',100,'balance',800))));
  declare cashier uuid:=gen_random_uuid(); register_key uuid;
  begin
    insert into auth.users(id) values(cashier);
    insert into public.memberships(laundry_id,user_id,role) values(shop,cashier,'cashier');
    insert into public.membership_branches values(shop,cashier,scope_branch) on conflict do nothing;
    register_key:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja de segunda sucursal','branch',scope_branch));
    perform public.cash_command(shop,'assign',register_key,jsonb_build_object('revision',0,'users',array[cashier]));
    perform public.cash_command(shop,'open',register_key,jsonb_build_object('request',gen_random_uuid(),'fund',0,'responsible',cashier));
  end;
  perform public.internal_billing(shop,scope_branch,'collect',jsonb_build_object(
    'order',other_history_order,'invoice',other_history_invoice,'mode','partial','expected_revision',0,'balance',800,'key',gen_random_uuid(),
    'methods','[{"method":"cash","amount":50}]'::jsonb));
  if not exists(select from public.customer_account_directory(shop,null,true,0) where id=history_customer and spent=250 and orders_count=3)
    or not exists(select from public.customer_account_directory(shop,branch,true,0) where id=history_customer and spent=200 and orders_count=2)
    or not exists(select from public.customer_account_directory(shop,scope_branch,true,0) where id=history_customer and spent=50 and orders_count=1)
    or jsonb_array_length(public.order_financial_statuses(shop,null,array[
      (select order_id from public.invoices where id=first_history_invoice),
      (select order_id from public.invoices where id=second_history_invoice),other_history_order])->'rows')<>3 then
    raise exception 'El historial multisucursal duplicó u omitió movimientos';
  end if;

  -- Backdate isolated fixtures to exercise the Santo Domingo midnight boundary.
  update public.invoices set issued_at='2026-02-25 03:59:59+00' where id=first_history_invoice;
  update public.payments set paid_at='2026-02-26 04:00:00+00' where id=(receipt->>'id')::uuid;
  result:=public.billing_overview(shop,branch,first_day,third_day)->'rows';
  if jsonb_array_length(result)<>2 or (result->0->>'day')::date is distinct from first_day
    or (result->0->>'billed')::numeric is distinct from 800::numeric or (result->0->>'received')::numeric is distinct from 0::numeric
    or (result->1->>'day')::date is distinct from third_day or (result->1->>'received')::numeric is distinct from 200::numeric
    or (result->1->>'billed')::numeric is distinct from 0::numeric or (result->1->>'payments')::integer is distinct from 1 then
    raise exception 'El reporte no distinguió la fecha local de emisión del día de cobro';
  end if;
end $$;
rollback;
