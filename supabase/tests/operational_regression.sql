begin;
do $$
declare
  actor uuid:=gen_random_uuid(); shop uuid; principal uuid; second_branch uuid;
  customer uuid; service uuid; expense uuid; first_order uuid; second_order uuid;
  items jsonb;
begin
  insert into auth.users(id,email) values(actor,'operations-regression@example.invalid');
  perform set_config('request.jwt.claim.sub',actor::text,true);
  set local role authenticated;
  shop:=public.create_laundry('Regresión operativa','DOP');
  select id into strict principal from public.branches where laundry_id=shop and is_main;
  second_branch:=public.open_branch(shop,'Sede de pruebas','Calle de prueba',null,null,null);
  customer:=public.customer_change(shop,principal,null,null,'create','{"name":"Cliente inicial","document_type":"passport","document_no":"PRUEBA123","phone":"8090000000"}',false);
  service:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado de prueba','price','100',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='pieza')));
  expense:=(public.expense_command(shop,second_branch,'create',jsonb_build_object('key',gen_random_uuid(),'concept','Gasto temporal',
    'category_id',public.expense_read(shop,second_branch,'categories','{}')->0->>'id','amount','75',
    'spent_on',(now() at time zone 'America/Santo_Domingo')::date))#>>'{}')::uuid;
  if not exists(select from public.expenses where id=expense and amount=75 and branch_id=second_branch) then
    raise exception 'El gasto registrado perdió el importe o la sucursal';
  end if;
  perform public.expense_command(shop,second_branch,'void',jsonb_build_object('id',expense,'revision',0,'key',gen_random_uuid(),'reason','Anulación de prueba'));
  if not exists(select from public.expenses where id=expense and state='voided') then raise exception 'El gasto no se anuló'; end if;
  perform public.customer_change(shop,principal,customer,0,'edit','{"name":"Cliente actualizado","document_type":"passport","document_no":"PRUEBA123","phone":"8090000000"}',false);
  items:=jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1));
  first_order:=public.create_branch_order(shop,principal,customer,now()+interval '1 day','normal','',items);
  perform public.save_commercial_catalog(shop,'services',service,'toggle','{"active":false}');
  if not exists(select from public.services where id=service and not active) then raise exception 'El servicio no se desactivó'; end if;
  service:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado actualizado','price','120',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='pieza')));
  items:=jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1));
  second_order:=public.create_branch_order(shop,second_branch,customer,now()+interval '2 days','normal','',items);
  if not exists(select from public.orders where id=first_order and total=100 and branch_id=principal)
    or not exists(select from public.orders where id=second_order and total=120 and branch_id=second_branch) then
    raise exception 'El catálogo nuevo no se reflejó o modificó la orden anterior';
  end if;
  if not exists(select from public.customer_account_directory(shop,second_branch,false,0)
    where id=customer and name='Cliente actualizado' and orders_count=1) then
    raise exception 'El directorio no conservó los cambios de cliente y sucursal';
  end if;
  perform public.customer_change(shop,principal,customer,1,'archive','{}',false);
  if exists(select from public.customer_account_directory(shop,null,false,0) where id=customer)
    or not exists(select from public.customer_account_directory(shop,null,true,0) where id=customer and orders_count=2) then
    raise exception 'El cliente archivado perdió su historial o siguió en el directorio activo';
  end if;
end $$;
rollback;
