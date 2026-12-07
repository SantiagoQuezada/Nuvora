begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid();
  member_a uuid:=gen_random_uuid(); member_b uuid:=gen_random_uuid();
  shop uuid; seat_b uuid; path_a text; path_b text;
begin
  insert into auth.users(id) values(owner_id),(manager_id),(member_a),(member_b);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Fotos de prueba','DOP');
  perform public.assign_staff(shop,manager_id,'manager');
  perform public.assign_staff(shop,member_a,'operator');
  perform public.assign_staff(shop,member_b,'operator');
  seat_b:=public.open_branch(shop,'Otra sucursal',null,null,null,null);
  perform public.assign_staff_branches(shop,member_b,array[seat_b]);
  path_a:=shop::text||'/'||member_a::text||'.webp';
  path_b:=shop::text||'/'||member_b::text||'.webp';
  insert into storage.objects(bucket_id,name) values('staff-photos',path_a),('staff-photos',path_b);
  if not exists(select 1 from storage.buckets where id='staff-photos' and not public and file_size_limit=2097152)
    then raise exception 'Bucket público o sin límite'; end if;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  if not public.may_manage_staff_photo(shop,member_a) or public.may_manage_staff_photo(shop,member_b)
    or not exists(select 1 from storage.objects where bucket_id='staff-photos' and name=path_a)
    or exists(select 1 from storage.objects where bucket_id='staff-photos' and name=path_b)
    then raise exception 'Alcance de las fotos incorrecto'; end if;
  begin
    insert into storage.objects(bucket_id,name) values('staff-photos',shop::text||'/'||manager_id::text||'.webp');
    raise exception 'Carga directa permitida';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',member_a::text,true);
  if public.may_manage_staff_photo(shop,member_a) or not exists(select 1 from storage.objects where bucket_id='staff-photos' and name=path_a)
    then raise exception 'Permisos de la foto propia incorrectos'; end if;
end $$;
rollback;
