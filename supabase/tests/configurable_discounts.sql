begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); stranger uuid:=gen_random_uuid(); cashier uuid:=gen_random_uuid();
  shop uuid; other_shop uuid; branch uuid; customer uuid; other_customer uuid; service_a uuid; service_b uuid;
  category_id uuid; list_id uuid; tax_id uuid;
  discount_a uuid; discount_b uuid; exclusive_id uuid; copy_id uuid;
  sale uuid; invoice_key uuid; context jsonb; review jsonb; original jsonb;
  service_quote text; base_scope jsonb:='{"services":[],"categories":[],"branches":[],"customers":[],"lists":[]}';
  config jsonb; option jsonb; discount_change jsonb; changes integer;
  today date:=(statement_timestamp() at time zone 'America/Santo_Domingo')::date;
begin
  insert into auth.users(id,email) values(owner_id,'discount-owner@example.invalid'),
    (stranger,'discount-stranger@example.invalid'),(cashier,'discount-cashier@example.invalid');
  perform set_config('request.jwt.claim.sub',stranger::text,true);
  other_shop:=public.create_laundry('Otro catálogo','DOP');
  insert into public.customers(laundry_id,name) values(other_shop,'Cliente exterior') returning id into other_customer;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Descuentos de prueba','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  perform public.cash_command(shop,'open',public.cash_command(shop,'save',null,
    jsonb_build_object('name','Caja de pruebas','branch',branch)),jsonb_build_object('request',gen_random_uuid(),'fund',10000));
  insert into public.memberships(laundry_id,user_id,role) values(shop,cashier,'cashier');
  insert into public.customers(laundry_id,name) values(shop,'Convenio') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado','pieza',100) returning id,services.category_id into service_a,category_id;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Planchado','pieza',50) returning id into service_b;
  insert into public.taxes(laundry_id,code,name,rate,effective_from) values(shop,'ITBIS','ITBIS',18,today) returning id into tax_id;
  insert into public.service_tax_rules(laundry_id,service_id,tax_id,classification,included)
    values(shop,service_a,tax_id,'taxable',true),(shop,service_b,null,'exempt',false);
  set local role authenticated;
  list_id:=public.change_catalog_commercial(shop,'list',null,'{"code":"VIP","name":"Convenio","active":true}');
  perform public.change_catalog_commercial(shop,'assignment',customer,jsonb_build_object('list_id',list_id));
  perform public.change_catalog_commercial(shop,'rate',null,jsonb_build_object('list_id',list_id,'service_id',service_a,
    'price','80','valid_from',today,'active',true,'reason','Precio del convenio'));
  select q.quote_key into service_quote from public.quote_catalog_order(shop,branch,customer) q where q.id=service_a;
  sale:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service_a,'quantity',1,'quote_key',service_quote),jsonb_build_object('service_id',service_b,'quantity',1)));
  perform public.internal_billing(shop,branch,'collect',jsonb_build_object('order',sale,'balance',130,'expected_revision',0,'mode','partial',
    'key',gen_random_uuid(),'methods','[{"method":"cash","amount":"30.00"}]'::jsonb));
  invoice_key:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',sale,'revision',0,'condition','credit','due',today+1))#>>'{}')::uuid;
  context:=jsonb_build_object('order',sale,'invoice',invoice_key);

  config:='{"name":"Convenio combinado","kind":"percent","value":"10","maximum_amount":"5","minimum_amount":"70","active":true,"stackable":true,"needs_approval":true}'::jsonb||
    jsonb_build_object('scope',jsonb_build_object('services',array[service_a],'categories',array[category_id],
      'branches',array[branch],'customers',array[customer],'lists',array[list_id]));
  discount_a:=(public.manage_catalog_discount(shop,'save',null,config)#>>'{}')::uuid;
  discount_b:=(public.manage_catalog_discount(shop,'save',null,config||'{"name":"Monto por planchado","kind":"fixed","value":"75","maximum_amount":null,"minimum_amount":"0","needs_approval":false}'||
    jsonb_build_object('scope',base_scope||jsonb_build_object('services',array[service_b])))#>>'{}')::uuid;
  exclusive_id:=(public.manage_catalog_discount(shop,'save',null,config||'{"name":"Único","stackable":false,"needs_approval":false}'||
    jsonb_build_object('scope',base_scope))#>>'{}')::uuid;
  perform public.manage_catalog_discount(shop,'save',null,config||jsonb_build_object('name','Futuro','starts_on',today+1,'scope',base_scope));
  perform public.manage_catalog_discount(shop,'save',null,config||jsonb_build_object('name','Vencido','ends_on',today-1,'scope',base_scope));
  perform public.manage_catalog_discount(shop,'save',null,config||'{"name":"Mínimo imposible","minimum_amount":"81"}');
  perform public.manage_catalog_discount(shop,'save',null,config||jsonb_build_object('name','Intersección vacía',
    'scope',config->'scope'||jsonb_build_object('services',array[service_b])));
  copy_id:=(public.manage_catalog_discount(shop,'duplicate',discount_a,'{"revision":1}')#>>'{}')::uuid;
  if not exists(select from jsonb_array_elements(public.manage_catalog_discount(shop,'list',null,'{}')) a
    where a->>'id'=copy_id::text and a->>'active'='false' and a->'scope'=config->'scope')
    then raise exception 'La copia no conservó condiciones y alcance'; end if;
  begin
    perform public.manage_catalog_discount(shop,'save',null,config||jsonb_build_object('scope',base_scope||jsonb_build_object('customers',array[other_customer])));
    raise exception 'Se aceptó un cliente de otra lavandería';
  exception when raise_exception then if sqlerrm not like 'El alcance contiene%' then raise; end if; end;
  begin
    perform public.manage_catalog_discount(shop,'save',null,config||'{"value":"101"}');
    raise exception 'Se aceptó más de 100 por ciento';
  exception when check_violation then null; end;

  review:=public.internal_billing(shop,branch,'draft_review',context);
  if jsonb_array_length(review->'available_discounts')<>3 or (review->>'total')::numeric<>130
    or (review->>'advances')::numeric<>30 or review->>'condition'<>'credit' then
    raise exception 'Opciones iniciales, importe, anticipo o crédito incorrectos: %',review; end if;
  review:=public.internal_billing(shop,branch,'draft_catalog_apply',context||jsonb_build_object('discount',exclusive_id,'review',review->>'review'));
  begin
    perform public.internal_billing(shop,branch,'draft_discount',context||'{"kind":"fixed","value":"1","reason":"No acumulable"}');
    raise exception 'Se permitió un manual con un descuento no acumulable';
  exception when raise_exception then if sqlerrm not like 'Quita el descuento no acumulable%' then raise; end if; end;
  review:=public.internal_billing(shop,branch,'draft_catalog_remove',context||jsonb_build_object('discount',exclusive_id,'review',review->>'review'));
  review:=public.internal_billing(shop,branch,'draft_discount',context||jsonb_build_object('line',review->'lines'->1->>'id','kind','fixed','value','1','reason','Ajuste de un peso'));
  review:=public.internal_billing(shop,branch,'draft_catalog_apply',context||jsonb_build_object('discount',discount_b,'value',9999,'review',review->>'review'));
  review:=public.internal_billing(shop,branch,'draft_catalog_apply',context||jsonb_build_object('discount',discount_a,'review',review->>'review'));
  if review->'configured'->0->>'state'<>'pending' or (review->'configured'->1->>'amount')::numeric<>49 then
    raise exception 'El fijo excedió el importe elegible o faltó la aprobación'; end if;
  begin
    perform public.internal_billing(shop,branch,'draft_catalog_apply',context||jsonb_build_object('discount',discount_a,'review',review->>'review'));
    raise exception 'Se aplicó un descuento dos veces';
  exception when raise_exception then if sqlerrm not like 'El descuento ya está aplicado%' then raise; end if; end;
  begin
    perform public.internal_billing(shop,branch,'issue',context||jsonb_build_object('review',review->>'review'));
    raise exception 'Se emitió un descuento pendiente';
  exception when raise_exception then if sqlerrm not like 'Autoriza o quita%' then raise; end if; end;

  perform set_config('request.jwt.claim.sub',cashier::text,true);
  begin
    perform public.internal_billing(shop,branch,'draft_catalog_authorize',context||jsonb_build_object('discount',discount_a,'review',review->>'review'));
    raise exception 'Caja autorizó un descuento';
  exception when insufficient_privilege then null; end;
  begin
    perform public.internal_billing(shop,branch,'draft_discount',context||'{"kind":"fixed","value":"1","reason":"Descuento manual"}');
    raise exception 'Caja eludió la autorización con descuento manual';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  review:=public.internal_billing(shop,branch,'draft_catalog_authorize',context||jsonb_build_object('discount',discount_a,'review',review->>'review'));
  if (review->>'total')::numeric<>75 or (review->>'tax')::numeric<>11.44 or (review->>'discount')::numeric<>55
    or (review->'configured'->0->>'amount')::numeric<>5 or review->'configured'->0->>'authorized_by'<>owner_id::text
    then raise exception 'Descuento, impuesto incluido, tope o actor incorrectos: %',review; end if;

  discount_change:=config||'{"revision":1,"value":"12"}';
  perform public.manage_catalog_discount(shop,'save',discount_a,discount_change);
  begin
    perform public.internal_billing(shop,branch,'issue',context||jsonb_build_object('review',review->>'review'));
    raise exception 'Se emitió con una revisión anterior';
  exception when raise_exception then if sqlerrm not like 'Los importes cambiaron%' then raise; end if; end;
  review:=public.internal_billing(shop,branch,'draft_review',context);
  if review->'configured'->0->>'state'<>'pending' then raise exception 'La autorización quedó válida para otra revisión'; end if;
  review:=public.internal_billing(shop,branch,'draft_catalog_authorize',context||jsonb_build_object('discount',discount_a,'review',review->>'review'));
  perform public.internal_billing(shop,branch,'issue',context||jsonb_build_object('review',review->>'review'));
  original:=public.internal_billing(shop,branch,'invoice',context);
  if original->'configured_discounts'->0->>'value'<>'12' or original->'configured_discounts'->0->>'code' is null
    or (original->'configured_discounts'->0->>'amount')::numeric<>5
    or original->'configured_discounts'->0->'scope' is distinct from '{"services":true,"categories":true,"branches":true,"customers":true,"lists":true}'::jsonb
    then raise exception 'Se perdió el detalle histórico'; end if;
  perform public.manage_catalog_discount(shop,'toggle',discount_a,'{"revision":2}');
  if public.internal_billing(shop,branch,'invoice',context) is distinct from original then raise exception 'Cambió la factura emitida'; end if;
  reset role;
  if (select sum(amount) from public.payment_allocations where invoice_id=invoice_key)<>30 then raise exception 'No se aplicó el anticipo histórico'; end if;
  if (select count(*) from public.catalog_discount_history h join public.audit_log a on a.id=h.audit_id where discount_id=discount_a and a.actor_id=owner_id)<>3
    then raise exception 'Historial incompleto'; end if;

  set local role authenticated;
  perform set_config('request.jwt.claim.sub',stranger::text,true);
  begin
    perform public.manage_catalog_discount(shop,'list',null,'{}');
    raise exception 'Otra lavandería pudo leer descuentos';
  exception when insufficient_privilege then null; end;
  if has_function_privilege('anon','public.manage_catalog_discount(uuid,text,uuid,jsonb)','execute') then raise exception 'Permiso anónimo'; end if;
end $$;
rollback;
