-- Strict installation checks run before the legacy synthetic-tenant adapter.
begin;
create schema nuvora_company_test;
create extension if not exists dblink with schema extensions;
create table nuvora_company_test.people(label text primary key,id uuid not null);
insert into nuvora_company_test.people values
  ('owner',gen_random_uuid()),('candidate',gen_random_uuid()),('other',gen_random_uuid()),('clerk',gen_random_uuid());
insert into auth.users(id,email,email_confirmed_at)
select id,label||'@empresa.example.test',now() from nuvora_company_test.people;

create function public.company_test_result(query text) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare answer jsonb;
begin
  execute query into answer;
  return jsonb_build_object('value',answer);
exception when others then return jsonb_build_object('state',sqlstate,'message',sqlerrm);
end $$;
revoke all on function public.company_test_result(text) from public,anon;
grant execute on function public.company_test_result(text) to authenticated,service_role;
commit;

begin;

do $$
declare owner_id uuid; other_id uuid; candidate uuid; clerk uuid; shop uuid; main_branch uuid; other_branch uuid; register_id uuid; open_turn uuid;
  offer uuid; result jsonb; a_pid int; b_pid int; b text; claims jsonb;
  conn text:=format('host=127.0.0.1 port=%s dbname=%s user=postgres',current_setting('port'),current_database());
