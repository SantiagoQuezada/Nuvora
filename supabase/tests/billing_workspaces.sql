begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); operator_id uuid:=gen_random_uuid();
  shop uuid; branch uuid; customer uuid; service uuid;
  ord uuid; full_order uuid; invoice uuid; review jsonb; receipt jsonb; intent jsonb;
  result jsonb; field text;
begin
  insert into auth.users(id,email) values(owner_id,'workspace-owner@example.invalid'),(operator_id,'workspace-operator@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Prueba de cobros DOP','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  perform public.cash_command(shop,'open',public.cash_command(shop,'save',null,
    jsonb_build_object('name','Caja de pruebas','branch',branch)),jsonb_build_object('request',gen_random_uuid(),'fund',10000));
  insert into public.memberships(laundry_id,user_id,role) values(shop,operator_id,'operator');
  insert into public.customers(laundry_id,name) values(shop,'María García') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado','pieza',24) returning id into service;
  ord:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  full_order:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));

  if public.billing_workspace(shop,branch,'contract') is distinct from '1'::jsonb
    or jsonb_array_length(public.billing_workspace(shop,branch,'invoice_queue','{"stage":"unbilled","search":"garcia"}'))<>2
    or public.billing_workspace(shop,branch,'invoice_notes') is distinct from '[]'::jsonb
    then raise exception 'Contrato o bandejas inválidos'; end if;
  intent:=jsonb_build_object('order',full_order,'balance',24,'expected_revision',0,'mode','full','key',gen_random_uuid(),
    'methods','[{"method":"cash","amount":"24.00"}]'::jsonb);
  foreach field in array array['expected_revision','mode'] loop
    begin
      perform public.internal_billing(shop,branch,'collect',intent-field);
      raise exception 'Se cobró sin %',field;
    exception when raise_exception then
      if sqlerrm not like 'Falta la revisión o el tipo de cobro%' then raise; end if;
    end;
  end loop;
  if exists(select from public.payments where order_id=full_order) then raise exception 'Se escribió tras un rechazo definitivo'; end if;
  receipt:=public.internal_billing(shop,branch,'collect',intent);
  if (receipt->>'amount')::numeric is distinct from 24::numeric or receipt->>'advance' is distinct from 'true'
    or public.internal_billing(shop,branch,'collect',intent) is distinct from receipt
    or (select count(*) from public.payments where order_id=full_order)<>1
    or (select count(*) from public.payment_items where payment_id=(receipt->>'id')::uuid)<>1
    or not exists(select from public.payment_receipts where payment_id=(receipt->>'id')::uuid)
    or exists(select from public.invoices where order_id=full_order)
    or (public.order_financial_statuses(shop,branch,array[full_order])->'rows'->0->>'balance')::numeric is distinct from 0::numeric
    then raise exception 'El anticipo RD$24 no dejó un solo recibo y saldo cero'; end if;

  perform public.internal_billing(shop,branch,'collect',intent||jsonb_build_object('order',ord,'mode','partial','key',gen_random_uuid(),
    'methods','[{"method":"cash","amount":"10.00"}]'::jsonb));
  result:=public.billing_workspace(shop,branch,'sales_indicators')->'currencies'->0;
  if (result->>'reserved')::numeric is distinct from 34::numeric or (result->>'recorded')::numeric is distinct from 2::numeric
    then raise exception 'Anticipos o conteo de cobros incorrectos'; end if;
  invoice:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ord,'revision',0,'condition','cash'))#>>'{}')::uuid;
  result:=public.billing_workspace(shop,branch,'invoice_queue','{"stage":"draft","condition":"cash"}')->0;
  if result->>'invoice' is distinct from invoice::text or (result->>'balance')::numeric is distinct from 14::numeric then raise exception 'Bandeja de borradores incorrecta'; end if;
  review:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ord,'invoice',invoice));
  perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',ord,'invoice',invoice,'review',review->>'review'));
  result:=public.billing_workspace(shop,branch,'invoice_queue','{"stage":"issued"}')->0;
  if (result->>'balance')::numeric is distinct from 14::numeric then raise exception 'Anticipo no descontado al emitir'; end if;
  receipt:=public.internal_billing(shop,branch,'collect',intent||jsonb_build_object('order',ord,'invoice',invoice,'balance',14,'key',gen_random_uuid(),
    'methods','[{"method":"cash","amount":"14.00"}]'::jsonb));
  result:=public.billing_workspace(shop,branch,'collection_context',jsonb_build_object('order',ord));
  if jsonb_array_length(result->'history') is distinct from 2 or result->'lines'->0->>'name' is distinct from 'Lavado'
    or jsonb_array_length(public.internal_billing(shop,branch,'sales_due','{}'))<>0
    or (public.billing_workspace(shop,branch,'invoice_metrics')->'currencies'->0->>'billed')::numeric is distinct from 24::numeric
    then raise exception 'Cobro final, historial o métricas incorrectos'; end if;
  perform set_config('request.jwt.claim.sub',operator_id::text,true);
  begin
    perform public.billing_workspace(shop,branch,'invoice_queue','{"stage":"issued"}');
    raise exception 'El operador accedió a facturación';
  exception when insufficient_privilege then null; end;
end $$;
rollback;
