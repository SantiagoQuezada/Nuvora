begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); cashier_id uuid:=gen_random_uuid(); other_id uuid:=gen_random_uuid();
  shop uuid; foreign_shop uuid; root_branch uuid; branch uuid; foreign_branch uuid; box uuid; shift_key uuid; recovered uuid; extra_box uuid;
  request_key uuid:=gen_random_uuid(); command jsonb; result jsonb;
begin
  insert into auth.users(id,email) values
    (owner_id,'close-owner@example.invalid'),(manager_id,'close-manager@example.invalid'),
    (cashier_id,'close-cashier@example.invalid'),(other_id,'close-foreign@example.invalid');
  perform set_config('request.jwt.claim.sub',other_id::text,true);
  foreign_shop:=public.create_laundry('Ajenos cierre','DOP');
  select id into foreign_branch from public.branches where laundry_id=foreign_shop and is_main;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Cierre de caja','DOP');
  select id into root_branch from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Mostrador original') returning id into branch;
  insert into public.memberships(laundry_id,user_id,role,staff_name) values
    (shop,manager_id,'manager','Supervisor de caja'),(shop,cashier_id,'cashier','Cajera original');
  insert into public.membership_branches values(shop,manager_id,branch),(shop,cashier_id,branch) on conflict do nothing;

  if has_table_privilege('authenticated','public.cash_register_staff','SELECT')
    or has_table_privilege('authenticated','public.cash_shifts','UPDATE')
    or has_function_privilege('authenticated','nuvora_private.cash_responsible_enabled(uuid,uuid,uuid,uuid)','EXECUTE')
    or has_function_privilege('anon','public.cash_read(uuid,uuid,text,jsonb)','EXECUTE') then raise exception 'Privilegios directos de Caja'; end if;
  set local role authenticated;
  begin
    perform 1 from public.cash_registers;
    raise exception 'Se concedió acceso directo';
  exception when insufficient_privilege then
    if sqlerrm<>'permission denied for table cash_registers' then raise; end if;
  end;
  box:=public.cash_command(shop,'save',null,jsonb_build_object('branch',branch,'name','Caja original'));
  extra_box:=public.cash_command(shop,'save',null,jsonb_build_object('branch',branch,'name','Auxiliar'));
  perform public.cash_command(shop,'assign',box,jsonb_build_object('revision',0,'users',array[cashier_id]));
  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  command:=jsonb_build_object('request',request_key,'fund','75.25','notes','Confirmación de prueba');
  shift_key:=public.cash_command(shop,'open',box,command);
  if public.cash_command(shop,'open',box,command) is distinct from shift_key then raise exception 'La apertura se duplicó'; end if;
  begin
    perform public.cash_command(shop,'open',box,command||'{"fund":"75.26"}');
    raise exception 'Se reutilizó la solicitud con otro fondo';
  exception when raise_exception then
    if sqlerrm<>'La solicitud de apertura ya se utilizó con otros datos' then raise; end if;
  end;
  if public.cash_read(shop,null,'opening',jsonb_build_object('request',request_key,'id',box))->>'status' is distinct from 'open' then
    raise exception 'La recuperación no encontró la apertura'; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  if public.cash_read(shop,null,'opening',jsonb_build_object('request',request_key,'id',box)) is not null then
    raise exception 'Un usuario recuperó una solicitud enviada por otra persona'; end if;
  if public.manage_branch_retirement(shop,branch,'inspect')->>'cash_open' is distinct from 'true' then
    raise exception 'El análisis previo omitió el turno abierto'; end if;
  begin
    perform public.manage_branch_retirement(shop,branch,'archive');
    raise exception 'Se archivó una sucursal con caja abierta';
  exception when raise_exception then
    if sqlerrm<>'Finaliza los turnos de caja abiertos antes de archivar la sucursal' then raise; end if;
  end;
  begin
    perform public.cash_command(shop,'assign',box,'{"revision":1,"users":[]}');
    raise exception 'Se retiró responsable activo';
  exception when raise_exception then
    if sqlerrm<>'El responsable de un turno abierto debe conservar su asignación' then raise; end if;
  end;
  reset role;
  begin
    update public.branches set active=false where id=branch;
    raise exception 'Una actualización directa desactivó la sucursal con turno abierto';
  exception when raise_exception then
    if sqlerrm<>'Finaliza los turnos de caja abiertos antes de archivar la sucursal' then raise; end if;
  end;
  set local role authenticated;
  perform public.set_staff_active(shop,cashier_id,false);
  result:=public.cash_read(shop,branch,'shifts','{}');
  if result#>>'{shifts,0,needs_supervision}' is distinct from 'true'
    or result#>>'{shifts,0,responsible_name}' is distinct from 'Cajera original' then
    raise exception 'El turno no conservó al responsable desactivado'; end if;
  perform public.set_staff_active(shop,cashier_id,true);
  perform public.assign_staff_branches(shop,cashier_id,array[root_branch]);
  if public.cash_read(shop,branch,'shifts','{}')#>>'{shifts,0,needs_supervision}' is distinct from 'true' then
    raise exception 'La revocación por sucursal no se reflejó en Caja'; end if;
  perform public.assign_staff_branches(shop,cashier_id,array[root_branch,branch]);
  reset role;
  update public.memberships set role='operator' where laundry_id=shop and user_id=cashier_id;
  set local role authenticated;
  if public.cash_read(shop,branch,'shifts','{}')#>>'{shifts,0,needs_supervision}' is distinct from 'true' then
    raise exception 'El cambio de rol no se reflejó en Caja'; end if;
  reset role;
  update public.memberships set role='cashier' where laundry_id=shop and user_id=cashier_id;
  update auth.users set encrypted_password='synthetic-test-hash',raw_app_meta_data='{"nuvora_password_change":true}' where id=cashier_id;
  set local role authenticated;
  if public.cash_read(shop,branch,'shifts','{}')#>>'{shifts,0,needs_supervision}' is distinct from 'true' then
    raise exception 'La revocación de seguridad no se reflejó en Caja'; end if;
  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  begin
    perform public.cash_command(shop,'finish',shift_key,'{"reason":"No permitido"}');
    raise exception 'La cuenta revocada pudo finalizar';
  exception when insufficient_privilege then
    if sqlerrm<>'insufficient_privilege' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  recovered:=public.cash_command(shop,'finish',shift_key,'{"reason":"Resuelto por supervisión"}');
  if recovered is distinct from shift_key or public.cash_command(shop,'finish',shift_key,'{"reason":"Resuelto por supervisión"}') is distinct from shift_key then
    raise exception 'La finalización supervisada no fue idempotente'; end if;

  reset role;
  update auth.users set raw_app_meta_data='{}' where id=cashier_id;
  update public.branches set name='Mostrador posterior' where id=branch;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  set local role authenticated;
  perform public.cash_command(shop,'save',box,jsonb_build_object('revision',1,'branch',branch,'name','Caja posterior'));
  result:=public.cash_read(shop,branch,'history','{"register":"Caja original"}');
  if result#>>'{shifts,0,register_name}' is distinct from 'Caja original'
    or result#>>'{shifts,0,branch_name}' is distinct from 'Mostrador original'
    or result#>>'{shifts,0,legacy_names}' is distinct from 'false' then raise exception 'Cambió la interpretación histórica'; end if;
  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  if public.cash_read(shop,null,'opening',jsonb_build_object('request',request_key,'id',box))->>'status' is distinct from 'finished'
    or public.cash_command(shop,'open',box,command) is distinct from shift_key then raise exception 'Una recuperación reabrió un turno finalizado'; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.cash_command(shop,'assign',box,'{"revision":2,"users":[]}');
  perform public.manage_branch_retirement(shop,branch,'archive');
  result:=public.cash_read(shop,branch,'summary','{}');
  if result#>>'{metrics,active}' is distinct from '2' or result#>>'{metrics,available}' is distinct from '0'
    or public.cash_read(shop,branch,'history','{}')->>'total' is distinct from '1' then
    raise exception 'Los indicadores o el historial son incorrectos con la sucursal archivada'; end if;

  reset role;
  if (select count(*) from public.audit_log where laundry_id=shop and action='cash_shift_opened')<>1
    or (select count(*) from public.audit_log where laundry_id=shop and action='cash_shift_finished')<>1
    or not exists(select 1 from public.audit_log where laundry_id=shop and action='cash_staff_changed' and (cash_context->'added') ? cashier_id::text)
    or not exists(select 1 from public.audit_log where laundry_id=shop and action='cash_staff_changed' and (cash_context->'removed') ? cashier_id::text)
    or not exists(select 1 from public.audit_log where laundry_id=shop and action='cash_register_changed' and cash_context->>'previous_name'='Caja original')
    or exists(select 1 from public.payments where laundry_id=shop) or exists(select 1 from public.invoices where laundry_id=shop)
    or exists(select 1 from public.expenses where laundry_id=shop) then raise exception 'Auditoría duplicada, incompleta o con movimientos financieros'; end if;
  begin
    update public.cash_shifts set branch_id=root_branch where id=shift_key;
    raise exception 'Se desalineó la sucursal del turno';
  exception when foreign_key_violation then
    if sqlerrm not like '%cash_shift_register_scope_fkey%' then raise; end if;
  end;
  begin
    update public.cash_shifts set currency='USD' where id=shift_key;
    raise exception 'Se desalineó la moneda del turno';
  exception when foreign_key_violation then
    if sqlerrm not like '%cash_shift_register_scope_fkey%' then raise; end if;
  end;
  begin
    update public.cash_shifts set laundry_id=foreign_shop,branch_id=foreign_branch where id=shift_key;
    raise exception 'Se desalineó la lavandería del turno';
  exception when foreign_key_violation then
    if sqlstate<>'23503' or sqlerrm not like '%cash_shift%' then raise; end if;
  end;
  update public.cash_shifts set register_name_snapshot=null,branch_name_snapshot=null where id=shift_key;
  set local role authenticated;
  if public.cash_read(shop,branch,'history','{}')#>>'{shifts,0,legacy_names}' is distinct from 'true' then
    raise exception 'Se inventó un snapshot para un registro anterior'; end if;
end $$;
rollback;