begin
  select id into strict owner_id from nuvora_company_test.people where label='owner';
  select id into strict other_id from nuvora_company_test.people where label='other';
  select id into strict candidate from nuvora_company_test.people where label='candidate';
  select id into strict clerk from nuvora_company_test.people where label='clerk';
  if has_function_privilege('authenticated','public.initialize_company(text,uuid)','execute')
    or has_function_privilege('authenticated','public.create_laundry(text,text)','execute')
    or has_function_privilege('authenticated','nuvora_private.create_laundry(text,text)','execute')
    or has_table_privilege('authenticated','nuvora_private.company_owner_change','insert') then
    raise exception 'Inicialización o transferencia con privilegios excesivos'; end if;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  begin perform public.initialize_company('No autorizada',owner_id);
    raise exception 'Se apropió de la instalación un usuario autenticado';
  exception when insufficient_privilege then null; end;
  reset role;

  perform extensions.dblink_connect('nuvora_company_a',conn);
  perform extensions.dblink_connect('nuvora_company_b',conn);
  select pid into a_pid from extensions.dblink('nuvora_company_a','select pg_backend_pid()') r(pid int);
  select pid into b_pid from extensions.dblink('nuvora_company_b','select pg_backend_pid()') r(pid int);
  perform extensions.dblink_exec('nuvora_company_a','set role service_role');
  perform extensions.dblink_exec('nuvora_company_b','set role service_role');
  perform extensions.dblink_exec('nuvora_company_b','set statement_timeout=''12s''');
  perform extensions.dblink_exec('nuvora_company_a','begin');
  select id into strict shop from extensions.dblink('nuvora_company_a',format(
    'select public.initialize_company(%L,%L)', 'Empresa única',owner_id)) r(id uuid);
  b:=format('select public.initialize_company(%L,%L)', 'Empresa concurrente',other_id);
  if extensions.dblink_send_query('nuvora_company_b',format('select public.company_test_result(%L)',b))<>1 then raise exception 'No arrancó el segundo alta'; end if;
  for attempt in 1..150 loop
    exit when a_pid=any(pg_blocking_pids(b_pid)); perform pg_sleep(0.02);
  end loop;
  if not a_pid=any(pg_blocking_pids(b_pid)) then raise exception 'El alta concurrente no esperó'; end if;
  perform extensions.dblink_exec('nuvora_company_a','commit');
  select value into result from extensions.dblink_get_result('nuvora_company_b') r(value jsonb);
  perform value from extensions.dblink_get_result('nuvora_company_b') r(value jsonb);
  if result->>'state' is distinct from '23505' or (select count(*) from public.laundries)<>1 then
    raise exception 'Se aceptó una segunda empresa: %',result; end if;
  if (select currency from public.laundries where id=shop) is distinct from 'DOP' then raise exception 'Moneda inicial incorrecta'; end if;
  begin delete from public.laundries where id=shop;
    raise exception 'Se eliminó la empresa';
  exception when insufficient_privilege then null; end;
  begin update public.memberships set active=false where laundry_id=shop and user_id=owner_id;
    raise exception 'Se desactivó el administrador general';
  exception when raise_exception then if sqlerrm<>'Rol o estado protegido' then raise; end if; end;
  begin delete from public.memberships where laundry_id=shop and user_id=owner_id;
    raise exception 'Se eliminó el administrador general';
  exception when raise_exception then
    if sqlerrm='Se eliminó el administrador general' then raise; end if;
  end;

  select id into strict main_branch from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Sucursal sin gerente') returning id into other_branch;
  insert into public.memberships(laundry_id,user_id,role) values(shop,candidate,'manager'),(shop,clerk,'cashier');
  perform set_config('request.jwt.claims','{"aal":"aal2","amr":[{"method":"totp"}]}',true);
  perform public.assign_staff_branches(shop,candidate,array[main_branch]);
  perform public.assign_staff_branches(shop,clerk,array[other_branch]);
  if not nuvora_private.branch_access(shop,other_branch) then raise exception 'La sucursal sin gerente no tiene administración'; end if;
  perform set_config('request.jwt.claim.sub',candidate::text,true);
  if nuvora_private.branch_access(shop,other_branch) or nuvora_private.staff_scope(shop,clerk,true) then
    raise exception 'El gerente administró fuera de su sucursal'; end if;
  begin
    perform public.company_admin(shop,'offer',clerk,'Oferta sin autorización');
    raise exception 'El gerente ofreció transferir la administración';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claims','{"aal":"aal1"}',true);
  begin
    perform public.company_admin(shop,'offer',candidate,'Sin segundo factor');
    raise exception 'Se aceptó una sesión sin MFA reciente';
  exception when insufficient_privilege then null; end;
  claims:=jsonb_build_object('aal','aal2','amr',jsonb_build_array(jsonb_build_object(
    'method','totp','timestamp',floor(extract(epoch from statement_timestamp())))));
  perform set_config('request.jwt.claims',claims::text,true);
  offer:=(public.company_admin(shop,'offer',candidate,'Oferta a cancelar')->>'id')::uuid;
  perform public.company_admin(shop,'cancel',offer);
  if not exists(select from nuvora_private.company_handoffs where id=offer and cancelled_by=owner_id) then
    raise exception 'La cancelación no quedó auditada'; end if;
  offer:=(public.company_admin(shop,'offer',candidate,'Oferta de vigencia corta')->>'id')::uuid;
  update nuvora_private.company_handoffs set offered_at=now()-interval '2 hours',expires_at=now()-interval '1 hour'
    where id=offer;
  perform set_config('request.jwt.claim.sub',candidate::text,true);
  begin
    perform public.company_admin(shop,'accept',offer);
    raise exception 'Se aceptó una propuesta vencida';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  offer:=(public.company_admin(shop,'offer',candidate,'Sucesión autorizada')->>'id')::uuid;
  register_id:=public.cash_command(shop,'save',null,jsonb_build_object('branch',main_branch,'name','Caja del administrador'));
  open_turn:=public.cash_command(shop,'open',register_id,jsonb_build_object('request',gen_random_uuid(),'fund','0'));
  perform set_config('request.jwt.claim.sub',candidate::text,true);
  begin
    perform public.company_admin(shop,'accept',offer);
    raise exception 'La transferencia dejó un turno abierto a nombre del administrador anterior';
  exception when check_violation then
    if sqlerrm not like 'Cierra los turnos%' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.cash_command(shop,'finish',open_turn,'{"reason":"Cierre para transferencia"}');
  if (public.company_admin(shop,'rename',null,'Empresa dominicana')->>'name') is distinct from 'Empresa dominicana' then
    raise exception 'El administrador no pudo editar los datos de empresa'; end if;

  -- Remote sessions need a committed proposal and memberships, so the separate
  -- transfer-concurrency block below uses the fixture committed by this DO.
  insert into nuvora_company_test.people values('shop',shop),('proposal',offer),('seat',other_branch);
  perform extensions.dblink_disconnect('nuvora_company_a');
  perform extensions.dblink_disconnect('nuvora_company_b');
