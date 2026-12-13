begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); cashier_id uuid:=gen_random_uuid(); other_owner uuid:=gen_random_uuid();
  shop uuid; other_shop uuid; main_id uuid; second uuid; first_box uuid; other_box uuid; turn uuid; next_turn uuid;
  prior uuid:=gen_random_uuid(); next_request uuid:=gen_random_uuid(); unsent uuid:=gen_random_uuid();
  lookup jsonb; no_send jsonb; payload jsonb; second_payload jsonb; result jsonb;
begin
  insert into auth.users(id,email) values(owner_id,'recovery-owner@example.invalid'),(cashier_id,'recovery-cashier@example.invalid'),
    (other_owner,'recovery-other@example.invalid');
  perform set_config('request.jwt.claim.sub',other_owner::text,true);
  other_shop:=public.create_laundry('Recuperación ajena','DOP');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Recuperación de Caja','DOP');
  select id into main_id from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Sucursal de recuperación') returning id into second;
  insert into public.memberships(laundry_id,user_id,role,staff_name) values(shop,cashier_id,'cashier','Cajera de recuperación');
  insert into public.membership_branches values(shop,cashier_id,main_id),(shop,cashier_id,second) on conflict do nothing;

  set local role authenticated;
  first_box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja anterior','branch',second));
  other_box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Otra caja autorizada','branch',main_id));
  perform public.cash_command(shop,'assign',first_box,jsonb_build_object('revision',0,'users',array[cashier_id]));
  perform public.cash_command(shop,'assign',other_box,jsonb_build_object('revision',0,'users',array[cashier_id]));
  lookup:=jsonb_build_object('id',first_box,'request',prior,'version',2);
  no_send:=jsonb_build_object('id',first_box,'request',unsent,'version',2);
  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  if public.cash_read(shop,null,'opening',no_send) is distinct from '{"status":"unknown","retryable":true}'::jsonb then
    raise exception 'Una solicitud sin registro se dio por rechazada'; end if;
  payload:=jsonb_build_object('request',prior,'fund','24.50','notes','Solicitud propia');
  turn:=public.cash_command(shop,'open',first_box,payload);
  if public.cash_command(shop,'open',first_box,payload||'{"fund":"24.5"}') is distinct from turn then
    raise exception 'Se duplicó la apertura confirmada'; end if;
  begin
    perform public.cash_command(shop,'open',first_box,payload||'{"notes":"Datos ajenos al reintento"}');
    raise exception 'Se aceptó un reintento con datos distintos';
  exception when raise_exception then
    if sqlerrm<>'La solicitud de apertura ya se utilizó con otros datos' then raise; end if;
  end;

  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.assign_staff_branches(shop,cashier_id,array[main_id]);
  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  if public.cash_read(shop,null,'opening',lookup) is distinct from '{"status":"open"}'::jsonb
    or public.cash_read(shop,null,'opening',no_send) is distinct from '{"status":"unknown","retryable":false}'::jsonb then
    raise exception 'La revocación de sucursal ocultó la confirmación o expuso sus datos'; end if;
  if public.cash_read(shop,null,'opening',lookup-'version') is not null then
    raise exception 'El cliente anterior recibió un comprobante sin detalles'; end if;
  begin
    perform public.cash_command(shop,'open',first_box,payload);
    raise exception 'El comprobante mínimo otorgó permisos para operar';
  exception when insufficient_privilege then
    if sqlerrm<>'Sucursal no autorizada' then raise; end if;
  end;

  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.cash_command(shop,'finish',turn,'{"reason":"Fin de prueba de recuperación"}');
  perform public.assign_staff_branches(shop,cashier_id,array[main_id,second]);
  perform public.cash_command(shop,'assign',first_box,'{"revision":1,"users":[]}');
  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  if public.cash_read(shop,null,'opening',lookup) is distinct from '{"status":"finished"}'::jsonb
    or public.cash_read(shop,null,'opening',no_send) is distinct from '{"status":"unknown","retryable":false}'::jsonb then
    raise exception 'El retiro de asignación ocultó el cierre o expuso el comprobante completo'; end if;
  second_payload:=jsonb_build_object('request',next_request,'fund','0');
  next_turn:=public.cash_command(shop,'open',other_box,second_payload);
  if public.cash_read(shop,null,'opening',jsonb_build_object('id',other_box,'request',next_request))->>'id' is distinct from next_turn::text then
    raise exception 'No se pudo operar la otra caja autorizada'; end if;

  perform set_config('request.jwt.claim.sub',other_owner::text,true);
  if public.cash_read(shop,null,'opening',lookup) is distinct from '{"status":"unknown","retryable":false}'::jsonb
    or public.cash_read(other_shop,null,'opening',lookup) is distinct from '{"status":"unknown","retryable":false}'::jsonb then
    raise exception 'Se expuso el estado de una solicitud ajena'; end if;
  reset role;
  if (select count(*) from public.cash_shifts where laundry_id=shop)<>2
    or (select count(*) from public.audit_log where laundry_id=shop and action='cash_shift_opened')<>2
    or (select count(*) from public.audit_log where laundry_id=shop and action='cash_shift_finished')<>1 then
    raise exception 'Se duplicaron aperturas o registros de auditoría'; end if;
end $$;
rollback;
