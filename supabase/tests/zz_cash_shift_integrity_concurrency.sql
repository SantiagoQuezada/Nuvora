create extension if not exists dblink with schema extensions;

create function public.test_cash_close_outcome(statement text) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare result jsonb;
begin
  execute statement into result;
  return jsonb_build_object('ok',true,'result',result);
exception when others then
  return jsonb_build_object('sqlstate',sqlstate,'message',sqlerrm);
end $$;
grant execute on function public.test_cash_close_outcome(text) to authenticated;

begin;
do $$
declare owner_id uuid:=gen_random_uuid(); cashier_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid();
  shop uuid; branch uuid; main_id uuid; box uuid;
begin
  insert into auth.users(id,email) values(owner_id,'race-close-owner@example.invalid'),(cashier_id,'race-close-cashier@example.invalid'),
    (manager_id,'race-close-manager@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Carreras de cierre de caja','DOP');
  select id into main_id from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Sucursal de carrera') returning id into branch;
  insert into public.memberships(laundry_id,user_id,role,staff_name) values(shop,cashier_id,'cashier','Cajera de prueba'),(shop,manager_id,'manager','Supervisor');
  insert into public.membership_branches values(shop,cashier_id,branch),(shop,manager_id,branch) on conflict do nothing;
  box:=public.cash_command(shop,'save',null,jsonb_build_object('branch',branch,'name','Caja de carrera'));
  perform public.cash_command(shop,'assign',box,jsonb_build_object('revision',0,'users',array[cashier_id]));
  perform set_config('nuvora.cash_close_fixture',jsonb_build_object('shop',shop,'branch',branch,'main',main_id,'box',box,
    'owner',owner_id,'cashier',cashier_id,'manager',manager_id)::text,false);
end $$;
commit;

do $$
declare
  f jsonb:=current_setting('nuvora.cash_close_fixture')::jsonb;
  shop uuid:=(f->>'shop')::uuid; branch uuid:=(f->>'branch')::uuid; box uuid:=(f->>'box')::uuid; main_id uuid:=(f->>'main')::uuid;
  owner_id uuid:=(f->>'owner')::uuid; cashier_id uuid:=(f->>'cashier')::uuid; manager_id uuid:=(f->>'manager')::uuid;
  scenario integer; first_pid integer; second_pid integer; waited boolean;
  expected_code text; expected_message text; first_actor uuid; second_actor uuid; first_sql text; second_sql text;
  archive_sql text:=format('select public.manage_branch_retirement(%L,%L,''archive'')',shop,branch);
  restore_sql text:=format('select public.manage_branch_retirement(%L,%L,''restore'')',shop,branch);
  set_seat_sql text; open_sql text; finish_sql text; revision int; request_key uuid; active_shift uuid; result jsonb; rival jsonb;
  dsn text:=format('host=127.0.0.1 port=%s dbname=%s user=postgres',current_setting('port'),current_database());
