begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); new_id uuid:=gen_random_uuid();
  shop uuid; home_branch uuid; other_branch uuid; intake uuid;
  details jsonb:='{"first":"Ana","last":"Prueba","kind":"cedula","document":"00123456789","birth":"1992-01-10"}';
begin
  insert into auth.users(id) values(owner_id),(manager_id);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Pruebas de alta','DOP');
  select id into strict home_branch from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Otra sucursal') returning id into other_branch;
  perform public.assign_staff(shop,manager_id,'manager');
  if nuvora_private.may_enroll_staff(shop,manager_id,'manager',array[home_branch])
    or nuvora_private.may_enroll_staff(shop,manager_id,'owner',array[home_branch])
    or nuvora_private.may_enroll_staff(shop,manager_id,'cashier',array[other_branch])
    or not nuvora_private.may_enroll_staff(shop,manager_id,'cashier',array[home_branch]) then
    raise exception 'Alcance de alta incorrecto';
  end if;
  intake:=public.stage_staff(shop,owner_id,'ana@example.invalid',details||jsonb_build_object('branches',array[other_branch]),'cashier',true);
  insert into auth.users(id,email,encrypted_password)
    values(new_id,'ana@example.invalid',extensions.crypt('Temporal-Prueba-012',extensions.gen_salt('bf')));
  update auth.users set raw_app_meta_data=jsonb_build_object('nuvora_intake',intake,'nuvora_password_change',true)
    where id=new_id;
  if (select array_agg(branch_id) from public.membership_branches where laundry_id=shop and user_id=new_id) is distinct from array[other_branch] then
    raise exception 'Se asignó una sede inesperada';
  end if;
  if public.check_initial_password(new_id,'Temporal-Prueba-012') or not public.check_initial_password(new_id,'Contraseña-nueva-012') then
    raise exception 'Verificación de contraseña inicial incorrecta';
  end if;
  perform set_config('request.jwt.claim.sub',new_id::text,true);
  if public.my_role(shop) is not null or nuvora_private.branch_access(shop,other_branch) then
    raise exception 'Cuenta temporal habilitada';
  end if;
  update auth.users set raw_app_meta_data=raw_app_meta_data||'{"nuvora_password_change":false}' where id=new_id;
  perform set_config('request.jwt.claims','{"app_metadata":{"nuvora_password_change":true}}',true);
  if public.my_role(shop) is not null then raise exception 'Sesión anterior habilitada'; end if;
  perform set_config('request.jwt.claims','{}',true);
  if public.my_role(shop) is distinct from 'cashier' or exists(select 1 from nuvora_private.initial_credentials where user_id=new_id) then
    raise exception 'Cuenta actualizada incorrectamente';
  end if;
  if public.may_recover_staff(shop,new_id) then raise exception 'Recuperación propia autorizada como administrador'; end if;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  if public.may_recover_staff(shop,new_id) or public.may_recover_staff(shop,owner_id) then
    raise exception 'Recuperación fuera de alcance';
  end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claims','{"aal":"aal2","amr":[{"method":"totp"}]}',true);
  if not public.may_recover_staff(shop,new_id) then raise exception 'El propietario no puede recuperar acceso del empleado'; end if;
  perform public.assign_staff_branches(shop,new_id,array[home_branch,other_branch]);
  perform public.set_staff_active(shop,new_id,false);
  if public.may_recover_staff(shop,new_id) then raise exception 'Recuperación disponible para empleado inactivo'; end if;
  perform set_config('request.jwt.claim.sub',new_id::text,true);
  if public.my_role(shop) is not null then raise exception 'Empleado inactivo habilitado'; end if;
end $$;
rollback;
