-- The fixture is committed so PostgreSQL can enforce transaction-level read-only mode.
begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid(); cashier uuid:=gen_random_uuid();
  shop uuid; branch uuid; second uuid; customer uuid; other_shop uuid; other_branch uuid;
  pieces uuid; kilos uuid; tax uuid; list uuid; fixed_rule uuid; pending_rule uuid; auto_rule uuid; coupon_rule uuid;
  auto_id uuid; promotion uuid; coupon_id uuid; exclusive_rule uuid; full_rule uuid; exclusive_id uuid; low_rule uuid;
  today date:=(clock_timestamp() at time zone 'America/Santo_Domingo')::date;
  rule jsonb:='{"name":"Beneficio de prueba","kind":"fixed","value":"5","active":true,"stackable":true,"needs_approval":false,"scope":{"services":[],"categories":[],"branches":[],"customers":[],"lists":[]}}';
  campaign jsonb;
begin
  insert into auth.users(id,email) values(owner_id,'integration-owner@example.invalid'),(outsider,'integration-other@example.invalid'),
    (cashier,'integration-cashier@example.invalid');
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  other_shop:=public.create_laundry('Integración ajena','DOP');
  select id into other_branch from public.branches where laundry_id=other_shop and is_main;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Integración comercial','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Segunda sede de integración') returning id into second;
  insert into public.memberships(laundry_id,user_id,role) values(shop,cashier,'cashier');
  customer:=public.customer_change(shop,null,null,null,'create','{"name":"Cliente integración","document_type":"cedula"}',false);
  insert into public.services(laundry_id,name,unit,price) values(shop,'Prenda de prueba','pieza',100) returning id into pieces;
  insert into public.services(laundry_id,name,unit,price,available_everywhere) values(shop,'Lavado de prueba','kg',40,false) returning id into kilos;
  insert into public.catalog_service_branches values(shop,kilos,branch);
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.taxes(laundry_id,code,name,rate,effective_from) values(shop,'ITBIS','ITBIS',18,today) returning id into tax;
  insert into public.service_tax_rules values(shop,pieces,tax,'taxable',true),(shop,kilos,tax,'taxable',false);
  list:=public.change_catalog_commercial(shop,'list',null,'{"code":"INT","name":"Convenio de prueba","active":true}');
  perform public.change_catalog_commercial(shop,'assignment',customer,jsonb_build_object('list_id',list));
  perform public.change_catalog_commercial(shop,'rate',null,jsonb_build_object('list_id',list,'branch_id',branch,'service_id',pieces,
    'price','80','valid_from',today,'active',true,'reason','Tarifa de integración'));
  fixed_rule:=(public.manage_catalog_discount(shop,'save',null,rule)#>>'{}')::uuid;
  pending_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"name":"Con autorización","needs_approval":true}')#>>'{}')::uuid;
  auto_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"name":"Por peso","kind":"percent","value":"20","usage_mode":"campaign"}'
    ||jsonb_build_object('scope',rule->'scope'||jsonb_build_object('services',array[kilos])))#>>'{}')::uuid;
  coupon_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"name":"Descuento por cupón","usage_mode":"both"}')#>>'{}')::uuid;
  campaign:=jsonb_build_object('name','Beneficio de integración','status','active','starts_on',today-1,'ends_on',today+1,'weekdays',array[1,2,3,4,5,6,7]);
  auto_id:=(public.manage_catalog_campaign(shop,'promotion','save',null,campaign||jsonb_build_object('discount_id',auto_rule,'mode','automatic',
    'first_purchase',true,'minimum_quantity','1.5','target_unit_id',(select unit_id from public.services where id=kilos)))#>>'{}')::uuid;
  promotion:=(public.manage_catalog_campaign(shop,'promotion','save',null,campaign||jsonb_build_object('discount_id',coupon_rule,'mode','coupon'))#>>'{}')::uuid;
  coupon_id:=(public.manage_catalog_campaign(shop,'coupon','save',null,jsonb_build_object('promotion_id',promotion,'code','INTEGRACION','usage_limit',1))#>>'{}')::uuid;
  exclusive_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"name":"Cupón exclusivo","usage_mode":"campaign","stackable":false}'
    ||jsonb_build_object('scope',rule->'scope'||jsonb_build_object('services',array[pieces])))#>>'{}')::uuid;
  exclusive_id:=(public.manage_catalog_campaign(shop,'promotion','save',null,campaign
    ||jsonb_build_object('name','Cupón exclusivo','discount_id',exclusive_rule,'mode','coupon'))#>>'{}')::uuid;
  perform public.manage_catalog_campaign(shop,'coupon','save',null,jsonb_build_object('promotion_id',exclusive_id,'code','EXCLUSIVO'));
  full_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"name":"Cortesía de prendas","kind":"percent","value":"100","usage_mode":"both"}'
    ||jsonb_build_object('scope',rule->'scope'||jsonb_build_object('services',array[pieces])))#>>'{}')::uuid;
  low_rule:=(public.manage_catalog_discount(shop,'save',null,rule||'{"name":"Promoción de menor prioridad","usage_mode":"campaign","stackable":false}'
    ||jsonb_build_object('scope',rule->'scope'||jsonb_build_object('services',array[pieces])))#>>'{}')::uuid;
  perform set_config('nuvora.integration',jsonb_build_object('owner',owner_id,'outsider',outsider,'cashier',cashier,
    'shop',shop,'branch',branch,'second',second,'foreign_branch',other_branch,'customer',customer,'pieces',pieces,'kilos',kilos,
    'fixed',fixed_rule,'pending',pending_rule,'auto',auto_id,'auto_rule',auto_rule,'full',full_rule,'low',low_rule,'coupon',coupon_id,'mixed',coupon_rule)::text,false);
end $$;
commit;

begin read only;
set local role authenticated;
do $$
declare
  f jsonb:=current_setting('nuvora.integration')::jsonb;
  shop uuid:=(f->>'shop')::uuid; branch uuid:=(f->>'branch')::uuid; customer uuid:=(f->>'customer')::uuid;
  lines jsonb:=jsonb_build_array(jsonb_build_object('service_id',f->>'pieces','quantity',2),jsonb_build_object('service_id',f->>'kilos','quantity',1.5));
  result jsonb; detail jsonb; extra_lines jsonb; reference jsonb;
begin
  perform set_config('request.jwt.claim.sub',f->>'owner',true);
  result:=public.simulate_catalog(shop,branch,customer,lines,array[(f->>'fixed')::uuid],array[' integracion ','INTEGRACION','NO-EXISTE']);
  if result#>>'{lines,0,source}' is distinct from 'customer_branch'
    or (result#>>'{lines,0,unit_price}')::numeric is distinct from 80::numeric
    or (result#>>'{lines,1,unit_price}')::numeric is distinct from 40::numeric
    or result#>>'{lines,0,included}' is distinct from 'true'
    or result#>>'{lines,1,included}' is distinct from 'false'
    or jsonb_array_length(result->'benefits')<>3
    or result#>>'{notices,0,reason}' is distinct from 'El cupón no existe' then
    raise exception 'Precio, condiciones, impuestos o cupón incorrectos: %',result;
  end if;
  perform set_config('nuvora.integration_expected',(result->'totals')::text,false);
  reference:=public.simulate_catalog(shop,branch,customer,lines,array[(f->>'mixed')::uuid],'{}');
  result:=public.simulate_catalog(shop,branch,customer,lines,array[(f->>'mixed')::uuid],array['INTEGRACION']);
  if result->'totals' is distinct from reference->'totals'
    or not exists(select 1 from jsonb_array_elements(result->'notices') n where n->>'reason'='El beneficio ya está seleccionado') then
    raise exception 'El descuento mixto se duplicó por combinar selección manual y cupón';
  end if;
  reference:=public.simulate_catalog(shop,branch,customer,lines,'{}','{}');
  result:=public.simulate_catalog(shop,branch,customer,lines,array[(f->>'auto_rule')::uuid],'{}');
  if result->'totals' is distinct from reference->'totals'
    or not exists(select 1 from jsonb_array_elements(result->'notices') n where n->>'selection_excluded'='true')
    or not exists(select 1 from jsonb_array_elements(result->'benefits') b where b->>'state'='applied' and b->>'promotion' is not null) then
    raise exception 'Una selección manual inválida bloqueó la promoción automática';
  end if;
  reference:=public.simulate_catalog(shop,branch,customer,lines,array[(f->>'fixed')::uuid],'{}');
  result:=public.simulate_catalog(shop,branch,customer,lines,array[(f->>'fixed')::uuid],array['EXCLUSIVO']);
  if result->'totals' is distinct from reference->'totals'
    or not exists(select 1 from jsonb_array_elements(result->'benefits') b where b->>'coupon'='EXCLUSIVO' and b->>'state'='incompatible') then
    raise exception 'El cupón incompatible suprimió beneficios válidos';
  end if;
  result:=public.simulate_catalog(shop,branch,customer,lines,array[(f->>'full')::uuid],array['EXCLUSIVO']);
  if (result#>>'{lines,0,total}')::numeric is distinct from 0::numeric
    or coalesce((result#>>'{lines,1,discount}')::numeric,0)<=0
    or not exists(select 1 from jsonb_array_elements(result->'benefits') b where b->>'coupon'='EXCLUSIVO' and b->>'state'='no_balance') then
    raise exception 'Una cortesía o un cupón sin saldo alteraron otra línea';
  end if;
  select jsonb_agg(lines->0) into extra_lines from generate_series(1,30);
  result:=public.simulate_catalog(shop,branch,customer,extra_lines,'{}','{}');
  if jsonb_array_length(result->'lines') is distinct from 30 then raise exception 'El simulador rechazó 30 líneas'; end if;
  begin
    perform public.simulate_catalog(shop,branch,customer,extra_lines||jsonb_build_array(lines->0),'{}','{}');
    raise exception 'Se aceptaron 31 líneas';
  exception when raise_exception then
    if sqlerrm not like 'Selecciona entre 1 y 30 líneas%' then raise; end if;
  end;
  begin
    perform public.simulate_catalog(shop,branch,customer,lines,array['00000000-0000-0000-0000-000000000099'::uuid],'{}');
    raise exception 'El descuento inexistente no fue rechazado';
  exception when raise_exception then
    if sqlerrm<>'Descuento no disponible' then raise; end if;
  end;
  result:=public.simulate_catalog(shop,branch,customer,lines,array[(f->>'pending')::uuid],'{}');
  if result#>>'{benefits,0,state}' is distinct from 'pending' or (result#>>'{benefits,0,amount}')::numeric<>0 then
    raise exception 'Se aplicó un descuento pendiente de autorización';
  end if;
  result:=public.simulate_catalog(shop,(f->>'second')::uuid,customer,lines,'{}','{}');
  if jsonb_array_length(result->'unavailable') is distinct from 1 then raise exception 'Se cotizó un servicio de otra sucursal'; end if;
  detail:=public.catalog_service_detail(shop,(f->>'pieces')::uuid,0);
  if jsonb_array_length(detail->'rates') is distinct from 1 or jsonb_array_length(detail->'history') is distinct from 1
    or detail#>>'{lists,0}' is distinct from 'Convenio de prueba' then raise exception 'Detalle incompleto: %',detail; end if;
  begin
    perform public.simulate_catalog(shop,(f->>'foreign_branch')::uuid,customer,lines,'{}','{}');
    raise exception 'Se permitió una sucursal ajena';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',f->>'cashier',true);
  begin
    perform public.simulate_catalog(shop,branch,customer,lines,'{}','{}');
    raise exception 'Se permitió simular a caja';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',f->>'outsider',true);
  begin
    perform public.catalog_service_detail(shop,(f->>'pieces')::uuid,0);
    raise exception 'Se consultó un servicio de otra lavandería';
  exception when insufficient_privilege then null; end;
end $$;
commit;

begin;
do $$
declare
  f jsonb:=current_setting('nuvora.integration')::jsonb;
  expected jsonb:=current_setting('nuvora.integration_expected')::jsonb;
  shop uuid:=(f->>'shop')::uuid; branch uuid:=(f->>'branch')::uuid; customer uuid:=(f->>'customer')::uuid;
  lines jsonb:=jsonb_build_array(jsonb_build_object('service_id',f->>'pieces','quantity',2),jsonb_build_object('service_id',f->>'kilos','quantity',1.5));
  ticket uuid; invoice uuid; context jsonb; review jsonb; result jsonb; simulated jsonb;
  expected_lines jsonb; actual_lines jsonb; new_customer uuid;
  day date:=(statement_timestamp() at time zone 'America/Santo_Domingo')::date; promo jsonb;
begin
  perform set_config('request.jwt.claim.sub',f->>'owner',true);
  if exists(select 1 from public.orders where laundry_id=shop)
    or exists(select 1 from public.invoices where laundry_id=shop)
    or exists(select 1 from public.promotion_redemptions where laundry_id=shop)
    or exists(select 1 from public.payments where laundry_id=shop) then raise exception 'La simulación dejó datos persistentes'; end if;
  select jsonb_agg(l||jsonb_build_object('quote_key',q.quote_key) order by ord)
    into lines from jsonb_array_elements(lines) with ordinality as line(l,ord)
    join public.quote_catalog_order(shop,branch,customer) q on q.id=(l->>'service_id')::uuid;
  ticket:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',lines);
  invoice:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ticket,'revision',0,'condition','cash'))#>>'{}')::uuid;
  context:=jsonb_build_object('order',ticket,'invoice',invoice);
  review:=public.internal_billing(shop,branch,'draft_review',context);
  review:=public.internal_billing(shop,branch,'draft_catalog_apply',context||jsonb_build_object('discount',f->>'fixed','review',review->>'review'));
  simulated:=public.simulate_catalog(shop,branch,customer,lines,array[(f->>'fixed')::uuid],array['EXCLUSIVO']);
  begin
    perform public.internal_billing(shop,branch,'draft_coupon_apply',context||jsonb_build_object('code','EXCLUSIVO','review',review->>'review'));
    raise exception 'Facturación aceptó el cupón incompatible';
  exception when raise_exception then
    if sqlerrm<>'El cupón es incompatible con los descuentos seleccionados' then raise; end if;
  end;
  if (review->>'total')::numeric is distinct from (simulated#>>'{totals,total}')::numeric then
    raise exception 'El simulador no coincide con el conjunto aceptado en Facturación';
  end if;
  review:=public.internal_billing(shop,branch,'draft_coupon_apply',context||jsonb_build_object('code','INTEGRACION','review',review->>'review'));
  if (review->>'total')::numeric is distinct from (expected->>'total')::numeric
    or (review->>'subtotal')::numeric is distinct from (expected->>'subtotal')::numeric
    or (review->>'tax')::numeric is distinct from (expected->>'tax')::numeric
    or (review->>'discount')::numeric is distinct from (expected->>'discount')::numeric then
    raise exception 'La simulación difiere de Facturación, esperado %, resultado %',expected,review;
  end if;
  simulated:=public.simulate_catalog(shop,branch,customer,lines,array[(f->>'fixed')::uuid],array['INTEGRACION']);
  select jsonb_agg(jsonb_build_array(l->'discount',l->'tax',l->'total') order by pos) into expected_lines
    from jsonb_array_elements(simulated->'lines') with ordinality a(l,pos);
  select jsonb_agg(jsonb_build_array(l->'discount',l->'tax',l->'total') order by pos) into actual_lines
    from jsonb_array_elements(review->'lines') with ordinality a(l,pos);
  if actual_lines is distinct from expected_lines then raise exception 'Distribución monetaria por línea distinta'; end if;
  perform public.internal_billing(shop,branch,'issue',context||jsonb_build_object('review',review->>'review'));
  result:=public.simulate_catalog(shop,branch,customer,lines,'{}',array['INTEGRACION']);
  if not exists(select 1 from jsonb_array_elements(result->'notices') n where n->>'reason' like '%agotado%')
    or not exists(select 1 from jsonb_array_elements(result->'notices') n where n->>'reason' like '%primera compra%') then
    raise exception 'El canje o la primera compra siguen disponibles tras emitir: %',result;
  end if;

  new_customer:=public.customer_change(shop,null,null,null,'create','{"name":"Cliente para prioridades","document_type":"cedula"}',false);
  promo:=jsonb_build_object('status','active','mode','automatic','starts_on',day-1,'ends_on',day+1,'weekdays',array[1,2,3,4,5,6,7]);
  perform public.manage_catalog_campaign(shop,'promotion','save',null,promo||jsonb_build_object('name','Primera cortesía','discount_id',f->>'full','priority',30));
  perform public.manage_catalog_campaign(shop,'promotion','save',null,promo||jsonb_build_object('name','Segunda exclusiva','discount_id',f->>'low','priority',20));
  simulated:=public.simulate_catalog(shop,branch,new_customer,lines,'{}','{}');
  select jsonb_agg((l-'quote_key')||jsonb_build_object('quote_key',q.quote_key) order by ord)
    into lines from jsonb_array_elements(lines) with ordinality as line(l,ord)
    join public.quote_catalog_order(shop,branch,new_customer) q on q.id=(l->>'service_id')::uuid;
  ticket:=public.create_branch_order(shop,branch,new_customer,now()+interval '1 day','normal','',lines);
  invoice:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ticket,'revision',0,'condition','cash'))#>>'{}')::uuid;
  review:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ticket,'invoice',invoice));
  if jsonb_array_length(simulated->'benefits') is distinct from 2 or jsonb_array_length(review->'configured') is distinct from 2
    or (simulated#>>'{lines,0,total}')::numeric is distinct from 0::numeric
    or (simulated#>>'{totals,total}')::numeric is distinct from (review->>'total')::numeric
    or not exists(select 1 from jsonb_array_elements(simulated->'notices') n where n->>'name'='Segunda exclusiva' and n->>'reason'='No queda saldo elegible') then
    raise exception 'Selección diferente para tres prioridades con la segunda sin saldo';
  end if;
end $$;
rollback;