begin
  perform extensions.dblink_connect('close_a',dsn);
  perform extensions.dblink_connect('close_b',dsn);
  for scenario in 1..7 loop
    select pid into first_pid from extensions.dblink('close_a','select pg_backend_pid()') r(pid int);
    select pid into second_pid from extensions.dblink('close_b','select pg_backend_pid()') r(pid int);
    perform extensions.dblink_exec('close_a','set role authenticated');
    perform extensions.dblink_exec('close_b','set role authenticated');
    perform extensions.dblink_exec('close_b','set statement_timeout=''12s''');
    request_key:=gen_random_uuid();
    open_sql:=format('select to_jsonb(public.cash_command(%L,''open'',%L,%L))',shop,box,jsonb_build_object('request',request_key,'fund','17.53'));
    set_seat_sql:=format('select to_jsonb(public.assign_staff_branches(%L,%L,%L))',shop,cashier_id,array[main_id,branch]);
    first_actor:=owner_id;
    second_actor:=cashier_id;
    expected_code:='42501';
    expected_message:='Sucursal no autorizada';
    case scenario
      when 1 then
        first_actor:=cashier_id; second_actor:=owner_id;
        first_sql:=open_sql; second_sql:=archive_sql;
        expected_code:='P0001'; expected_message:='Finaliza los turnos de caja abiertos antes de archivar la sucursal';
      when 2 then
        first_sql:=archive_sql; second_sql:=open_sql;
      when 3 then
        first_sql:=format('select to_jsonb(public.assign_staff_branches(%L,%L,%L))',shop,cashier_id,array[main_id]);
        second_sql:=open_sql;
      when 4 then
        first_sql:=format('select to_jsonb(public.set_staff_active(%L,%L,false))',shop,cashier_id);
        select r.revision into revision from public.cash_registers r where r.id=box;
        second_actor:=owner_id;
        second_sql:=format('select to_jsonb(public.cash_command(%L,''assign'',%L,%L))',shop,box,
          jsonb_build_object('revision',revision,'users',array[cashier_id]));
        expected_code:='P0001'; expected_message:='Selecciona únicamente cajeros activos con acceso a la sucursal';
      when 5 then
        perform extensions.dblink_exec('close_a',format('set request.jwt.claim.sub=%L',cashier_id));
        select v into active_shift from extensions.dblink('close_a',replace(open_sql,'to_jsonb(','(')) r(v uuid);
        finish_sql:=format('select to_jsonb(public.cash_command(%L,''finish'',%L,%L))',shop,active_shift,'{"reason":"Resuelto por propietario"}');
        first_sql:=format('select to_jsonb(public.assign_staff_branches(%L,%L,%L))',shop,manager_id,array[main_id]);
        second_actor:=manager_id; second_sql:=finish_sql;
      when 6 then
        first_sql:=finish_sql; second_sql:=open_sql;
        expected_code:=null;
      when 7 then
        perform extensions.dblink_exec('close_a','reset role');
        first_sql:=format('with changed as (update auth.users set encrypted_password=''synthetic-test-hash'',raw_app_meta_data=%L where id=%L returning 1) select to_jsonb(count(*)) from changed',
          '{"nuvora_password_change":true}',cashier_id);
        second_sql:=open_sql;
        expected_code:='42501'; expected_message:='insufficient_privilege';
    end case;

    perform extensions.dblink_exec('close_a',format('set request.jwt.claim.sub=%L',first_actor));
    perform extensions.dblink_exec('close_b',format('set request.jwt.claim.sub=%L',second_actor));
    perform extensions.dblink_exec('close_a','begin');
    select v into result from extensions.dblink('close_a',format('select public.test_cash_close_outcome(%L)',first_sql)) r(v jsonb);
    if result->>'ok' is distinct from 'true' then raise exception 'Fallo de la primera operación del escenario %: %',scenario,result; end if;
    if extensions.dblink_send_query('close_b',format('select public.test_cash_close_outcome(%L)',second_sql))<>1 then
      raise exception 'No se inició la conexión competidora'; end if;
    waited:=false;
    for attempt in 1..100 loop
      if first_pid=any(pg_blocking_pids(second_pid)) then waited:=true; exit; end if;
      perform pg_sleep(0.02);
    end loop;
    if not waited then raise exception 'El escenario % no compartió el bloqueo de autorización o integridad',scenario; end if;
    perform extensions.dblink_exec('close_a','commit');
    select v into rival from extensions.dblink_get_result('close_b') r(v jsonb);
    perform v from extensions.dblink_get_result('close_b') r(v jsonb);
    if (expected_code is null and rival->>'ok' is distinct from 'true')
      or (expected_code is not null and (rival->>'sqlstate' is distinct from expected_code or rival->>'message' is distinct from expected_message)) then
      raise exception 'Resultado inesperado de la segunda operación en %: %',scenario,rival;
    end if;

    perform extensions.dblink_exec('close_a',format('set request.jwt.claim.sub=%L',owner_id));
    case scenario
      when 1 then
        -- Reconnect after the first client loses its session and recovers from another connection.
        perform extensions.dblink_disconnect('close_a');
        perform extensions.dblink_connect('close_a',dsn);
        perform extensions.dblink_exec('close_a','set role authenticated');
        perform extensions.dblink_exec('close_b',format('set request.jwt.claim.sub=%L',cashier_id));
        select v into rival from extensions.dblink('close_b',format('select public.cash_read(%L,null,''opening'',%L)',shop,
          jsonb_build_object('id',box,'request',request_key))) r(v jsonb);
        if rival->>'status' is distinct from 'open' or rival->>'id' is distinct from result->>'result' then
          raise exception 'Falló la recuperación tras perder la conexión'; end if;
        select v into rival from extensions.dblink('close_b',open_sql) r(v jsonb);
        if rival is distinct from result->'result' then raise exception 'El reintento no devolvió el turno original'; end if;
        perform extensions.dblink_exec('close_a',format('set request.jwt.claim.sub=%L',owner_id));
        perform v from extensions.dblink('close_a',format('select to_jsonb(public.cash_command(%L,''finish'',%L,%L))',shop,
          result->>'result','{"reason":"Preparar la siguiente carrera"}')) r(v jsonb);
      when 2 then perform v from extensions.dblink('close_a',restore_sql) r(v jsonb);
      when 3 then perform v from extensions.dblink('close_a',set_seat_sql) r(v jsonb);
      when 4 then perform v from extensions.dblink('close_a',format('select to_jsonb(public.set_staff_active(%L,%L,true))',shop,cashier_id)) r(v jsonb);
      when 5 then
        if not exists(select 1 from public.cash_shifts where id=active_shift and status='open') then
          raise exception 'La revocación transfirió o finalizó el turno'; end if;
      when 6 then
        if (select count(*) from public.cash_shifts where laundry_id=shop and status='open')<>1 then
          raise exception 'La finalización concurrente duplicó los activos'; end if;
        perform v from extensions.dblink('close_a',format('select to_jsonb(public.cash_command(%L,''finish'',%L,%L))',shop,
          rival->>'result','{"reason":"Fin de la prueba concurrente"}')) r(v jsonb);
      when 7 then null;
    end case;
  end loop;
  perform extensions.dblink_disconnect('close_a');
  perform extensions.dblink_disconnect('close_b');
end $$;
drop function public.test_cash_close_outcome(text);
