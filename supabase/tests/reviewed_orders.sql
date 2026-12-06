begin;
do $$
declare
  actor uuid:=gen_random_uuid(); cashier uuid:=gen_random_uuid();
  shop uuid; branch uuid; first_client uuid; second_client uuid; first_service uuid; second_service uuid;
  ord uuid; another uuid; draft uuid; old_draft uuid; credit_line uuid;
  review jsonb; intent jsonb; receipt jsonb; financial jsonb;
  due date:=(now() at time zone 'America/Santo_Domingo')::date+30;
  promised timestamptz:=now()+interval '2 days';
begin
  insert into auth.users(id,email) values(actor,'order-review@example.invalid'),(cashier,'cashier-review@example.invalid');
  perform set_config('request.jwt.claim.sub',actor::text,true);
  shop:=public.create_laundry('Verificación de órdenes','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.memberships(laundry_id,user_id,role) values(shop,cashier,'cashier');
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
  perform public.edit_item_order(shop,ord,0,second_client,promised,'normal','',jsonb_build_array(jsonb_build_object('service_id',first_service,'quantity',1)));
  if exists(select from public.invoices where id=old_draft) or not exists(select from public.billing_events where entity_id=old_draft and action='invoice_draft_discarded')
    then raise exception 'No se descartó el borrador con auditoría'; end if;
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
    or (financial->>'can_edit')::boolean then raise exception 'Resumen parcial incorrecto'; end if;
  perform public.internal_billing(shop,branch,'collect',jsonb_build_object('order',ord,'invoice',draft,'expected_revision',2,
    'mode','full','key',gen_random_uuid(),'balance',1500,'methods','[{"method":"cash","amount":"1500"}]'::jsonb));
  financial:=public.order_financial_statuses(shop,branch,array[ord])->'rows'->0;
  if financial->>'financial_status'<>'settled' or (financial->>'balance')::numeric<>0
    or (financial->>'applied')::numeric<>2000 then raise exception 'Resumen de liquidación incorrecto'; end if;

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
end $$;
rollback;
