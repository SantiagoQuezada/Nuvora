begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); cashier_id uuid:=gen_random_uuid(); second_owner uuid:=gen_random_uuid();
  shop uuid; other_shop uuid; branch uuid; customer uuid; category_id uuid; unit_id uuid; integer_unit uuid;
  foreign_category uuid; service_id uuid; copy_id uuid; original_order uuid; open_order uuid; new_order uuid; invoice_id uuid;
  payload jsonb; line jsonb; quote jsonb; before_line jsonb; before_invoice jsonb;
  due timestamptz:=now()+interval '1 day';
begin
  insert into auth.users(id,email) values(owner_id,'catalog-owner@example.invalid'),(cashier_id,'catalog-cashier@example.invalid'),
    (second_owner,'catalog-other@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Catálogo principal','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.memberships(laundry_id,user_id,role) values(shop,cashier_id,'cashier');
  insert into public.customers(laundry_id,name) values(shop,'Cliente de prueba') returning id into customer;
  perform set_config('request.jwt.claim.sub',second_owner::text,true);
  other_shop:=public.create_laundry('Otro catálogo','DOP');
  select id into foreign_category from public.catalog_categories where laundry_id=other_shop and name='Básico';
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  if (select count(*) from public.catalog_categories where laundry_id=shop)<>5
    or not exists(select from public.catalog_units where laundry_id=shop and abbreviation='kg' and decimal_places=2)
    or (select count(*) from public.catalog_units where laundry_id=shop and decimal_places=0)<>3
    then raise exception 'Referencias iniciales incorrectas'; end if;
  select id into integer_unit from public.catalog_units where laundry_id=shop and abbreviation='par';

  set local role authenticated;
  if exists(select from public.catalog_categories where laundry_id=other_shop) or exists(select from public.catalog_units where laundry_id=other_shop)
    then raise exception 'Fuga de catálogo entre lavanderías'; end if;
  category_id:=public.save_commercial_catalog(shop,'categories',null,'save','{"name":"Cortinas","sort_order":"0"}');
  unit_id:=public.save_commercial_catalog(shop,'units',null,'save','{"name":"Metros cuadrados","abbreviation":"m²","decimal_places":"1"}');
  payload:=jsonb_build_object('name','Lavado de cortina','category_id',category_id,'unit_id',unit_id,'price','24.17');
  service_id:=public.save_commercial_catalog(shop,'services',null,'save',payload);
  copy_id:=public.save_commercial_catalog(shop,'services',service_id,'duplicate','{}');
  if not exists(select from public.services s join public.services d on d.id=copy_id
    where s.id=service_id and s.code<>d.code and s.price=d.price and d.quantity_precision=1 and d.category='Cortinas' and d.unit='m²')
    then raise exception 'Duplicación incorrecta'; end if;
  begin
    perform public.save_commercial_catalog(shop,'services',null,'save',payload||jsonb_build_object('category_id',foreign_category));
    raise exception 'Se aceptó una categoría de otra lavandería';
  exception when raise_exception then if sqlerrm not like 'Selecciona una categoría y una unidad de esta lavandería%' then raise; end if; end;
  begin
    perform public.save_commercial_catalog(shop,'services',null,'save',payload||'{"price":"24.173"}');
    raise exception 'Se aceptó un importe inválido';
  exception when raise_exception then if sqlerrm<>'El precio debe tener hasta dos decimales' then raise; end if; end;
  begin
    perform public.save_commercial_catalog(shop,'units',null,'save','{"name":"Alternativa","abbreviation":"M²","decimal_places":2}');
    raise exception 'Se aceptó una abreviatura duplicada';
  exception when unique_violation then null; end;
  begin
    perform public.save_commercial_catalog(shop,'categories',category_id,'toggle','{"active":false}');
    raise exception 'Se desactivó una categoría en uso';
  exception when raise_exception then if sqlerrm not like 'Esta categoría tiene%' then raise; end if; end;
  begin
    perform public.save_commercial_catalog(shop,'units',unit_id,'toggle','{"active":false}');
    raise exception 'Se desactivó una unidad en uso';
  exception when raise_exception then if sqlerrm not like 'Esta unidad tiene%' then raise; end if; end;
  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  if not exists(select from public.services where id=service_id) then raise exception 'Caja perdió acceso de consulta'; end if;
  begin
    perform public.save_commercial_catalog(shop,'services',service_id,'toggle','{"active":false}');
    raise exception 'Caja pudo administrar el catálogo';
  exception when insufficient_privilege then null; end;

  line:=jsonb_build_object('service_id',service_id,'quantity',1.2);
  original_order:=public.create_branch_order(shop,branch,customer,due,'normal','',jsonb_build_array(line));
  open_order:=public.create_branch_order(shop,branch,customer,due,'normal','',jsonb_build_array(line));
  begin
    perform public.create_branch_order(shop,branch,customer,due,'normal','',jsonb_build_array(line||'{"quantity":1.21}'));
    raise exception 'Se aceptó una cantidad con dos decimales en una unidad de uno';
  exception when raise_exception then if sqlerrm<>'Cantidad o artículo inválido' then raise; end if; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  reset role;
  select to_jsonb(p) into before_line from public.order_items p where order_id=original_order;
  invoice_id:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',original_order,'revision',0,'condition','cash'))#>>'{}')::uuid;
  quote:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',original_order,'invoice',invoice_id));
  perform public.internal_billing(shop,branch,'issue',jsonb_build_object('order',original_order,'invoice',invoice_id,'review',quote->>'review'));
  before_invoice:=public.internal_billing(shop,branch,'invoice',jsonb_build_object('order',original_order,'invoice',invoice_id));

  set local role authenticated;
  perform public.save_commercial_catalog(shop,'categories',category_id,'save','{"name":"Textiles","sort_order":"1"}');
  perform public.save_commercial_catalog(shop,'units',unit_id,'save','{"name":"Área","abbreviation":"area","decimal_places":"2"}');
  perform public.save_commercial_catalog(shop,'services',service_id,'save',payload||jsonb_build_object('price','40.25','unit_id',integer_unit));
  perform public.edit_item_order(shop,open_order,0,customer,due,'normal','',jsonb_build_array(line||'{"original_position":1}'));
  begin
    perform public.create_branch_order(shop,branch,customer,due,'normal','',jsonb_build_array(line));
    raise exception 'Se aceptó una fracción en una unidad entera';
  exception when raise_exception then if sqlerrm<>'Cantidad o artículo inválido' then raise; end if; end;
  new_order:=public.create_branch_order(shop,branch,customer,due,'normal','',jsonb_build_array(line||'{"quantity":2}'||
    jsonb_build_object('quote_key',(select q.quote_key from public.quote_catalog_order(shop,branch,customer) q where q.id=service_id))));
  perform public.save_commercial_catalog(shop,'services',copy_id,'toggle','{"active":false}');
  perform public.save_commercial_catalog(shop,'units',unit_id,'toggle','{"active":false}');
  begin
    perform public.save_commercial_catalog(shop,'services',copy_id,'toggle','{"active":true}');
    raise exception 'Se activó un servicio con una unidad inactiva';
  exception when raise_exception then if sqlerrm not like 'Para activar el servicio%' then raise; end if; end;
  reset role;
  if (select to_jsonb(p) from public.order_items p where order_id=original_order) is distinct from before_line
    or public.internal_billing(shop,branch,'invoice',jsonb_build_object('order',original_order,'invoice',invoice_id)) is distinct from before_invoice
    or not exists(select from public.order_items where order_id=open_order and unit='m²' and quantity_precision=1 and unit_price=24.17)
    or not exists(select from public.order_items where order_id=new_order and unit='par' and quantity_precision=0 and unit_price=40.25)
    then raise exception 'Los snapshots o el precio de la orden nueva difieren'; end if;
  if not exists(select from public.audit_log where entity_id=service_id and action='service_price_changed')
    or not exists(select from public.audit_log where entity_id=copy_id and action='service_disabled')
    then raise exception 'Faltan los eventos de auditoría del catálogo'; end if;
end $$;
rollback;
