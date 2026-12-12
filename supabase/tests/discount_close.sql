begin;
do $$
declare
  owner_key uuid:=gen_random_uuid(); administrator uuid:=gen_random_uuid();
  shop uuid; branch uuid; customer uuid; service_a uuid; service_b uuid; group_a uuid; group_b uuid;
  list_a uuid; list_b uuid; ticket uuid; legacy_ticket uuid; invoice_key uuid; legacy_invoice uuid;
  rule_a uuid; rule_b uuid; rule_stale uuid; legacy_context jsonb; context jsonb; review jsonb; stored jsonb;
  service_quote text; commercial jsonb; line jsonb; current_version integer;
  base_scope jsonb:='{"services":[],"categories":[],"branches":[],"customers":[],"lists":[]}';
  spec jsonb:='{"name":"Dos centavos","kind":"fixed","value":"0.02","active":true,"stackable":true,"needs_approval":false}';
  today date:=(clock_timestamp() at time zone 'America/Santo_Domingo')::date;
begin
  insert into auth.users(id,email) values(owner_key,'close-owner@example.invalid'),(administrator,'close-admin@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_key::text,true);
  shop:=public.create_laundry('Cierre de descuentos','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.memberships(laundry_id,user_id,role) values(shop,administrator,'manager');
  insert into public.customers(laundry_id,name) values(shop,'Cliente de prueba') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Prenda A','pieza',33.33) returning id,category_id into service_a,group_a;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Prenda B','pieza',66.67) returning id into service_b;
  select id into group_b from public.catalog_categories where laundry_id=shop and id<>group_a order by id limit 1;

  list_a:=(public.change_catalog_commercial(shop,'list',null,'{"code":"LA","name":"Lista A","active":true}'));
  list_b:=(public.change_catalog_commercial(shop,'list',null,'{"code":"LB","name":"Lista B","active":true}'));
  perform public.change_catalog_commercial(shop,'assignment',customer,jsonb_build_object('list_id',list_a));
  line:=jsonb_build_object('service_id',service_a,'quantity',1);
  ticket:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',jsonb_build_array(line,jsonb_build_object('service_id',service_b,'quantity',1)));
  legacy_ticket:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',jsonb_build_array(line));
  select commercial_price into commercial from public.order_items where order_id=ticket and position=1;
  if commercial->>'assigned_list_id' is distinct from list_a::text or commercial->>'list_id' is not null
    or commercial->>'category_id' is distinct from group_a::text then raise exception 'Falta el contexto comercial de la línea'; end if;
  -- Model a phase-2 line with no stored category or list assignment.
  update public.order_items set commercial_price=commercial_price-'category_id'-'assigned_list_id' where order_id=legacy_ticket;

  perform public.change_catalog_commercial(shop,'assignment',customer,jsonb_build_object('list_id',list_b,'previous_list_id',list_a));
  update public.services set category_id=group_b where id in (service_a,service_b);

  rule_a:=(public.manage_catalog_discount(shop,'save',null,spec||jsonb_build_object('scope',
    base_scope||jsonb_build_object('categories',array[group_a],'lists',array[list_a])))#>>'{}')::uuid;
  rule_b:=(public.manage_catalog_discount(shop,'save',null,spec||jsonb_build_object('name','Total de cortesía','kind','percent','value','100',
    'needs_approval',true,'scope',base_scope))#>>'{}')::uuid;
  rule_stale:=(public.manage_catalog_discount(shop,'save',null,spec||jsonb_build_object('name','Solo hoy','ends_on',today,'scope',
    base_scope||jsonb_build_object('categories',array[group_b],'lists',array[list_b])))#>>'{}')::uuid;

  invoice_key:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ticket,'revision',0,'condition','cash'))#>>'{}')::uuid;
  context:=jsonb_build_object('order',ticket,'invoice',invoice_key);
  review:=public.internal_billing(shop,branch,'draft_review',context);
  if jsonb_array_length(review->'available_discounts')<>2 or (review->>'total')::numeric<>100 then raise exception 'Cambió la elegibilidad histórica o el precio original'; end if;
  review:=public.internal_billing(shop,branch,'draft_catalog_apply',context||jsonb_build_object('discount',rule_a,'review',review->>'review'));
  review:=public.internal_billing(shop,branch,'draft_catalog_apply',context||jsonb_build_object('discount',rule_b,'review',review->>'review'));
  perform set_config('request.jwt.claim.sub',administrator::text,true);
  review:=public.internal_billing(shop,branch,'draft_catalog_authorize',context||jsonb_build_object('discount',rule_b,'review',review->>'review'));
  if (review->>'total')::numeric is distinct from 0::numeric or (review#>>'{configured,0,lines,0,amount}')::numeric is distinct from 0.01
    or (review#>>'{configured,0,lines,1,amount}')::numeric is distinct from 0.01
    or (review#>>'{configured,1,lines,0,amount}')::numeric is distinct from 33.32
    or (review#>>'{configured,1,lines,1,amount}')::numeric is distinct from 66.66
    or review#>>'{configured,0,lines,0,category_source}' is distinct from 'order'
    or review#>>'{configured,0,restrictions,lists,0}' is distinct from list_a::text
    or review#>>'{configured,1,authorized_by}' is distinct from administrator::text then
    raise exception 'Distribución, contexto o autorización incorrectos'; end if;
  perform set_config('request.jwt.claim.sub',owner_key::text,true);
  begin
    perform nuvora_private.issue_invoice(shop,ticket,invoice_key);
    raise exception 'Emisión antigua omitió el token';
  exception when raise_exception then if sqlerrm not like 'Los importes cambiaron%' then raise; end if; end;
  update public.memberships set active=false where laundry_id=shop and user_id=administrator;
  begin
    perform public.internal_billing(shop,branch,'issue',context||jsonb_build_object('review',review->>'review'));
    raise exception 'Se emitió con un autorizador revocado';
  exception when raise_exception then if sqlerrm not like 'Los importes cambiaron%' then raise; end if; end;
  update public.memberships set active=true where laundry_id=shop and user_id=administrator;
  review:=public.internal_billing(shop,branch,'draft_review',context);
  if review#>>'{configured,1,state}' is distinct from 'pending' then raise exception 'Reactivar el acceso recuperó una autorización revocada'; end if;
  review:=public.internal_billing(shop,branch,'draft_catalog_authorize',context||jsonb_build_object('discount',rule_b,'review',review->>'review'));
  perform public.internal_billing(shop,branch,'issue',context||jsonb_build_object('review',review->>'review'));
  stored:=public.internal_billing(shop,branch,'invoice',context);
  perform public.manage_catalog_discount(shop,'toggle',rule_b,'{"revision":1}');
  if public.internal_billing(shop,branch,'invoice',context) is distinct from stored
    or stored#>>'{configured_discounts,1,authorized_at}' is null
    or exists(select 1 from public.payments where order_id=ticket) then
    raise exception 'Cambió la factura histórica o se generó un cobro de cero'; end if;

  legacy_invoice:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',legacy_ticket,'revision',0,'condition','cash'))#>>'{}')::uuid;
  legacy_context:=jsonb_build_object('order',legacy_ticket,'invoice',legacy_invoice);
  review:=public.internal_billing(shop,branch,'draft_review',legacy_context);
  review:=public.internal_billing(shop,branch,'draft_catalog_apply',legacy_context||jsonb_build_object('discount',rule_stale,'review',review->>'review'));
  if review#>>'{configured,0,lines,0,category_source}' is distinct from 'current_fallback'
    or review#>>'{configured,0,lines,0,assignment_source}' is distinct from 'current_fallback' then
    raise exception 'No se identificó la alternativa para la línea antigua'; end if;
  -- Move the validity boundary without a revision to simulate the next commercial day.
  update public.catalog_discounts set starts_on=null,ends_on=today-1 where id=rule_stale;
  begin
    perform public.internal_billing(shop,branch,'issue',legacy_context||jsonb_build_object('review',review->>'review'));
    raise exception 'Se emitió tras vencer el descuento';
  exception when raise_exception then if sqlerrm not like 'Los importes cambiaron%' then raise; end if; end;
  review:=public.internal_billing(shop,branch,'draft_review',legacy_context);
  if review#>>'{configured,0,state}' is distinct from 'ineligible' then raise exception 'No se marcó el descuento vencido'; end if;
  begin
    perform public.internal_billing(shop,branch,'issue',legacy_context||jsonb_build_object('review',review->>'review'));
    raise exception 'Se emitió con descuento vencido y token actual';
  exception when raise_exception then if sqlerrm not like 'Autoriza o quita%' then raise; end if; end;
end $$;
rollback;
