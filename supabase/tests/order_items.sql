begin;
insert into auth.users(id) values('ced10000-0000-4000-8000-000000000001'),('ced10000-0000-4000-8000-000000000002');
set local role authenticated;
select set_config('request.jwt.claim.sub','ced10000-0000-4000-8000-000000000001',true);
do $$
declare shop uuid; customer uuid; weight uuid; pairs uuid; ticket uuid; items jsonb;
begin
  shop := public.create_laundry('Órdenes sintéticas','DOP');
  -- Modela una lavandería anterior a la integración de Caja.
  reset role;
  delete from nuvora_private.cash_ledger_enabled where laundry_id=shop;
  set local role authenticated;
  customer:=public.customer_change(shop,null,null,null,'create','{"name":"Cliente pasaporte","document_type":"passport","document_no":"00112345678"}',false);
  perform public.customer_change(shop,null,null,null,'create','{"name":"Cliente cédula","document_type":"cedula","document_no":"00112345678"}',false);
  if not exists(select 1 from public.client_directory(shop) where id=customer and document_type='passport') then raise exception 'document not returned'; end if;
  weight:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado','price','10.25',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='kg')));
  pairs:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Tenis','price','12',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Extras'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='par')));
  items := jsonb_build_array(jsonb_build_object('service_id',weight,'quantity',2.35,'article','Colcha'),
    jsonb_build_object('service_id',pairs,'quantity',2,'article','Tenis'));
  ticket := public.create_item_order(shop,customer,now()+interval '1 day','urgent','Separar colores',items);
  if not exists(select 1 from public.orders where id=ticket and total=48.09 and priority='urgent') then raise exception 'total or priority incorrect'; end if;
  if (select count(*) from public.order_items where order_id=ticket)<>2 then raise exception 'missing items'; end if;
  perform public.edit_item_order(shop,ticket,0,customer,now()+interval '2 days','normal','Corregida',jsonb_set(items,'{1,quantity}','3'));
  if not exists(select 1 from public.orders where id=ticket and revision=1 and total=60.09) then raise exception 'edit failed'; end if;
  begin
    perform public.record_reviewed_payment(shop,ticket,'credit',0);
    raise exception 'stale payment accepted';
  exception when raise_exception then
    if sqlerrm <> 'Revisa la orden actualizada' then raise; end if;
  end;
  perform public.edit_item_order(shop,ticket,1,customer,now()+interval '1 day','urgent','Separar colores',items);
  perform public.record_reviewed_payment(shop,ticket,'credit',2);
  begin
    perform public.edit_item_order(shop,ticket,2,customer,now()+interval '1 day','normal','',items);
    raise exception 'paid order changed';
  exception when raise_exception then
    if sqlerrm <> 'Orden cerrada o modificada' then raise; end if;
  end;
  if not exists(select 1 from public.orders where id=ticket and total=48.09 and paid_at is not null and payment_method='credit') then raise exception 'payment or receipt total incorrect'; end if;
  begin
    perform public.record_payment(shop,ticket,'debit');
    raise exception 'duplicate payment accepted';
  exception when raise_exception then
    if sqlerrm <> 'El pedido no admite un cobro' then raise; end if;
  end;
  begin
    perform public.create_item_order(shop,customer,now()+interval '1 day','normal','',
      jsonb_build_array(jsonb_build_object('service_id',pairs,'quantity',1.5)));
    raise exception 'fractional pair accepted';
  exception when raise_exception then
    if sqlerrm <> 'Cantidad o artículo inválido' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub','ced10000-0000-4000-8000-000000000002',true);
  if exists(select 1 from public.order_items where order_id=ticket) then raise exception 'other tenant can read items'; end if;
  begin
    perform public.create_item_order(shop,customer,now()+interval '1 day','normal','',items);
    raise exception 'other tenant can create order';
  exception when raise_exception then
    if sqlerrm <> 'Permiso denegado' then raise; end if;
  end;
end $$;
rollback;
