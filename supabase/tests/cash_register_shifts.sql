begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); manager uuid:=gen_random_uuid(); cashier uuid:=gen_random_uuid();
  inactive_user uuid:=gen_random_uuid(); operator_id uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
  shop uuid; foreign_shop uuid; branch uuid; second uuid; foreign_branch uuid; main_box uuid; other_box uuid; remote_box uuid;
  turn uuid; turn2 uuid; req uuid:=gen_random_uuid(); payload jsonb; result jsonb; today text;
begin
  insert into auth.users(id,email) values
    (owner_id,'cash-owner@example.invalid'), (manager,'cash-manager@example.invalid'), (cashier,'cash-cashier@example.invalid'),
    (inactive_user,'cash-inactive@example.invalid'),(operator_id,'cash-operator@example.invalid'),(outsider,'cash-foreign@example.invalid');
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  foreign_shop:=public.create_laundry('Otra caja','DOP');
  select id into foreign_branch from public.branches where laundry_id=foreign_shop and is_main;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Caja de prueba','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Sucursal remota') returning id into second;
  insert into public.memberships(laundry_id,user_id,role,active,staff_name) values
    (shop,manager,'manager',true,'Admin local'),(shop,cashier,'cashier',true,'Ana Caja'),
    (shop,inactive_user,'cashier',false,'Usuario inactivo'),(shop,operator_id,'operator',true,'Operador');
  insert into public.membership_branches values (shop,manager,branch),(shop,cashier,branch),(shop,inactive_user,branch),(shop,operator_id,branch) on conflict do nothing;
  if has_table_privilege('authenticated','public.cash_shifts','UPDATE') or has_table_privilege('authenticated','public.cash_registers','DELETE')
    or has_function_privilege('anon','public.cash_read(uuid,uuid,text,jsonb)','EXECUTE') then raise exception 'Permisos directos de Caja'; end if;

  set local role authenticated;
  main_box:=public.cash_command(shop,'save',null,jsonb_build_object('branch',branch,'name','Mostrador'));
  other_box:=public.cash_command(shop,'save',null,jsonb_build_object('branch',branch,'name','Auxiliar'));
  remote_box:=public.cash_command(shop,'save',null,jsonb_build_object('branch',second,'name','Mostrador'));
  begin
    perform public.cash_command(shop,'save',null,jsonb_build_object('branch',branch,'name',' Mostrador '));
    raise exception 'Se aceptó el nombre duplicado';
  exception when raise_exception then if sqlerrm not like 'Ya existe una caja%' then raise; end if; end;
  begin
    perform public.cash_command(shop,'save',null,jsonb_build_object('branch',foreign_branch,'name','Caja ajena'));
    raise exception 'Se creó una caja en la lavandería ajena';
  exception when insufficient_privilege then null; end;
  begin
    perform public.cash_command(shop,'assign',main_box,jsonb_build_object('users',array[inactive_user],'revision',0));
    raise exception 'Se asignó un usuario inactivo';
  exception when raise_exception then if sqlerrm not like 'Selecciona únicamente cajeros activos%' then raise; end if; end;
  perform public.cash_command(shop,'assign',main_box,jsonb_build_object('users',array[cashier],'revision',0));
  perform set_config('request.jwt.claim.sub',cashier::text,true);
  if public.cash_read(shop,branch,'registers','{}')->>'total' is distinct from '1' then raise exception 'Cajero vio una caja sin asignación'; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.cash_command(shop,'assign',other_box,jsonb_build_object('users',array[cashier],'revision',0));
  result:=public.cash_read(shop,null,'summary','{}');
  if result#>>'{metrics,registered}' is distinct from '3' or result#>>'{metrics,available}' is distinct from '3'
    or (select count(distinct row->>'number') from jsonb_array_elements(result->'registers') row)<>3 then raise exception 'Cajas o códigos inválidos'; end if;

  perform set_config('request.jwt.claim.sub',manager::text,true);
  if public.cash_read(shop,null,'summary','{}')#>>'{metrics,registered}' is distinct from '2' then raise exception 'Administrador vio otra sucursal'; end if;
  begin
    perform public.cash_read(shop,second,'summary','{}'); raise exception 'El administrador accedió a otra sucursal';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',operator_id::text,true);
  begin
    perform public.cash_read(shop,null,'summary','{}'); raise exception 'El operador entró a Caja';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  begin
    perform public.cash_read(shop,null,'history','{}'); raise exception 'La otra lavandería entró a Caja';
  exception when insufficient_privilege then null; end;

  perform set_config('request.jwt.claim.sub',cashier::text,true);
  begin
    perform public.cash_command(shop,'open',remote_box,jsonb_build_object('request',gen_random_uuid(),'fund','0'));
    raise exception 'Cajero abrió otra sucursal';
  exception when insufficient_privilege then null; end;
  begin
    perform public.cash_command(shop,'open',main_box,jsonb_build_object('request',req,'fund','-1'));
    raise exception 'Se aceptó fondo negativo';
  exception when raise_exception then if sqlerrm not like 'Indica un fondo inicial válido%' then raise; end if; end;
  begin
    perform public.cash_command(shop,'open',main_box,jsonb_build_object('request',req,'fund','1.001'));
    raise exception 'Se aceptó exceso de precisión';
  exception when raise_exception then if sqlerrm not like 'Indica un fondo inicial válido%' then raise; end if; end;
  payload:=jsonb_build_object('request',req,'fund','0','notes','Turno de prueba');
  turn:=public.cash_command(shop,'open',main_box,payload);
  if public.cash_command(shop,'open',main_box,payload) is distinct from turn then raise exception 'Se duplicó el reintento'; end if;
  begin
    perform public.cash_command(shop,'open',main_box,jsonb_build_object('request',gen_random_uuid(),'fund','0'));
    raise exception 'Se aceptó otro turno en la misma caja';
  exception when raise_exception then if sqlerrm not like 'La caja ya tiene%' then raise; end if; end;
  begin
    perform public.cash_command(shop,'open',other_box,jsonb_build_object('request',gen_random_uuid(),'fund','0'));
    raise exception 'Se aceptó otro turno del responsable';
  exception when raise_exception then if sqlerrm not like 'El responsable ya tiene%' then raise; end if; end;

  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  begin
    perform public.cash_command(shop,'toggle',main_box,'{"active":false,"revision":1}');
    raise exception 'Se desactivó la caja abierta';
  exception when raise_exception then if sqlerrm not like 'Finaliza el turno abierto%' then raise; end if; end;
  perform set_config('request.jwt.claim.sub',manager::text,true);
  perform public.cash_command(shop,'finish',turn,'{"reason":"Fin de prueba"}');
  if public.cash_command(shop,'finish',turn,'{"reason":"Fin de prueba"}') is distinct from turn then raise exception 'Se duplicó la finalización'; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  begin
    perform public.cash_command(shop,'save',main_box,jsonb_build_object('branch',second,'name','Traslado','revision',1));
    raise exception 'Se movió una caja con historial';
  exception when raise_exception then if sqlerrm not like 'Una caja con historial%' then raise; end if; end;
  perform public.cash_command(shop,'toggle',main_box,'{"active":false,"revision":1}');
  perform public.cash_command(shop,'toggle',main_box,'{"active":true,"revision":2}');
  turn2:=public.cash_command(shop,'open',other_box,jsonb_build_object('request',gen_random_uuid(),'fund','25.15','responsible',cashier));
  result:=public.cash_read(shop,branch,'summary','{}');
  if result#>>'{metrics,opened}' is distinct from '1' or (result#>>'{metrics,funds,0,amount}')::numeric is distinct from 25.15 then
    raise exception 'El resumen no reflejó el fondo de turnos abiertos';
  end if;
  today:=(now() at time zone 'America/Santo_Domingo')::date::text;
  result:=public.cash_read(shop,branch,'history',jsonb_build_object('responsible','Ana Caja','state','finished','from',today,'to',today));
  if result->>'total' is distinct from '1' or result#>>'{shifts,0,finish_reason}' is distinct from 'Fin de prueba'
    or result#>>'{shifts,0,finished_by_name}' is distinct from 'Admin local' then raise exception 'El historial o sus filtros perdieron datos'; end if;

  reset role;
  update public.memberships set active=false where laundry_id=shop and user_id=cashier;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',cashier::text,true);
  begin
    perform public.cash_command(shop,'open',main_box,jsonb_build_object('request',gen_random_uuid(),'fund','0'));
    raise exception 'Un usuario inactivo abrió turno';
  exception when insufficient_privilege then null; end;
  reset role;
  if exists(select 1 from public.payments where laundry_id=shop) or exists(select 1 from public.expenses where laundry_id=shop)
    or exists(select 1 from public.invoices where laundry_id=shop) or exists(select 1 from public.orders where laundry_id=shop)
    or (select count(*) from public.audit_log where laundry_id=shop and action='cash_shift_opened')<>2
    or (select count(*) from public.audit_log where laundry_id=shop and action='cash_shift_finished')<>1 then
    raise exception 'El fondo inicial generó datos financieros o se duplicó la auditoría';
  end if;
  if not exists(select 1 from public.cash_shifts where id=turn2 and opened_by=owner_id and responsible_id=cashier and currency='DOP') then
    raise exception 'La apertura no conservó al responsable, registrador o moneda';
  end if;
end $$;
rollback;
