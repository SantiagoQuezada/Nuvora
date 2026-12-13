begin;
do $$
declare
  actor uuid:=gen_random_uuid();
  shop uuid; branch uuid; customer uuid; pieces uuid; kilos uuid; kilogram_unit uuid; piece_unit uuid;
  manual_rule uuid; mixed_rule uuid; full_rule uuid; tiny_rule uuid; coupon_rule uuid; unit_rule uuid;
  manual_p uuid; mixed_p uuid; full_p uuid; tiny_p uuid; coupon_p uuid; unit_p uuid; voucher uuid;
  ticket uuid; document uuid; review jsonb; context jsonb; original jsonb; details jsonb; inv public.invoices;
  today date:=(clock_timestamp() at time zone 'America/Santo_Domingo')::date;
  rule jsonb:='{"name":"Descuento de prueba","kind":"percent","value":"10","active":true,"stackable":true,"needs_approval":false,
    "scope":{"services":[],"categories":[],"branches":[],"customers":[],"lists":[]}}';
  p jsonb;
begin
  insert into auth.users(id,email) values(actor,'promo-close@example.invalid');
  perform set_config('request.jwt.claim.sub',actor::text,true);
  shop:=public.create_laundry('Cierre de promociones','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.customers(laundry_id,name) values(shop,'Cliente de prueba') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Prenda','pieza',40) returning id,unit_id into pieces,piece_unit;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado','kg',50) returning id,unit_id into kilos,kilogram_unit;

  manual_rule:=(public.manage_catalog_discount(shop,'save',null,rule)#>>'{}')::uuid;
  mixed_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"usage_mode":"both"}')#>>'{}')::uuid;
  full_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"usage_mode":"campaign","value":"100"}')#>>'{}')::uuid;
  tiny_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"usage_mode":"campaign","needs_approval":true}')#>>'{}')::uuid;
  coupon_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"usage_mode":"campaign","needs_approval":true,"stackable":false}')#>>'{}')::uuid;
  unit_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"usage_mode":"campaign"}')#>>'{}')::uuid;
  p:=jsonb_build_object('name','Campaña de prueba','mode','coupon','status','active','starts_on',today-1,'ends_on',today+1,'weekdays',array[1,2,3,4,5,6,7]);
  manual_p:=(public.manage_catalog_campaign(shop,'promotion','save',null,p||jsonb_build_object('discount_id',manual_rule))#>>'{}')::uuid;
  mixed_p:=(public.manage_catalog_campaign(shop,'promotion','save',null,p||jsonb_build_object('discount_id',mixed_rule))#>>'{}')::uuid;
  coupon_p:=(public.manage_catalog_campaign(shop,'promotion','save',null,p||jsonb_build_object('discount_id',coupon_rule))#>>'{}')::uuid;
  voucher:=(public.manage_catalog_campaign(shop,'coupon','save',null,jsonb_build_object('promotion_id',coupon_p,'code','SIN-SALDO','usage_limit',1))#>>'{}')::uuid;
  perform public.manage_catalog_campaign(shop,'coupon','save',null,jsonb_build_object('promotion_id',mixed_p,'code','MIXTO'));
  full_p:=(public.manage_catalog_campaign(shop,'promotion','save',null,p||jsonb_build_object('discount_id',full_rule,'mode','automatic','priority',100))#>>'{}')::uuid;
  tiny_p:=(public.manage_catalog_campaign(shop,'promotion','save',null,p||jsonb_build_object('discount_id',tiny_rule,'mode','automatic','priority',2))#>>'{}')::uuid;
  unit_p:=(public.manage_catalog_campaign(shop,'promotion','save',null,p||jsonb_build_object('discount_id',unit_rule,'minimum_quantity','1','target_unit_id',kilogram_unit))#>>'{}')::uuid;

  if not exists(select 1 from jsonb_array_elements(public.manage_catalog_campaign(shop,'promotion','list',null,'{}')) x
    where x->>'id'=manual_p::text and x->>'commercial_state'='manual_only' and x->>'discount_usage_mode'='manual') then
    raise exception 'Vincular una campaña cambió silenciosamente el uso manual'; end if;
  perform public.manage_catalog_campaign(shop,'promotion','finish',manual_p,'{"revision":1}');

  ticket:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',pieces,'quantity',2),jsonb_build_object('service_id',kilos,'quantity',0.75)));
  document:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ticket,'revision',0,'condition','cash'))#>>'{}')::uuid;
  context:=jsonb_build_object('order',ticket,'invoice',document);
  review:=public.internal_billing(shop,branch,'draft_review',context);
  if jsonb_array_length(review->'configured')<>1 or review#>>'{configured,0,promotion,id}' is distinct from full_p::text
    or (review->>'total')::numeric is distinct from 0::numeric then raise exception 'La segunda promoción agotada quedó pendiente'; end if;
  if jsonb_array_length(review->'available_discounts')<>2 then raise exception 'La modalidad manual, exclusiva o mixta quedó mal filtrada'; end if;
  review:=public.internal_billing(shop,branch,'draft_catalog_apply',context||jsonb_build_object('discount',mixed_rule,'review',review->>'review'));
  begin
    perform public.internal_billing(shop,branch,'draft_coupon_apply',context||jsonb_build_object('review',review->>'review','code','MIXTO'));
    raise exception 'Beneficio mixto aplicado dos veces';
  exception when raise_exception then if sqlerrm not like 'Este beneficio ya está seleccionado%' then raise; end if; end;
  review:=public.internal_billing(shop,branch,'draft_catalog_remove',context||jsonb_build_object('discount',mixed_rule,'review',review->>'review'));
  review:=public.internal_billing(shop,branch,'draft_discount',context||'{"kind":"percent","value":"100","reason":"Cortesía autorizada de prueba"}');
  review:=public.internal_billing(shop,branch,'draft_coupon_apply',context||jsonb_build_object('code','SIN-SALDO','review',review->>'review'));
  if jsonb_array_length(review->'configured')<>1 or review#>>'{configured,0,state}' is distinct from 'no_balance'
    or review#>>'{configured,0,authorized_by}' is not null then raise exception 'El cupón de valor cero desapareció o solicitó autorización'; end if;
  perform public.internal_billing(shop,branch,'issue',context||jsonb_build_object('review',review->>'review'));
  original:=public.internal_billing(shop,branch,'invoice',context);
  if (original->>'total')::numeric is distinct from 0::numeric
    or exists(select 1 from public.promotion_redemptions where invoice_id=document) then raise exception 'El cupón sin saldo consumió un uso'; end if;

  perform public.manage_catalog_campaign(shop,'promotion','toggle',full_p,'{"revision":1}');
  perform public.manage_catalog_discount(shop,'save',tiny_rule,rule||'{"revision":1,"usage_mode":"campaign","value":"0.01","needs_approval":true}'||
    jsonb_build_object('scope',rule->'scope'||jsonb_build_object('services',array[kilos])));
  ticket:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',pieces,'quantity',2),jsonb_build_object('service_id',kilos,'quantity',0.75)));
  document:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ticket,'revision',0,'condition','cash'))#>>'{}')::uuid;
  review:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ticket,'invoice',document));
  if review->'configured' is not null then raise exception 'Un beneficio redondeado a cero solicitó autorización'; end if;
  select * into inv from public.invoices where id=document;
  if nuvora_private.campaign_eligibility(inv,unit_p,voucher,null,clock_timestamp())->>'error' is distinct from 'El cupón no existe' then
    raise exception 'Se aceptó un cupón de otra campaña'; end if;
  perform public.manage_catalog_campaign(shop,'coupon','save',null,jsonb_build_object('promotion_id',unit_p,'code','EN-KILOS'));
  select id into voucher from public.catalog_coupons where laundry_id=shop and code='EN-KILOS';
  if nuvora_private.campaign_eligibility(inv,unit_p,voucher,null,clock_timestamp())->>'error' not like '%unidad compatible%' then
    raise exception 'Se combinaron dos piezas con una cantidad en kg'; end if;
  begin
    perform public.manage_catalog_campaign(shop,'promotion','save',unit_p,p||
      jsonb_build_object('revision',1,'discount_id',unit_rule,'minimum_quantity','1.5','target_unit_id',piece_unit));
    raise exception 'Se aceptó una fracción en una unidad entera';
  exception when raise_exception then if sqlerrm not like 'La cantidad mínima debe respetar%' then raise; end if; end;
  perform public.manage_catalog_campaign(shop,'promotion','save',unit_p,p||
    jsonb_build_object('revision',1,'discount_id',unit_rule,'minimum_quantity','0.75','target_unit_id',kilogram_unit));
  details:=nuvora_private.campaign_eligibility(inv,unit_p,voucher,null,clock_timestamp());
  if details ? 'error' or details#>>'{conditions,target_unit_id}' is distinct from kilogram_unit::text
    or (details#>>'{conditions,eligible_quantity}')::numeric is distinct from 0.75 then raise exception 'Unidad histórica o snapshot incorrecto'; end if;
  update public.order_items set commercial_price=commercial_price-'unit_id' where order_id=ticket and service_id=kilos;
  if nuvora_private.campaign_eligibility(inv,unit_p,voucher,null,clock_timestamp())->>'error' not like '%unidad compatible%' then
    raise exception 'Se inventó una unidad específica para una línea anterior'; end if;
  perform public.manage_catalog_campaign(shop,'promotion','save',unit_p,p||
    jsonb_build_object('revision',2,'discount_id',unit_rule,'minimum_quantity','2','target_unit_id',null));
  if nuvora_private.campaign_eligibility(inv,unit_p,voucher,null,clock_timestamp()) ? 'error' then raise exception 'La agrupación histórica dejó de funcionar'; end if;

  if has_column_privilege('authenticated','public.invoices','status','update') then raise exception 'La aplicación puede anular saltándose el flujo financiero'; end if;
  begin
    perform public.internal_billing(shop,branch,'void_invoice',jsonb_build_object('invoice',document,'order',ticket));
    raise exception 'Se encontró un flujo de anulación formal que debe probarse';
  exception when raise_exception then if sqlerrm<>'Operación desconocida' then raise; end if; end;

  update public.catalog_promotions set total_limit=1 where id=unit_p;
  context:=jsonb_build_object('order',ticket,'invoice',document);
  review:=public.internal_billing(shop,branch,'draft_review',context);
  review:=public.internal_billing(shop,branch,'draft_coupon_apply',context||jsonb_build_object('code','EN-KILOS','review',review->>'review'));
  perform public.internal_billing(shop,branch,'issue',context||jsonb_build_object('review',review->>'review'));
  if not exists(select 1 from jsonb_array_elements(public.manage_catalog_campaign(shop,'coupon','list',null,'{}')) x
    where x->>'id'=voucher::text and x->>'commercial_state'='exhausted') then raise exception 'El cupón agotado sigue disponible'; end if;
  if not exists(select 1 from jsonb_array_elements(public.manage_catalog_campaign(shop,'promotion','list',null,'{}')) x
    where x->>'id'=unit_p::text and x->>'commercial_state'='exhausted') then raise exception 'La campaña agotada sigue disponible'; end if;
end $$;
rollback;
