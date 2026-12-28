begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); courier_id uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
  shop uuid; main_seat uuid; second_seat uuid; customer uuid; service uuid; ticket uuid;
  first_page jsonb; second_page jsonb; result jsonb; n integer;
begin
  insert into auth.users(id,email,email_confirmed_at) values(owner_id,'pages-owner@example.invalid',now()),(manager_id,'pages-manager@example.invalid',now()),(courier_id,'pages-courier@example.invalid',now()),(outsider,'pages-outsider@example.invalid',now());
  set local role service_role;
  shop:=public.initialize_company('Páginas sintéticas',owner_id);
  reset role;
  insert into nuvora_private.billing_enabled(laundry_id) values(shop) on conflict do nothing;
  select id into main_seat from public.branches where laundry_id=shop and is_main;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claims','{"aal":"aal2","amr":[{"method":"totp"}]}',true);
  set local role authenticated;
  perform public.assign_staff(shop,manager_id,'manager');
  second_seat:=public.open_branch(shop,'Segunda sede',null,null,null,manager_id);
  perform public.assign_staff_branches(shop,manager_id,array[second_seat]);
  perform public.assign_staff(shop,courier_id,'courier');
  perform public.assign_staff_branches(shop,courier_id,array[main_seat]);
  customer:=public.customer_change(shop,main_seat,null,null,'create','{"name":"María García","phone":"8095550123","document_type":"cedula"}',false);
  perform public.customer_change(shop,null,null,null,'create',jsonb_build_object('name','Cliente '||lpad(i::text,3,'0'),'document_type','cedula'),false) from generate_series(1,56) i;
  service:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado','price','25',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='kg')));
  for n in 1..27 loop
    ticket:=public.create_branch_order(shop,main_seat,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  end loop;
  perform public.create_branch_order(shop,second_seat,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  perform public.delivery_action(shop,main_seat,gen_random_uuid(),'create',jsonb_build_object('order',o.id,'customer',o.customer_id,'mode','dropoff','legs',jsonb_build_array(jsonb_build_object('contact','Cliente sintético','address','Calle sintética 1','phone','8095550111','day',current_date+2,'start','09:00','end','10:00','courier',case when o.id=ticket then courier_id else null end)))) from public.orders o where o.laundry_id=shop and o.branch_id=main_seat;
  result:=public.workspace_delivery_page(shop,main_seat,array[]::text[],0);
  if (result->>'total')::integer<>27 or jsonb_array_length(result->'rows')<>20 or jsonb_array_length(public.workspace_delivery_page(shop,main_seat,array['scheduled'],20)->'rows')<>7 then raise exception 'Paginación de delivery incorrecta'; end if;
  first_page:=public.workspace_order_page(shop,main_seat,'','',null,null,'','',0);
  second_page:=public.workspace_order_page(shop,main_seat,'','',null,null,'','',25);
  if (first_page->>'total')::integer<>27 or jsonb_array_length(first_page->'orders')<>25 or jsonb_array_length(second_page->'orders')<>2
    or exists(select from jsonb_array_elements(first_page->'orders') a join jsonb_array_elements(second_page->'orders') b on a->>'id'=b->>'id') then raise exception 'Paginación de órdenes incorrecta'; end if;
  result:=public.workspace_order_page(shop,main_seat,'garcia','received',null,null,'','',0);
  if (result->>'total')::integer<>27 or jsonb_array_length(result->'finance'->'rows') not in (0,25) then raise exception 'Búsqueda o estado financiero incorrectos'; end if;
  if (result->'finance'->>'enabled')::boolean then
    result:=public.workspace_order_page(shop,main_seat,'','',null,null,'no_advance','none',0);
    if (result->>'total')::integer<>27 then raise exception 'Filtro financiero sin equivalencia'; end if;
  end if;
  if (public.workspace_indicators(shop,main_seat)->>'received')::integer<>27 or (select count(*) from public.workspace_customer_search(shop,'garcia'))<>1 then raise exception 'Indicadores o buscador incorrectos'; end if;
  result:=public.workspace_customer_directory(shop,main_seat,false,'',0,null,true);
  if (result->>'total')::integer<>57 or jsonb_array_length(result->'rows')<>25 or (result->'stats'->>'orders')::integer<>27 then raise exception 'Directorio global incorrecto'; end if;
  result:=public.workspace_customer_directory(shop,main_seat,false,'garcia',0,null,false);
  if (result->>'total')::integer<>1 or (result->'rows'->0->>'orders_count')::integer<>27 then raise exception 'Búsqueda de directorio incorrecta'; end if;
  if (select count(*) from public.workspace_history_ids(shop,main_seat,customer,'',null,null,0))<>21
    or (select count(*) from public.workspace_history_ids(shop,main_seat,customer,ticket::text,null,null,0))<>1 then raise exception 'Paginación de historial incorrecta'; end if;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  begin perform public.workspace_order_page(shop,main_seat,'','',null,null,'','',0);raise exception 'Sucursal ajena permitida';exception when insufficient_privilege then null;end;
  if (public.workspace_order_page(shop,null,'','',null,null,'','',0)->>'total')::integer<>1 then raise exception 'Consolidación del gerente incorrecta';end if;
  result:=public.workspace_order_page(shop,null,'','',null,null,'no_advance','none',0);
  if (result->>'total')::integer<>1 then raise exception 'El filtro financiero consolidado incluyó una sucursal ajena';end if;
  result:=public.order_financial_statuses(shop,null,array[ticket,(result->'orders'->0->>'id')::uuid]);
  if jsonb_array_length(result->'rows')<>1 or result->'rows'->0->>'id'=ticket::text then
    raise exception 'La consulta financiera directa incluyó una sucursal ajena';
  end if;
  begin
    perform public.order_financial_statuses(shop,main_seat,array[ticket]);
    raise exception 'La consulta financiera directa permitió una sucursal ajena';
  exception when insufficient_privilege then null; end;
  begin perform public.workspace_delivery_page(shop,main_seat,array[]::text[],0);raise exception 'Delivery ajeno permitido';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',courier_id::text,true);
  if (public.workspace_delivery_page(shop,null,array['scheduled'],0)->>'total')::integer<>1 then raise exception 'Entrega ajena visible al repartidor';end if;
  if exists(select from public.workspace_customer_search(shop,'garcia')) then raise exception 'Repartidor pudo consultar clientes';end if;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  begin perform public.workspace_customer_directory(shop,null,false,'',0,null,true);raise exception 'Directorio ajeno permitido';exception when insufficient_privilege then null;end;
  if exists(select from public.workspace_customer_search(shop,'garcia')) or exists(select from public.workspace_history_ids(shop,null,customer,'',null,null,0)) then raise exception 'Datos ajenos visibles';end if;
end $$;
rollback;