end $$;
commit;

begin;
do $$
declare shop uuid; candidate uuid; owner_id uuid; other_id uuid; clerk uuid; offer uuid; seat uuid; main_seat uuid;
  register_id uuid; turn uuid; claims jsonb; stale jsonb;
  a_pid int; b_pid int; result jsonb; a text;
  conn text:=format('host=127.0.0.1 port=%s dbname=%s user=postgres',current_setting('port'),current_database());
begin
  select id into strict shop from nuvora_company_test.people where label='shop';
  select id into strict candidate from nuvora_company_test.people where label='candidate';
  select id into strict owner_id from nuvora_company_test.people where label='owner';
  select id into strict other_id from nuvora_company_test.people where label='other';
  select id into strict clerk from nuvora_company_test.people where label='clerk';
  select id into strict offer from nuvora_company_test.people where label='proposal';
  select id into strict seat from nuvora_company_test.people where label='seat';
  select id into strict main_seat from public.branches where laundry_id=shop and is_main;
  select id into strict register_id from public.cash_registers where laundry_id=shop and name='Caja del administrador';
  claims:=jsonb_build_object('aal','aal2','amr',jsonb_build_array(jsonb_build_object(
    'method','totp','timestamp',floor(extract(epoch from statement_timestamp())))));
  stale:=jsonb_set(claims,'{amr,0,timestamp}',to_jsonb(floor(extract(epoch from statement_timestamp()))-600));
  perform set_config('request.jwt.claim.sub',candidate::text,true);
  perform set_config('request.jwt.claims',stale::text,true);
  begin perform public.company_admin(shop,'accept',offer);
    raise exception 'Se aceptó MFA antiguo';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',other_id::text,true);
  perform set_config('request.jwt.claims',claims::text,true);
  begin perform public.company_admin(shop,'accept',offer);
    raise exception 'Otra cuenta aceptó la propuesta';
  exception when insufficient_privilege then null; end;

  perform extensions.dblink_connect('nuvora_company_a',conn);
  perform extensions.dblink_connect('nuvora_company_b',conn);
  select pid into a_pid from extensions.dblink('nuvora_company_a','select pg_backend_pid()') r(pid int);
  select pid into b_pid from extensions.dblink('nuvora_company_b','select pg_backend_pid()') r(pid int);
  perform extensions.dblink_exec('nuvora_company_a','set role authenticated');
  perform extensions.dblink_exec('nuvora_company_b','set role authenticated');
  perform extensions.dblink_exec('nuvora_company_a',format('set request.jwt.claim.sub=%L',owner_id));
  perform extensions.dblink_exec('nuvora_company_a',format('set request.jwt.claims=%L',claims::text));
  perform extensions.dblink_exec('nuvora_company_b',format('set request.jwt.claim.sub=%L',candidate));
  perform extensions.dblink_exec('nuvora_company_b',format('set request.jwt.claims=%L',claims::text));
  perform extensions.dblink_exec('nuvora_company_b','set statement_timeout=''12s''');
  a:=format('select public.company_admin(%L,''accept'',%L)',shop,offer);

  perform extensions.dblink_exec('nuvora_company_a','begin');
  perform extensions.dblink_exec('nuvora_company_a',format(
    'delete from public.membership_branches where (laundry_id,user_id,branch_id)=(%L,%L,%L)',shop,candidate,main_seat));
  perform extensions.dblink_send_query('nuvora_company_b',format('select public.company_test_result(%L)',a));
  for attempt in 1..150 loop
    exit when a_pid=any(pg_blocking_pids(b_pid)); perform pg_sleep(0.02);
  end loop;
  if not a_pid=any(pg_blocking_pids(b_pid)) then raise exception 'La transferencia no esperó la revocación'; end if;
  perform extensions.dblink_exec('nuvora_company_a','commit');
  select value into result from extensions.dblink_get_result('nuvora_company_b') r(value jsonb);
  perform value from extensions.dblink_get_result('nuvora_company_b') r(value jsonb);
  if result->>'state' is distinct from '42501' then raise exception 'Se transfirió la empresa al gerente revocado'; end if;
  perform value from extensions.dblink('nuvora_company_a',format(
    'select public.assign_staff_branches(%L,%L,array[%L]::uuid[])',shop,candidate,main_seat)) r(value text);

  perform extensions.dblink_exec('nuvora_company_a','begin');
  select value into turn from extensions.dblink('nuvora_company_a',format(
    'select public.cash_command(%L,''open'',%L,jsonb_build_object(''request'',gen_random_uuid(),''fund'',''0''))',
    shop,register_id)) r(value uuid);
  perform extensions.dblink_send_query('nuvora_company_b',format('select public.company_test_result(%L)',a));
  for attempt in 1..150 loop
    exit when a_pid=any(pg_blocking_pids(b_pid)); perform pg_sleep(0.02);
  end loop;
  if not a_pid=any(pg_blocking_pids(b_pid)) then raise exception 'La transferencia no esperó a Caja'; end if;
  perform extensions.dblink_exec('nuvora_company_a','commit');
  select value into result from extensions.dblink_get_result('nuvora_company_b') r(value jsonb);
  perform value from extensions.dblink_get_result('nuvora_company_b') r(value jsonb);
  if result->>'state' is distinct from '23514' then raise exception 'Se transfirió la empresa con turno abierto'; end if;
  perform value from extensions.dblink('nuvora_company_a',format(
    'select public.cash_command(%L,''finish'',%L,jsonb_build_object(''reason'',''Cierre del turno de prueba''))',
    shop,turn)) r(value text);

  perform extensions.dblink_exec('nuvora_company_a',format('set request.jwt.claim.sub=%L',candidate));
  perform extensions.dblink_exec('nuvora_company_a','begin');
  perform value from extensions.dblink('nuvora_company_a',a) r(value jsonb);
  if extensions.dblink_send_query('nuvora_company_b',format('select public.company_test_result(%L)',a))<>1 then
    raise exception 'No arrancó la segunda aceptación'; end if;
  for attempt in 1..150 loop
    exit when a_pid=any(pg_blocking_pids(b_pid)); perform pg_sleep(0.02);
  end loop;
  if not a_pid=any(pg_blocking_pids(b_pid)) then raise exception 'La aceptación concurrente no esperó'; end if;
  perform extensions.dblink_exec('nuvora_company_a','commit');
  select value into result from extensions.dblink_get_result('nuvora_company_b') r(value jsonb);
  perform value from extensions.dblink_get_result('nuvora_company_b') r(value jsonb);
  if result->>'state' is distinct from '42501'
    or (select count(*) from public.memberships where laundry_id=shop and role='owner' and active)<>1
    or not exists(select from public.memberships where laundry_id=shop and user_id=candidate and role='owner' and active)
    or not exists(select from public.memberships where laundry_id=shop and user_id=owner_id and role='operator' and not active)
    or not exists(select from nuvora_private.company_handoffs where id=offer and accepted_at is not null and outgoing=owner_id and incoming=candidate)
    or exists(select from nuvora_private.company_owner_change) then raise exception 'Transferencia no atómica o no auditada: %',result; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  if public.my_role(shop) is not null or nuvora_private.branch_access(shop,seat) then raise exception 'La sesión anterior conservó permisos'; end if;
  perform set_config('request.jwt.claim.sub',candidate::text,true);
  if not nuvora_private.branch_access(shop,seat) then raise exception 'El nuevo administrador no accede a todas las sucursales'; end if;
  perform public.set_staff_active(shop,clerk,false);
  perform set_config('request.jwt.claim.sub',clerk::text,true);
  if public.my_role(shop) is not null or nuvora_private.branch_access(shop,seat) then raise exception 'El empleado desactivado conservó permisos'; end if;
  perform extensions.dblink_disconnect('nuvora_company_a');
  perform extensions.dblink_disconnect('nuvora_company_b');
end $$;
drop function public.company_test_result(text);
commit;
