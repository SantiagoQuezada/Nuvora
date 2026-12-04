begin;
do $$
declare owner_id uuid:=gen_random_uuid(); member uuid:=gen_random_uuid(); shop uuid; token uuid; identity_data jsonb;
begin
 insert into auth.users(id) values(owner_id);
 perform set_config('request.jwt.claim.sub',owner_id::text,true);
 shop:=public.create_laundry('Prueba de personal','BOB');
 identity_data:='{"first":"Ana","last":"Soto","kind":"passport","document":"TEST12345","birth":"1993-06-02","work":{"nationality":"Colombiana"}}';
 if has_function_privilege('authenticated','public.stage_staff(uuid,uuid,text,jsonb,public.staff_role,boolean)','execute') then raise exception 'alta administrativa expuesta'; end if;
 begin
   perform public.stage_staff(shop,member,'nadie@example.invalid',identity_data,'manager',true);
   raise exception 'alta sin propietario';
 exception when raise_exception then if sqlerrm<>'Permiso denegado' then raise; end if; end;
 token:=public.stage_staff(shop,owner_id,'empleado@example.invalid',identity_data,'courier',true);
 insert into auth.users(id,email,raw_app_meta_data) values(member,'empleado@example.invalid',jsonb_build_object('nuvora_intake',token));
 if not exists(select 1 from public.memberships where laundry_id=shop and user_id=member and role='courier' and staff_name='Ana Soto') then raise exception 'alta incompleta'; end if;
 if not exists(select 1 from public.staff_profiles(shop) where id=member and document_no='TEST12345' and birth_date='1993-06-02') then raise exception 'faltan datos'; end if;
 if exists(select 1 from nuvora_private.staff_intake where id=token) then raise exception 'solicitud reutilizable'; end if;
 token:=public.stage_staff(shop,owner_id,'duplicado@example.invalid',identity_data,'operator',true);
 begin
 insert into auth.users(id,email,raw_app_meta_data) values(gen_random_uuid(),'duplicado@example.invalid',jsonb_build_object('nuvora_intake',token));
 raise exception 'documento duplicado aceptado';
 exception when unique_violation then null; end;
 if exists(select 1 from auth.users where email='duplicado@example.invalid') then raise exception 'cuenta parcial'; end if;
 perform set_config('request.jwt.claim.sub',member::text,true);
 if exists(select 1 from public.staff_profiles(shop)) then raise exception 'datos personales expuestos'; end if;
end $$;
rollback;

