begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); courier_id uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
  shop uuid; main_seat uuid; second_seat uuid; customer uuid; service uuid; ticket uuid;
  first_page jsonb; second_page jsonb; result jsonb; other uuid; n integer;
begin
  insert into auth.users(id,email,email_confirmed_at) values(owner_id,'directory-owner@example.invalid',now()),(manager_id,'directory-manager@example.invalid',now()),(courier_id,'directory-courier@example.invalid',now()),(outsider,'directory-outsider@example.invalid',now());
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claims','{"aal":"aal2","amr":[{"method":"totp"}]}',true);
  shop:=public.create_laundry('Directorio sintético','DOP');
  insert into nuvora_private.billing_enabled(laundry_id) values(shop) on conflict do nothing;
  select id into main_seat from public.branches where laundry_id=shop and is_main;
  set local role authenticated;
  perform public.assign_staff(shop,manager_id,'manager');
  second_seat:=public.open_branch(shop,'Sector sur',null,null,null,manager_id);
  perform public.assign_staff_branches(shop,manager_id,array[second_seat]);
  perform public.assign_staff(shop,courier_id,'courier');
  perform public.assign_staff_branches(shop,courier_id,array[main_seat]);
  customer:=public.customer_change(shop,main_seat,null,null,'create',
    '{"name":" José   García ","document_type":"cedula","document_no":"001-1234567-8","phone":"809-555-0123","email":"PRUEBA@example.com","service_notes":"Sin perfume"}',false);
  result:=public.customer_profile(shop,main_seat,customer);
  if result->>'name'<>'José García' or result->>'document_no'<>'00112345678' or result->>'phone'<>'8095550123'
    or result->>'service_notes'<>'Sin perfume' or result->'finance' is distinct from '[]'::jsonb then raise exception 'Ficha inconsistente: %',result; end if;
  begin
    perform public.customer_change(shop,main_seat,null,null,'create','{"name":"Familiar","phone":"8095550123","document_type":"passport"}',false);
    raise exception 'Coincidencia ignorada';
  exception when sqlstate 'P4091' then null;end;
  other:=public.customer_change(shop,main_seat,null,null,'create','{"name":"Familiar","phone":"8095550123","document_type":"passport"}',true);
  perform public.customer_change(shop,main_seat,customer,0,'edit','{"name":"José García","document_type":"cedula","document_no":"00112345678","phone":"8095550123"}',true);
  begin
    perform public.customer_change(shop,main_seat,customer,0,'archive','{}',false);
    raise exception 'Se sobrescribió una versión posterior';
  exception when sqlstate 'P4090' then null; end;
  perform public.customer_change(shop,main_seat,customer,1,'archive','{}',false);
  result:=public.customer_page(shop,main_seat,'Garcia',0,'archived','recent',true);
  if (result->>'total')::int<>1 or result->'rows'->0 ? 'document_no' or (result->'stats'->>'archived')::int<>1 then raise exception 'Filtro, privacidad o conteo incorrectos'; end if;
  perform public.customer_change(shop,main_seat,customer,2,'restore','{}',false);
  begin
    perform public.customer_change(shop,main_seat,null,null,'create','{"name":"Otro","document_type":"cedula","document_no":"00112345678"}',true);
    raise exception 'Documento activo repetido';
  exception when unique_violation then null; end;
  begin
    perform public.customer_change(shop,main_seat,null,null,'create','{"name":"Otro","document_type":"cedula","document_no":"XYZ987"}',true);
    raise exception 'Cédula inválida';
  exception when invalid_parameter_value then null;end;
  perform public.customer_change(shop,null,null,null,'create',jsonb_build_object('name','Zeta '||i,'document_type','cedula'),false) from generate_series(1,31) i;
  first_page:=public.customer_page(shop,null,'Zeta',0,'active','orders',true);
  second_page:=public.customer_page(shop,null,'Zeta',25,'active','orders',false);
  if jsonb_array_length(first_page->'rows')<>25 or jsonb_array_length(second_page->'rows')<>6 or exists(
    select from jsonb_array_elements(first_page->'rows') a join jsonb_array_elements(second_page->'rows') b on a->>'id'=b->>'id')
    then raise exception 'Paginación inválida';end if;
  begin
    perform public.customer_change(shop,null,null,null,'create','{"name":"Otra ficha","phone":"809abc1112222","document_type":"passport"}',true);
    raise exception 'Teléfono con letras';
  exception when invalid_parameter_value then null;end;
  result:=public.customer_page(shop,main_seat,'8095550123',0,'all','last',false);
  if (result->>'total')::int<>2 then raise exception 'No aparecen contactos compartidos'; end if;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  begin perform public.customer_profile(shop,main_seat,customer);raise exception 'Sucursal ajena';exception when insufficient_privilege then null;end;
  begin perform public.customer_change(shop,main_seat,customer,3,'archive','{}',false);
    raise exception 'Alteración fuera de sucursal';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',courier_id::text,true);
  begin perform public.customer_page(shop,null,'',0,'all','name',true);raise exception 'Lectura de repartidor';exception when insufficient_privilege then null;end;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  begin perform public.customer_change(shop,null,other,0,'archive','{}',false);raise exception 'Empresa ajena';exception when insufficient_privilege then null;end;
end $$;
rollback;
