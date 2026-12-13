begin;
do $$
declare actor uuid:=gen_random_uuid();shop uuid;customer uuid;service uuid;ord uuid;inv uuid;r jsonb;k uuid:=gen_random_uuid(); methods jsonb;
begin
 insert into auth.users(id,email) values(actor,'synthetic@example.invalid');
 perform set_config('request.jwt.claim.sub',actor::text,true);
 shop:=public.create_laundry('Prueba aislada','DOP');
  -- Modela una lavandería anterior a la integración de Caja.
  delete from nuvora_private.cash_ledger_enabled where laundry_id=shop;
 insert into public.customers(laundry_id,name) values(shop,'Cliente sintético') returning id into customer;
 insert into public.services(laundry_id,name,unit,price) values(shop,'Servicio sintético','pieza',2000) returning id into service;
 ord:=public.create_item_order(shop,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
 methods:='[{"method":"cash","amount":"500.00"}]';
 r:=nuvora_private.collect_order(shop,ord,null,methods,2000,k);
 if r is distinct from nuvora_private.collect_order(shop,ord,null,methods,2000,k) then raise exception 'Reintento inconsistente'; end if;
 inv:=nuvora_private.prepare_invoice(shop,ord,0,'cash',null);
 perform nuvora_private.issue_invoice(shop,ord,inv);
 if nuvora_private.billing_applied(inv)<>500 or (select count(*) from public.payments where order_id=ord)<>1 then raise exception 'Anticipo incorrecto'; end if;
 methods:='[{"method":"cash","amount":500},{"method":"debit","amount":700},{"method":"transfer","amount":300,"reference":"REF-TEST"}]';
 r:=nuvora_private.collect_order(shop,ord,inv,methods,1500,gen_random_uuid());
 if (r->>'balance_after')::numeric<>0 or jsonb_array_length(r->'methods')<>3 or nuvora_private.billing_applied(inv)<>2000 then raise exception 'Cobro combinado incorrecto'; end if;
 perform nuvora_private.void_collection(shop,(r->>'id')::uuid,'Registro de prueba duplicado');
 if nuvora_private.billing_applied(inv)<>500 or (select snapshot from public.payment_receipts where payment_id=(r->>'id')::uuid) is distinct from r then raise exception 'Anulación incorrecta'; end if;
 if (select count(*) from public.billing_events where laundry_id=shop)<>5 then raise exception 'Auditoría incorrecta'; end if;
 -- A15: the previous advance leaves 500 applied. Receive 1000 more, then credit 700.
 r:=nuvora_private.collect_order(shop,ord,inv,'[{"method":"cash","amount":1000}]',1500,gen_random_uuid());
 declare
   pid uuid:=(r->>'id')::uuid; mid uuid; line_key uuid; credit_key uuid:=gen_random_uuid(); refund_key uuid:=gen_random_uuid();
   cid uuid;rid uuid;
 begin
   select id into strict mid from public.payment_items where payment_id=pid;
   select id into strict line_key from public.invoice_items where invoice_id=inv;
   cid:=nuvora_private.credit_line(shop,inv,line_key,'700','Ajuste autorizado sintético',credit_key);
   if cid is distinct from nuvora_private.credit_line(shop,inv,line_key,'700','Ajuste autorizado sintético',credit_key)
      or nuvora_private.invoice_credits(inv)<>700 or nuvora_private.billing_applied(inv)<>1300 then raise exception 'Crédito o aplicación incorrectos'; end if;
   -- Transactions share now(); UUID breaks the tie. Locate the payment actually released.
   select a.payment_id into strict pid from public.payment_allocation_reversals ar join public.payment_allocations a on a.id=ar.allocation_id
     where ar.reason='Nota de crédito '||cid;
   select id into strict mid from public.payment_items where payment_id=pid;
   begin
     perform nuvora_private.refund_item(shop,pid,mid,'201','Prueba','REF-001',refund_key);
     raise exception 'Exceso aceptado';
   exception when raise_exception then if sqlerrm<>'La devolución supera los fondos disponibles' then raise; end if; end;
   rid:=nuvora_private.refund_item(shop,pid,mid,'200','Prueba','REF-001',refund_key);
   if rid is distinct from nuvora_private.refund_item(shop,pid,mid,'200','Prueba','REF-001',refund_key)
      or (select sum(amount) from public.refunds where laundry_id=shop)<>200 or nuvora_private.billing_applied(inv)<>1300
      or (select count(*) from public.credit_notes where invoice_id=inv)<>1 then raise exception 'Devolución incorrecta'; end if;
   begin
     perform nuvora_private.void_collection(shop,pid,'Intento incompatible');
     raise exception 'Anulación indebida';
   exception when raise_exception then if sqlerrm<>'Cobro no anulable' then raise; end if; end;
 end;
 declare legacy uuid; summary record; zone_day date:=(now() at time zone 'America/Santo_Domingo')::date;
 begin
 legacy:=public.create_item_order(shop,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
 perform public.record_reviewed_payment(shop,legacy,'cash',0);
 if nuvora_private.import_legacy_payments(shop,'DOP')<>1 or nuvora_private.import_legacy_payments(shop,'DOP')<>0 then raise exception 'Migración duplicada'; end if;
 if exists(select from public.invoices where order_id=legacy) or exists(select from public.payments where legacy_order_id=legacy and recorded_by is not null) then raise exception 'Se inventó historial'; end if;
 select * into strict summary from nuvora_private.billing_daily(shop,(select branch_id from public.orders where id=ord),zone_day,zone_day);
 if (summary.billed,summary.credited,summary.net_billed,summary.received,summary.voided,summary.refunded,summary.net_received,summary.payment_count)
 is distinct from (2000::numeric,700::numeric,1300::numeric,5000::numeric,1500::numeric,200::numeric,3300::numeric,4::bigint)
 then raise exception 'Reporte incorrecto: %',summary; end if;
 if (select balance from nuvora_private.receivable_balances where id=inv)<>0 then raise exception 'Cartera incorrecta'; end if;
 end;
 declare test_order uuid;draft uuid;tax uuid; first_line uuid;test_invoice public.invoices;
 begin
 insert into public.taxes(laundry_id,code,name,rate,effective_from) values(shop,'TEST','Impuesto sintético',10,current_date-1) returning id into tax;
 insert into public.service_tax_rules values(shop,service,tax,'taxable',true);
 test_order:=public.create_item_order(shop,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
 draft:=nuvora_private.prepare_invoice(shop,test_order,0,'cash',null);
 select id into strict first_line from public.invoice_items where invoice_id=draft;
 insert into public.invoice_discounts(invoice_id,invoice_item_id,kind,value,applied_amount,reason,authorized_by)
 values(draft,first_line,'fixed',100,0,'Descuento sintético',actor),(draft,null,'percent',10,0,'Descuento general',actor);
 perform nuvora_private.reprice_draft(draft);
 select * into strict test_invoice from public.invoices where id=draft;
 if (test_invoice.total,test_invoice.tax_total,test_invoice.discount_total) is distinct from (1710::numeric,155.45::numeric,290::numeric)
 then raise exception 'Cálculo incluido incorrecto'; end if;
 update public.service_tax_rules set included=false where laundry_id=shop and service_id=service;
 perform nuvora_private.issue_invoice(shop,test_order,draft);
 select * into strict test_invoice from public.invoices where id=draft;
 if (test_invoice.total,test_invoice.tax_total,test_invoice.discount_total) is distinct from (1881::numeric,171::numeric,290::numeric)
 then raise exception 'Cálculo añadido incorrecto'; end if;
 end;
 declare b uuid;listed jsonb; receipt jsonb; res jsonb; fresh uuid;key uuid:=gen_random_uuid(); body jsonb;
 begin
 select branch_id into strict b from public.orders where id=ord;
 insert into nuvora_private.billing_enabled values(shop);
 insert into nuvora_private.cash_ledger_enabled values(shop);
  perform public.cash_command(shop,'open',public.cash_command(shop,'save',null,
    jsonb_build_object('name','Caja de pruebas','branch',b)),jsonb_build_object('request',gen_random_uuid(),'fund',10000));
 fresh:=public.create_item_order(shop,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
 listed:=public.internal_billing(shop,b,'orders','{}');
 if not exists(select from jsonb_array_elements(listed) x where x->>'id'=fresh::text) then raise exception 'Listado vacío'; end if;
 body:=jsonb_build_object('order',fresh,'balance',2000,'expected_revision',0,'mode','partial','key',key,'methods','[{"method":"cash","amount":"125"}]'::jsonb);
 receipt:=public.internal_billing(shop,b,'collect',body);
 if public.internal_billing(shop,b,'collect',body) is distinct from receipt then raise exception 'Reintento RPC duplicado'; end if;
 res:=public.internal_billing(shop,b,'receipt',jsonb_build_object('payment',receipt->>'id'));
 if (res->>'balance_after')::numeric<>1875 then raise exception 'Saldo RPC incorrecto'; end if;
 perform public.internal_billing(shop,b,'history','{}');
 perform public.internal_billing(shop,b,'receivables','{}');
 begin
 perform public.record_reviewed_payment(shop,fresh,'cash',0);
 raise exception 'Cobro antiguo aceptado';
 exception when raise_exception then if sqlerrm not in ('Utiliza Facturación para registrar el cobro','La orden tiene movimientos financieros') then raise; end if; end;
 end;
 if (public.billing_overview(shop,null)->>'enabled')::boolean is distinct from true then raise exception 'Registro no habilitado'; end if;
 if (public.billing_overview(shop,null)->'rows'->0->>'received')::numeric is distinct from 5125::numeric then raise exception 'Se duplicaron cobros'; end if;
 if (public.billing_overview(shop,null)->'rows'->0->>'refunded')::numeric is distinct from 200::numeric then raise exception 'Devolución no incluida'; end if;
 if (select spent from public.customer_billing_totals(shop,null,array[customer])) is distinct from 3425::numeric then raise exception 'Importe por cliente incorrecto'; end if;
 if not exists(select from public.order_billing_summaries(shop,customer,array[ord]) where received=1300 and balance=0 and issued) then raise exception 'Resumen histórico incorrecto'; end if;
 declare
   b uuid; target uuid; created_order uuid; total numeric; receipt_key uuid:=gen_random_uuid();
   payment_method_key uuid; invoice_line uuid; refundable uuid; cashier uuid:=gen_random_uuid(); correction jsonb; manual_receipt jsonb;
 begin
   select branch_id into strict b from public.orders where id=ord;
   if public.internal_billing(shop,b,'correction_access','{}') is distinct from 'true'::jsonb then
     raise exception 'Propietario sin acceso a correcciones';
   end if;
   select id into strict invoice_line from public.invoice_items where invoice_id=inv;
   correction:=public.internal_billing(shop,b,'credit_options',jsonb_build_object('invoice',inv));
   if (correction->'choices'->0->>'available')::numeric is distinct from 1300::numeric then
     raise exception 'Importe elegible de crédito incorrecto';
   end if;
   perform public.internal_billing(shop,b,'credit_line',jsonb_build_object(
     'invoice',inv,'line',invoice_line,'amount','100','reason','Crédito por RPC','key',gen_random_uuid()));
   select p.id into strict refundable from public.payments p where p.order_id=ord and p.status='confirmed'
     and nuvora_private.net_payment(p)-(select coalesce(sum(nuvora_private.net_allocation(a)),0) from public.payment_allocations a where a.payment_id=p.id)>=100;
   correction:=public.internal_billing(shop,b,'payment_options',jsonb_build_object('payment',refundable));
   if jsonb_array_length(correction->'choices')<>1 then raise exception 'Falta devolución elegible'; end if;
   perform public.internal_billing(shop,b,'refund_item',jsonb_build_object(
     'payment',refundable,'line',correction->'choices'->0->>'id','amount','100','reason','Devolución por RPC',
     'reference','PRUEBA-RPC','key',gen_random_uuid()));
   created_order:=public.create_item_order(shop,customer,now()+interval '1 day','normal','',
     jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
   manual_receipt:=nuvora_private.collect_order(shop,created_order,null,'[{"method":"cash","amount":"125"}]',2000,gen_random_uuid());
   perform public.internal_billing(shop,b,'void_payment',jsonb_build_object('payment',manual_receipt->>'id','reason','Anulación por RPC','key',gen_random_uuid()));
   if public.internal_billing(shop,b,'receipt',jsonb_build_object('payment',manual_receipt->>'id'))->>'status' is distinct from 'voided' then
     raise exception 'El recibo no muestra la anulación';
   end if;

   target:=nuvora_private.prepare_invoice(shop,created_order,0,'cash',null);
   correction:=public.internal_billing(shop,b,'draft_review',jsonb_build_object('order',created_order,'invoice',target));
   perform public.internal_billing(shop,b,'draft_discount',jsonb_build_object(
     'order',created_order,'invoice',target,'kind','fixed','value','100','reason','Descuento de prueba'));
   begin
     perform public.internal_billing(shop,b,'issue',jsonb_build_object('order',created_order,'invoice',target,'review',correction->>'review'));
     raise exception 'La revisión obsoleta fue aceptada';
   exception when raise_exception then
     if sqlerrm not like 'Los importes cambiaron%' then raise; end if;
   end;
   correction:=public.internal_billing(shop,b,'draft_review',jsonb_build_object('order',created_order,'invoice',target));
   if (correction->>'discount')::numeric is distinct from 100::numeric then raise exception 'Falta descuento en la revisión'; end if;
   perform public.internal_billing(shop,b,'issue',jsonb_build_object('order',created_order,'invoice',target,'review',correction->>'review'));

   if has_function_privilege('authenticated','nuvora_private.bill_operations(uuid,uuid,text,jsonb)','EXECUTE')
      or has_function_privilege('anon','public.internal_billing(uuid,uuid,text,jsonb)','EXECUTE') then
     raise exception 'Acceso directo al flujo de facturación';
   end if;
   perform public.internal_billing(shop,b,'tax_save',jsonb_build_object('service',service,
     'classification','taxable','code','PRUEBA','name','Impuesto ilustrativo','rate','18.5','included',true));
   if (public.internal_billing(shop,b,'tax_services','{}')->0->>'rate')::numeric is distinct from 18.5::numeric then
     raise exception 'Configuración de impuesto no recuperada';
   end if;
   insert into auth.users(id,email) values(cashier,'cashier-synthetic@example.invalid');
   insert into public.memberships(laundry_id,user_id,role) values(shop,cashier,'cashier');
   insert into public.membership_branches(laundry_id,user_id,branch_id) values(shop,cashier,b) on conflict do nothing;
   perform set_config('request.jwt.claim.sub',cashier::text,true);
   if public.internal_billing(shop,b,'correction_access','{}') is distinct from 'false'::jsonb then
     raise exception 'El cajero recibió permisos de corrección';
   end if;
   begin
     perform public.internal_billing(shop,b,'credit_options',jsonb_build_object('invoice',inv));
     raise exception 'El cajero obtuvo opciones de corrección';
   exception when insufficient_privilege then null; end;
   perform set_config('request.jwt.claim.sub',actor::text,true);

   -- A11: prove the ledger supports one receipt across three issued invoices.
   delete from public.service_tax_rules where laundry_id=shop and service_id=service;
   select id into strict payment_method_key from public.payment_methods where code='cash';
   insert into public.payments(id,laundry_id,branch_id,customer_id,payment_number,amount,currency,status,
      paid_at,recorded_by,idempotency_key,request_fingerprint,source)
   values(receipt_key,shop,b,customer,'REC-MULTI-TEST',15000,'DOP','confirmed',now(),actor,gen_random_uuid(),'multi-model','manual');
   insert into public.payment_items(payment_id,position,payment_method_id,method_name_snapshot,amount)
   values(receipt_key,1,payment_method_key,'Efectivo',15000);

   foreach total in array array[5000,7000,3000]::numeric[] loop
     update public.services set price=total where id=service;
     created_order:=public.create_item_order(shop,customer,now()+interval '1 day','normal','',
       jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
     target:=nuvora_private.prepare_invoice(shop,created_order,0,'cash',null);
     perform nuvora_private.issue_invoice(shop,created_order,target);
     insert into public.payment_allocations(payment_id,invoice_id,laundry_id,branch_id,customer_id,currency,amount,applied_by)
     values(receipt_key,target,shop,b,customer,'DOP',total,actor);
     if not exists(select from nuvora_private.receivable_balances where id=target and balance=0) then
       raise exception 'La factura de la prueba múltiple no quedó liquidada';
     end if;
   end loop;
   if (select sum(amount) from public.payment_allocations where payment_id=receipt_key)<>15000
     or (select order_id from public.payments where id=receipt_key) is not null then
     raise exception 'Distribución múltiple incorrecta';
   end if;
 end;
end $$;
rollback;
