begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid();
  shop uuid; principal uuid; second_branch uuid; customer uuid; service uuid; ticket uuid;
begin
  insert into auth.users(id) values(owner_id),(manager_id);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  set local role authenticated;
  shop:=public.create_laundry('Prueba de interfaz por sucursal','DOP');
  -- Modela una lavandería anterior a la integración de Caja.
  reset role;
  delete from nuvora_private.cash_ledger_enabled where laundry_id=shop;
  set local role authenticated;
  select id into strict principal from public.branches where laundry_id=shop and is_main;
  perform public.assign_staff(shop,manager_id,'manager');
  second_branch:=public.open_branch(shop,'Santiago','Calle de prueba',null,null,manager_id);
  customer:=public.customer_change(shop,null,null,null,'create','{"name":"Cliente de todas las sedes","document_type":"cedula"}',false);
  service:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado','price','25',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='kg')));
  ticket:=public.create_branch_order(shop,second_branch,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',2)));
  if (select branch_id from public.orders where id=ticket) is distinct from second_branch then raise exception 'Orden asignada a sede incorrecta'; end if;
  perform public.record_payment(shop,ticket,'cash');
  if (select sum(sales) from public.branch_daily_sales(shop,second_branch,current_date-1,current_date+1,'America/Santo_Domingo')) is distinct from 50::numeric
    or exists(select 1 from public.branch_daily_sales(shop,principal,current_date-1,current_date+1,'America/Santo_Domingo')) then raise exception 'Reporte de sucursal incorrecto'; end if;
  if not exists(select 1 from public.branch_client_directory(shop,second_branch) where id=customer and orders_count=1)
     or not exists(select 1 from public.branch_client_directory(shop,principal) where id=customer and orders_count=0) then
    raise exception 'Directorio por sucursal incorrecto';
  end if;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  if not exists(select 1 from public.branches where id=second_branch) then raise exception 'Falta asignar el administrador'; end if;
  begin
    perform public.open_branch(shop,'Sucursal sin permiso',null,null,null,null);
    raise exception 'Un administrador de sede pudo crear una sucursal';
  exception when insufficient_privilege then null; end;
end $$;
rollback;
