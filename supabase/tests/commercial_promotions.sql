begin;
do $$
declare
  owner_key uuid:=gen_random_uuid(); cashier uuid:=gen_random_uuid(); stranger uuid:=gen_random_uuid();
  shop uuid; branch uuid; customer uuid; other_customer uuid; service_a uuid; service_b uuid; ord uuid; invoice_key uuid;
  auto_d uuid; low_d uuid; coupon_d uuid; manual_d uuid; winning uuid; lower_p uuid; campaign uuid; coupon_key uuid; generated uuid; tax_key uuid;
  approval jsonb; doc jsonb; issued jsonb; payload jsonb; saved jsonb; observed jsonb; inv public.invoices;
  today date:=(clock_timestamp() at time zone 'America/Santo_Domingo')::date;
  scope jsonb:='{"services":[],"categories":[],"branches":[],"customers":[],"lists":[]}';
  base_rule jsonb:='{"name":"Regla de prueba","kind":"fixed","value":"15","active":true,"stackable":false,"needs_approval":false,"usage_mode":"campaign"}';
  base_campaign jsonb;
begin
  insert into auth.users(id,email) values(owner_key,'promo-owner@example.invalid'),(cashier,'promo-cashier@example.invalid'),(stranger,'promo-other@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_key::text,true);
  shop:=public.create_laundry('Promociones de prueba','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  perform public.cash_command(shop,'open',public.cash_command(shop,'save',null,
    jsonb_build_object('name','Caja de pruebas','branch',branch)),jsonb_build_object('request',gen_random_uuid(),'fund',10000));
  insert into public.memberships(laundry_id,user_id,role) values(shop,cashier,'cashier');
  insert into public.customers(laundry_id,name) values(shop,'Primer cliente') returning id into customer;
  insert into public.customers(laundry_id,name) values(shop,'Segundo cliente') returning id into other_customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Planchado','pieza',50) returning id into service_a;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado','kg',50) returning id into service_b;
  insert into public.taxes(laundry_id,code,name,rate,effective_from) values(shop,'ITBIS','ITBIS',18,today) returning id into tax_key;
  insert into public.service_tax_rules(laundry_id,service_id,tax_id,classification,included)
    values(shop,service_a,tax_key,'taxable',true),(shop,service_b,null,'exempt',false);
  base_rule:=base_rule||jsonb_build_object('scope',scope);
  auto_d:=(public.manage_catalog_discount(shop,'save',null,base_rule||'{"name":"Beneficio mayor","needs_approval":true}')#>>'{}')::uuid;
  low_d:=(public.manage_catalog_discount(shop,'save',null,base_rule||'{"name":"Beneficio menor","value":"5"}')#>>'{}')::uuid;
  coupon_d:=(public.manage_catalog_discount(shop,'save',null,base_rule||'{"name":"Beneficio de cupón","value":"20"}')#>>'{}')::uuid;
  manual_d:=(public.manage_catalog_discount(shop,'save',null,base_rule||'{"name":"Descuento reutilizable","value":"3","usage_mode":"manual"}')#>>'{}')::uuid;
  base_campaign:=jsonb_build_object('name','Automática preferida','mode','automatic','starts_on',today-1,'ends_on',today+1,
    'weekdays',array[1,2,3,4,5,6,7],'status','active','priority',20,'discount_id',auto_d);
  winning:=(public.manage_catalog_campaign(shop,'promotion','save',null,base_campaign)#>>'{}')::uuid;
  lower_p:=(public.manage_catalog_campaign(shop,'promotion','save',null,base_campaign||
    jsonb_build_object('name','Automática secundaria','discount_id',low_d))#>>'{}')::uuid;
  campaign:=(public.manage_catalog_campaign(shop,'promotion','save',null,base_campaign||
    jsonb_build_object('name','Cupón inicial','mode','coupon','discount_id',coupon_d,'first_purchase',true,'total_limit',2,'customer_limit',1))#>>'{}')::uuid;
  coupon_key:=(public.manage_catalog_campaign(shop,'coupon','save',null,jsonb_build_object('promotion_id',campaign,'code',' hola-20 ',
    'customer_id',customer,'usage_limit',1))#>>'{}')::uuid;
  generated:=(public.manage_catalog_campaign(shop,'coupon','save',null,jsonb_build_object('promotion_id',campaign))#>>'{}')::uuid;
  if (select code from public.catalog_coupons where id=coupon_key) is distinct from 'HOLA-20'
    or not exists(select from public.catalog_coupons where id=generated and code like 'CUP-%') then raise exception 'Códigos incorrectos'; end if;
  begin
    perform public.manage_catalog_campaign(shop,'coupon','save',null,jsonb_build_object('promotion_id',campaign,'code','Hola-20'));
    raise exception 'Código normalizado duplicado';
  exception when raise_exception then if sqlerrm not like 'Ya existe un código%' then raise; end if; end;
  begin
    perform public.manage_catalog_campaign(shop,'coupon','save',null,jsonb_build_object('promotion_id',campaign,'ends_on',today+2));
    raise exception 'Cupón fuera de campaña';
  exception when raise_exception then if sqlerrm not like 'La vigencia del cupón%' then raise; end if; end;

  ord:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service_a,'quantity',1),jsonb_build_object('service_id',service_b,'quantity',1)));
  perform set_config('request.jwt.claim.sub',cashier::text,true);
  invoice_key:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ord,'revision',0,'condition','cash'))#>>'{}')::uuid;
  payload:=jsonb_build_object('order',ord,'invoice',invoice_key);
  approval:=public.internal_billing(shop,branch,'draft_review',payload);
  if approval#>>'{configured,0,promotion,id}' is distinct from winning::text
    or approval#>>'{configured,0,state}' is distinct from 'pending' or (approval->>'total')::numeric<>100 then
    raise exception 'Prioridad, beneficio o autorización automática incorrectos: %', approval; end if;
  begin
    perform public.internal_billing(shop,branch,'draft_coupon_apply',payload||jsonb_build_object('code','HOLA-20','review',approval->>'review'));
    raise exception 'Caja aplicó un cupón';
  exception when insufficient_privilege then null; end;
  begin
    perform public.internal_billing(shop,branch,'issue',payload||jsonb_build_object('review',approval->>'review'));
    raise exception 'Caja emitió con promoción pendiente';
  exception when raise_exception then if sqlerrm not like 'Autoriza o quita%' then raise; end if; end;

  perform set_config('request.jwt.claim.sub',owner_key::text,true);
  if (select count(*) from jsonb_array_elements(approval->'available_discounts'))<>0 then raise exception 'Caja recibió opciones manuales'; end if;
  approval:=public.internal_billing(shop,branch,'draft_review',payload);
  if jsonb_array_length(approval->'available_discounts')<>1 then raise exception 'Un descuento reservado a campañas quedó en selección directa'; end if;
  begin
    perform public.internal_billing(shop,branch,'draft_catalog_apply',payload||jsonb_build_object('discount',auto_d,'review',approval->>'review'));
    raise exception 'Beneficio de campaña aplicado directamente';
  exception when raise_exception then if sqlerrm not like 'El descuento ya está aplicado o no es elegible%' then raise; end if; end;
  approval:=public.internal_billing(shop,branch,'draft_catalog_apply',payload||jsonb_build_object('discount',manual_d,'review',approval->>'review'));
  if jsonb_array_length(approval->'configured')<>1 or approval#>>'{configured,0,id}' is distinct from manual_d::text then
    raise exception 'No se respetó la selección manual'; end if;
  begin
    perform public.internal_billing(shop,branch,'draft_coupon_apply',payload||jsonb_build_object('code','HOLA-20','review',approval->>'review'));
    raise exception 'No se detectó cupón incompatible';
  exception when raise_exception then if sqlerrm not like 'El cupón es incompatible%' then raise; end if; end;
  approval:=public.internal_billing(shop,branch,'draft_catalog_remove',payload||jsonb_build_object('discount',manual_d,'review',approval->>'review'));
  approval:=public.internal_billing(shop,branch,'draft_promotion_exclude',payload||jsonb_build_object('promotion',winning,'review',approval->>'review'));
  if approval#>>'{configured,0,promotion,id}' is distinct from lower_p::text or approval#>>'{excluded_promotions,0,id}' is distinct from winning::text then
    raise exception 'No se respetó la exclusión de la automática'; end if;

  select * into inv from public.invoices where id=invoice_key;
  update public.catalog_promotions set minimum_quantity=2 where id=campaign;
  observed:=nuvora_private.campaign_eligibility(inv,campaign,coupon_key,null,clock_timestamp());
  if observed->>'error' not like '%unidad compatible%' then raise exception 'Se mezclaron piezas y kilogramos'; end if;
  update public.catalog_promotions set minimum_quantity=1,minimum_amount=101 where id=campaign;
  if nuvora_private.campaign_eligibility(inv,campaign,coupon_key,null,clock_timestamp())->>'error' not like '%importe mínimo%' then raise exception 'Se omitió el mínimo monetario'; end if;
  update public.catalog_promotions set minimum_amount=99,weekdays=array[extract(isodow from today)::smallint],starts_at='22:00',ends_at='02:00' where id=campaign;
  if not (nuvora_private.campaign_eligibility(inv,campaign,coupon_key,null,(today+'14:00'::time) at time zone 'America/Santo_Domingo') ? 'error')
    or nuvora_private.campaign_eligibility(inv,campaign,coupon_key,null,((today+1)+'01:00'::time) at time zone 'America/Santo_Domingo') ? 'error' then
    raise exception 'Horario nocturno o día comercial incorrecto'; end if;
  update public.catalog_promotions set starts_at=null,ends_at=null where id=campaign;
  update public.catalog_coupons set customer_id=other_customer where id=coupon_key;
  if nuvora_private.campaign_eligibility(inv,campaign,coupon_key,null,clock_timestamp())->>'error' not like '%este cliente%' then raise exception 'Se omitió la restricción del cliente'; end if;
  update public.catalog_coupons set customer_id=customer where id=coupon_key;
  approval:=public.internal_billing(shop,branch,'draft_coupon_apply',payload||jsonb_build_object('code',' hola-20 ','review',approval->>'review'));
  if jsonb_array_length(approval->'configured')<>1 or approval#>>'{configured,0,promotion,coupon_code}' is distinct from 'HOLA-20'
    or (approval->>'total')::numeric<>80 or exists(select from public.promotion_redemptions where invoice_id=invoice_key) then
    raise exception 'Cupón o consumo provisional incorrecto'; end if;
  begin
    perform public.internal_billing(shop,branch,'draft_coupon_apply',payload||jsonb_build_object('code','HOLA-20','review',approval->>'review'));
    raise exception 'Cupón aplicado dos veces';
  exception when raise_exception then if sqlerrm not like 'Este beneficio ya está seleccionado%' then raise; end if; end;
  perform public.manage_catalog_campaign(shop,'coupon','toggle',coupon_key,'{"revision":1}');
  begin
    perform public.internal_billing(shop,branch,'issue',payload||jsonb_build_object('review',approval->>'review'));
    raise exception 'Una revisión obsoleta consumió el cupón';
  exception when raise_exception then if sqlerrm not like 'Los importes cambiaron%' then raise; end if; end;
  perform public.manage_catalog_campaign(shop,'coupon','toggle',coupon_key,'{"revision":2}');
  perform public.internal_billing(shop,branch,'collect',jsonb_build_object('order',ord,'balance',100,'expected_revision',0,'mode','partial',
    'key',gen_random_uuid(),'methods','[{"method":"cash","amount":"30.00"}]'::jsonb));
  approval:=public.internal_billing(shop,branch,'draft_review',payload);
  if (approval->>'tax')::numeric is distinct from 6.10 or (approval->>'advances')::numeric is distinct from 30::numeric then
    raise exception 'El cupón alteró el cálculo de impuestos o anticipos'; end if;
  issued:=public.internal_billing(shop,branch,'issue',payload||jsonb_build_object('review',approval->>'review'));
  if public.internal_billing(shop,branch,'issue',payload||jsonb_build_object('review',approval->>'review')) is distinct from issued
    or (select count(*) from public.promotion_redemptions where invoice_id=invoice_key)<>1 then raise exception 'Reintento duplicó el canje'; end if;
  saved:=public.internal_billing(shop,branch,'invoice',payload);
  if saved#>>'{configured_discounts,0,redeemed_at}' is null or (saved#>>'{configured_discounts,0,lines,0,amount}')::numeric<>10 then
    raise exception 'Snapshot de canje o reparto incorrecto'; end if;
  if (select sum(amount) from public.payment_allocations where invoice_id=invoice_key) is distinct from 30::numeric then
    raise exception 'El anticipo no se aplicó a la factura promocional'; end if;
  perform public.internal_billing(shop,branch,'credit_line',jsonb_build_object('invoice',invoice_key,'line',saved#>>'{lines,0,id}',
    'amount','5','reason','Crédito parcial de prueba','key',gen_random_uuid()));
  if exists(select from public.promotion_redemptions where invoice_id=invoice_key and reversed_at is not null) then
    raise exception 'Un crédito parcial liberó el cupón'; end if;
  perform public.manage_catalog_campaign(shop,'promotion','finish',campaign,'{"revision":1}');
  if public.internal_billing(shop,branch,'invoice',payload) is distinct from saved then raise exception 'Se alteró el documento histórico'; end if;
  update public.invoices set status='voided' where id=invoice_key;
  if not exists(select from public.promotion_redemptions where invoice_id=invoice_key and reversed_at is not null)
    or (select configured_discounts from public.invoices where id=invoice_key) is distinct from saved->'configured_discounts' then
    raise exception 'No se conservó el canje revertido'; end if;

  ord:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service_a,'quantity',1)));
  invoice_key:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ord,'revision',0,'condition','cash'))#>>'{}')::uuid;
  perform public.internal_billing(shop,branch,'draft_discard',jsonb_build_object('order',ord,'invoice',invoice_key));
  if exists(select from public.promotion_redemptions where invoice_id=invoice_key) then raise exception 'El borrador descartado consumió un uso'; end if;

  perform set_config('request.jwt.claim.sub',stranger::text,true);
  begin
    perform public.manage_catalog_campaign(shop,'coupon','list',null,'{}');
    raise exception 'Se expusieron cupones a otra lavandería';
  exception when insufficient_privilege then null; end;
  if has_function_privilege('anon','public.manage_catalog_campaign(uuid,text,text,uuid,jsonb)','execute') then raise exception 'Permiso anónimo'; end if;
end $$;
rollback;
