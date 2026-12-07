begin;
do $$
declare owner_key uuid:=gen_random_uuid(); employee uuid:=gen_random_uuid(); shop uuid;
  main uuid; empty_branch uuid; operating uuid; customer uuid; service uuid; oid uuid; options jsonb;
begin
  insert into auth.users(id,email) values(owner_key,'branch-owner@example.invalid'),(employee,'branch-manager@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_key::text,true);
  shop:=public.create_laundry('Lavandería de prueba de sucursales','DOP');
  select id into strict main from public.branches where laundry_id=shop and is_main;
  empty_branch:=public.open_branch(shop,'Sucursal vacía',null,null,null,null);
  operating:=public.open_branch(shop,'Sucursal operativa',null,null,null,null);
  insert into public.memberships(laundry_id,user_id,role) values(shop,employee,'manager');
  insert into public.membership_branches(laundry_id,user_id,branch_id) values(shop,employee,operating) on conflict do nothing;

  perform set_config('request.jwt.claim.sub',employee::text,true);
  begin
    perform public.manage_branch_retirement(shop,operating,'archive');
    raise exception 'Gerente pudo archivar';
  exception when insufficient_privilege then null;
  end;
  perform set_config('request.jwt.claim.sub',owner_key::text,true);
  begin
    perform public.manage_branch_retirement(shop,main,'delete');
    raise exception 'Se pudo eliminar la principal';
  exception when raise_exception then
    if sqlerrm not like 'La sucursal principal%' then raise; end if;
  end;

  if public.manage_branch_retirement(shop,empty_branch,'inspect') is distinct from
      '{"history":false,"assigned":false,"pending":false}'::jsonb then
    raise exception 'La sucursal vacía no fue elegible';
  end if;
  perform public.manage_branch_retirement(shop,empty_branch,'delete');
  if exists(select from public.branches where id=empty_branch) or not exists(
    select from public.audit_log where laundry_id=shop and entity_id=empty_branch and action='branch_deleted' and branch_id is null
  ) then raise exception 'No se eliminó correctamente o falta auditoría'; end if;

  insert into public.customers(laundry_id,name) values(shop,'Cliente sintético') returning id into customer;
  service:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado','price','100',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='pieza')));
  oid:=public.create_branch_order(shop,operating,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  options:=public.manage_branch_retirement(shop,operating,'inspect');
  if options is distinct from '{"history":true,"assigned":true,"pending":true}'::jsonb then
    raise exception 'Falta detección de orden pendiente';
  end if;
  begin
    perform public.manage_branch_retirement(shop,operating,'archive');
    raise exception 'Se archivó pese a tener actividad pendiente';
  exception when raise_exception then
    if sqlerrm not like 'Completa las órdenes%' then raise; end if;
  end;
  update public.orders set status='washing' where id=oid;
  update public.orders set status='ready' where id=oid;
  update public.orders set status='completed' where id=oid;
  perform public.manage_branch_retirement(shop,operating,'archive');
  if not exists(select from public.orders where id=oid and branch_id=operating)
    or not exists(select from public.branches where id=operating and not active) then
    raise exception 'El cierre no conservó la orden';
  end if;
  begin
    perform public.create_branch_order(shop,operating,customer,now()+interval '1 day','normal','',
      jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    raise exception 'Se creó una orden en una sucursal archivada';
  exception when raise_exception then
    if sqlerrm not in ('Sucursal no autorizada','Selecciona una sucursal activa') then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',employee::text,true);
  if nuvora_private.branch_access(shop,operating) then raise exception 'El gerente aún tiene acceso a la sede archivada'; end if;
  perform set_config('request.jwt.claim.sub',owner_key::text,true);
  perform public.manage_branch_retirement(shop,operating,'restore');
  if not exists(select from public.branches where id=operating and active) then raise exception 'La sucursal no se reactivó'; end if;
end $$;
rollback;
