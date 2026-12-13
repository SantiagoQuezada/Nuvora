create extension if not exists dblink with schema extensions;
do $$
declare
  actor uuid:=gen_random_uuid(); shop uuid; branch uuid; first_box uuid; second_box uuid;
  first_pid int; second_pid int; candidate uuid; winning uuid; denied uuid; call_sql text; result uuid;
  waited boolean; test_same_box boolean;
  dsn text:=format('host=127.0.0.1 port=%s dbname=%s user=postgres',current_setting('port'),current_database());
begin
  perform extensions.dblink_connect('cash_a',dsn);
  perform extensions.dblink_connect('cash_b',dsn);
  select pid into first_pid from extensions.dblink('cash_a','select pg_backend_pid()') a(pid int);
  select pid into second_pid from extensions.dblink('cash_b','select pg_backend_pid()') b(pid int);
  perform extensions.dblink_exec('cash_b','set statement_timeout=''12s''');
  perform extensions.dblink_exec('cash_a',format('insert into auth.users(id,email) values(%L,%L)',actor,'cash-race@example.invalid'));
  perform extensions.dblink_exec('cash_a',format('set request.jwt.claim.sub=%L',actor));
  perform extensions.dblink_exec('cash_b',format('set request.jwt.claim.sub=%L',actor));
  select id into shop from extensions.dblink('cash_a','select public.create_laundry(''Aperturas concurrentes'',''DOP'')') r(id uuid);
  select id into branch from extensions.dblink('cash_a',format('select id from public.branches where laundry_id=%L and is_main',shop)) r(id uuid);
  select id into first_box from extensions.dblink('cash_a',format('select public.cash_command(%L,''save'',null,%L)',shop,
    jsonb_build_object('branch',branch,'name','Caja concurrente A'))) r(id uuid);
  select id into second_box from extensions.dblink('cash_a',format('select public.cash_command(%L,''save'',null,%L)',shop,
    jsonb_build_object('branch',branch,'name','Caja concurrente B'))) r(id uuid);
  foreach test_same_box in array array[true,false] loop
    perform extensions.dblink_exec('cash_a','begin');
    select id into winning from extensions.dblink('cash_a',format('select public.cash_command(%L,''open'',%L,%L)',shop,first_box,
      jsonb_build_object('request',gen_random_uuid(),'fund','0'))) r(id uuid);
    candidate:=case when test_same_box then first_box else second_box end;
    call_sql:=format('select public.cash_command(%L,''open'',%L,%L)',shop,candidate,jsonb_build_object('request',gen_random_uuid(),'fund','10'));
    if extensions.dblink_send_query('cash_b',call_sql)<>1 then raise exception 'No se inició la segunda conexión'; end if;
    waited:=false;
    for attempt in 1..75 loop
      if first_pid=any(pg_blocking_pids(second_pid)) then waited:=true; exit; end if;
      perform pg_sleep(0.02);
    end loop;
    if not waited then raise exception 'La apertura competidora no esperó la transacción activa'; end if;
    perform extensions.dblink_exec('cash_a','commit');
    select id into denied from extensions.dblink_get_result('cash_b',false) r(id uuid);
    if denied is not null or extensions.dblink_error_message('cash_b') not like '%ya tiene un turno abierto%' then
      raise exception 'Se admitió una apertura concurrente incompatible';
    end if;
    perform id from extensions.dblink_get_result('cash_b',false) r(id uuid);
    if (select count(*) from public.cash_shifts where laundry_id=shop and status='open')<>1 then raise exception 'Se duplicó el turno activo'; end if;
    select id into result from extensions.dblink('cash_a',format('select public.cash_command(%L,''finish'',%L,%L)',shop,winning,
      '{"reason":"Fin de prueba concurrente"}')) r(id uuid);
    if result is distinct from winning then raise exception 'No se finalizó el turno ganador'; end if;
  end loop;
  perform extensions.dblink_disconnect('cash_a');
  perform extensions.dblink_disconnect('cash_b');
end $$;
