create extension if not exists dblink with schema extensions;
create function public.test_closure_result(statement text) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare result jsonb;
begin
  execute statement into result;
  return jsonb_build_object('result',result);
exception when others then
  return jsonb_build_object('code',sqlstate,'message',sqlerrm);
end $$;
revoke all on function public.test_closure_result(text) from public,anon;
grant execute on function public.test_closure_result(text) to authenticated;

-- Fixtures are committed only in the disposable test database so both sessions see them.
begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid();
  shop uuid; branch uuid; box uuid; turn uuid; customer uuid; service uuid; category uuid;
  charge uuid; collection_key uuid:=gen_random_uuid(); component uuid; expense uuid; ord uuid; paid jsonb;
begin
  insert into auth.users(id,email) values(owner_id,'race-close-owner@example.invalid'),(manager_id,'race-close-manager@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Carreras de cierre','DOP');
  select id into strict branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.memberships(laundry_id,user_id,role) values(shop,manager_id,'manager');
  insert into public.membership_branches values(shop,manager_id,branch) on conflict do nothing;
  insert into public.customers(laundry_id,name) values(shop,'Cliente de cierre') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado de cierre','pieza',100) returning id into service;
  select id into strict category from public.expense_categories where laundry_id=shop and legacy_code='otros';
  box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja de carreras','branch',branch));
  turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund',100));
  for i in 1..2 loop
    ord:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
      jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    if i=1 then
      paid:=public.internal_billing(shop,branch,'collect',jsonb_build_object('order',ord,'balance',100,
        'expected_revision',0,'mode','partial','key',collection_key,'cash_shift',turn,'methods','[{"method":"cash","amount":40}]'::jsonb));
      charge:=(paid->>'id')::uuid;
      select id into strict component from public.payment_items where payment_id=charge;
    end if;
  end loop;
  expense:=(public.expense_command(shop,branch,'create',jsonb_build_object('key',gen_random_uuid(),'category_id',category,
    'concept','Gasto de carrera','amount','8','spent_on',(now() at time zone 'America/Santo_Domingo')::date))#>>'{}')::uuid;
  perform public.expense_command(shop,branch,'submit',jsonb_build_object('id',expense,'revision',0));
  perform public.expense_command(shop,branch,'approve',jsonb_build_object('id',expense,'revision',1));
  perform set_config('nuvora.test_close_fixture',jsonb_build_object('shop',shop,'branch',branch,'owner',owner_id,'manager',manager_id,
    'turn',turn,'order',ord,'payment',charge,'collection_key',collection_key,'line',component,'expense',expense)::text,false);
end $$;
commit;

do $$
declare f jsonb:=current_setting('nuvora.test_close_fixture')::jsonb;
  shop uuid:=(f->>'shop')::uuid; branch uuid:=(f->>'branch')::uuid; turn uuid:=(f->>'turn')::uuid;
  key uuid; prior_key uuid; pending uuid; final_count uuid; a_pid integer; b_pid integer; scenario int; t int;
  a text; b text; result jsonb; expected numeric; raw jsonb;
  conn text:=format('host=127.0.0.1 port=%s dbname=%s user=postgres',current_setting('port'),current_database());
  closing text:='select public.cash_closure_command(%L,%L,%L,%L)';
  counting jsonb:='{"1":0,"5":0,"10":1,"20":0,"25":1,"50":0,"100":1,"200":0,"500":0,"1000":0,"2000":0}';
begin
  perform extensions.dblink_connect('closing_a',conn);
  perform extensions.dblink_connect('closing_b',conn);
  select pid into a_pid from extensions.dblink('closing_a','select pg_backend_pid()') r(pid int);
  select pid into b_pid from extensions.dblink('closing_b','select pg_backend_pid()') r(pid int);
  perform extensions.dblink_exec('closing_a','set role authenticated');
  perform extensions.dblink_exec('closing_b','set role authenticated');
  perform extensions.dblink_exec('closing_a',format('set request.jwt.claim.sub=%L',f->>'owner'));
  perform extensions.dblink_exec('closing_b',format('set request.jwt.claim.sub=%L',f->>'manager'));
  perform extensions.dblink_exec('closing_b','set statement_timeout=''20s''');

  -- Commit a withdrawal while the close is waiting on the same turn.
  prior_key:=gen_random_uuid();
  a:=format('select public.cash_manual_movement(%L,%L,%L,%L)',shop,branch,turn,
    jsonb_build_object('kind','manual_out','amount','5','key',prior_key,'reason','Retiro anterior al corte'));
  b:=format(closing,shop,turn,'request',jsonb_build_object('key',gen_random_uuid()));
  perform extensions.dblink_exec('closing_a','begin');
  perform id from extensions.dblink('closing_a',a) r(id uuid);
  -- A reporting client sees one committed snapshot while a movement is in flight.
  perform extensions.dblink_exec('closing_b','begin read only');
  select value into result from extensions.dblink('closing_b',format(
    'select public.cash_reconciliation(%L,%L)',shop,jsonb_build_object('shift',turn,'status','all'))) r(value jsonb);
  if (result#>>'{balances,0,expected}')::numeric is distinct from 140 or result#>>'{counts,difference}' is distinct from '0' then
    raise exception 'La conciliación leyó un movimiento no confirmado o produjo un falso positivo'; end if;
  perform extensions.dblink_exec('closing_b','commit');
  if extensions.dblink_send_query('closing_b',b)<>1 then raise exception 'No arrancó el cierre concurrente'; end if;
  for t in 1..150 loop
    exit when a_pid=any(pg_blocking_pids(b_pid));
    perform pg_sleep(0.02);
  end loop;
  if not a_pid=any(pg_blocking_pids(b_pid)) then raise exception 'El cierre no esperó el retiro'; end if;
  perform extensions.dblink_exec('closing_a','commit');
  select id into strict pending from extensions.dblink_get_result('closing_b') r(id uuid);
  perform id from extensions.dblink_get_result('closing_b') r(id uuid);
  if (select r.expected from nuvora_private.cash_close_requests r where r.id=pending) is distinct from 135 then
    raise exception 'El saldo de cierre no vio el retiro confirmado';
  end if;
  select value into result from extensions.dblink('closing_b',format(
    'select public.cash_reconciliation(%L,%L)',shop,jsonb_build_object('shift',turn,'status','all'))) r(value jsonb);
  if (result#>>'{balances,0,expected}')::numeric is distinct from 135 then
    raise exception 'La conciliación no vio el movimiento confirmado'; end if;
  -- A second device still sees a pending close while cancellation is uncommitted.
  perform extensions.dblink_exec('closing_a','begin');
  perform id from extensions.dblink('closing_a',format(closing,shop,turn,'cancel',
    jsonb_build_object('key',gen_random_uuid(),'close',pending,'reason','Seguir pruebas de concurrencia'))) r(id uuid);
  key:=gen_random_uuid();
  b:=format('select public.cash_manual_movement(%L,%L,%L,%L)',shop,branch,turn,
    jsonb_build_object('kind','manual_in','amount','1','key',key,'reason','Envío desde otro dispositivo'));
  select value into result from extensions.dblink('closing_b',format('select public.test_closure_result(%L)',b)) r(value jsonb);
  if result->>'code' is distinct from 'NV005' then raise exception 'La cancelación no comprometida admitió un movimiento: %',result; end if;
  perform extensions.dblink_exec('closing_a','commit');

  for scenario in 1..6 loop
    key:=gen_random_uuid();
    a:=format(closing,shop,turn,'request',jsonb_build_object('key',key));
    case scenario
      when 1 then b:=format('select public.internal_billing(%L,%L,''collect'',%L)',shop,branch,
        jsonb_build_object('order',f->>'order','balance',100,'expected_revision',0,'mode','partial','key',gen_random_uuid(),
          'cash_shift',turn,'methods','[{"method":"cash","amount":10}]'::jsonb));
      when 2 then b:=format('select public.internal_billing(%L,%L,''refund_item'',%L)',shop,branch,
        jsonb_build_object('payment',f->>'payment','line',f->>'line','amount','5','key',gen_random_uuid(),
          'cash_shift',turn,'reason','Carrera devolución','refund_method','cash','reference','CORR-CAJA'));
      when 3 then b:=format('select public.expense_command(%L,%L,''pay'',%L)',shop,branch,
        jsonb_build_object('id',f->>'expense','revision',2,'key',gen_random_uuid(),'amount','8','method','cash','shift',turn));
      when 4 then b:=format('select public.cash_manual_movement(%L,%L,%L,%L)',shop,branch,turn,
        jsonb_build_object('kind','manual_out','amount','1','key',gen_random_uuid(),'reason','Carrera de retiro'));
      when 5 then b:=format(closing,shop,turn,'request',jsonb_build_object('key',gen_random_uuid()));
      when 6 then
        select id into pending from extensions.dblink('closing_a',a) r(id uuid);
        select id into final_count from extensions.dblink('closing_a',format(closing,shop,turn,'final',
          jsonb_build_object('key',gen_random_uuid(),'close',pending,'counts',counting))) r(id uuid);
        a:=format(closing,shop,turn,'confirm',jsonb_build_object('key',gen_random_uuid(),'close',pending));
        b:=format(closing,shop,turn,'confirm',jsonb_build_object('key',gen_random_uuid(),'close',pending));
    end case;
    perform extensions.dblink_exec('closing_a','begin');
    select id into pending from extensions.dblink('closing_a',a) r(id uuid);
    if extensions.dblink_send_query('closing_b',format('select public.test_closure_result(%L)',b))<>1 then
      raise exception 'No arrancó la operación concurrente';
    end if;
    for t in 1..150 loop
      exit when a_pid=any(pg_blocking_pids(b_pid));
      perform pg_sleep(0.02);
    end loop;
    if not a_pid=any(pg_blocking_pids(b_pid)) then raise exception 'La operación % no esperó el bloqueo de cierre',scenario; end if;
    perform extensions.dblink_exec('closing_a','commit');
    select value into result from extensions.dblink_get_result('closing_b') r(value jsonb);
    perform value from extensions.dblink_get_result('closing_b') r(value jsonb);
    if result->>'code' is distinct from 'NV005' then raise exception 'Operación tardía % no se rechazó: %',scenario,result; end if;
    if scenario<6 then
      select id into pending from extensions.dblink('closing_a',format(closing,shop,turn,'cancel',
        jsonb_build_object('key',gen_random_uuid(),'close',pending,'reason','Reabrir operación para la siguiente carrera'))) r(id uuid);
    end if;
  end loop;
  -- Reconnect the second device as the same account. The committed operation is
  -- recovered by its original key, even though the cash shift is now closed.
  perform extensions.dblink_exec('closing_b',format('set request.jwt.claim.sub=%L',f->>'owner'));
  select value into result from extensions.dblink('closing_b',format(
    'select public.resolve_cash_request(%L,''movement'',%L,false)',shop,prior_key)) r(value jsonb);
  if result->>'status' is distinct from 'confirmed' then raise exception 'El retiro confirmado no se recuperó'; end if;
  a:=format('select to_jsonb(public.cash_manual_movement(%L,%L,%L,%L))',shop,branch,turn,
    jsonb_build_object('kind','manual_out','amount','5','key',prior_key,'reason','Retiro anterior al corte'));
  select value into result from extensions.dblink('closing_b',format('select public.test_closure_result(%L)',a)) r(value jsonb);
  if (result->>'result')::uuid is distinct from (select m.id from public.cash_movements m where m.request_id=prior_key) then
    raise exception 'El reintento no devolvió el identificador original: %',result;
  end if;

  select value into result from extensions.dblink('closing_b',format(
    'select public.internal_billing(%L,%L,''collection_status'',%L)',shop,branch,jsonb_build_object('key',f->>'collection_key'))) r(value jsonb);
  if result->>'state' is distinct from 'processed' or result#>>'{receipt,id}' is distinct from f->>'payment' then
    raise exception 'No se recuperó el cobro confirmado en el turno cerrado'; end if;

  key:=gen_random_uuid();
  a:=format('select public.resolve_cash_request(%L,''movement'',%L,%L)',shop,key,false);
  select value into result from extensions.dblink('closing_b',a) r(value jsonb);
  if result->>'status' is distinct from 'unknown' then raise exception 'Respuesta desconocida tratada como confirmada'; end if;
  a:=format('select public.resolve_cash_request(%L,''movement'',%L,true)',shop,key);
  b:=format('select public.cash_manual_movement(%L,%L,%L,%L)',shop,branch,turn,
    jsonb_build_object('kind','manual_in','amount','1','key',key,'reason','Solicitud descartada'));
  perform extensions.dblink_exec('closing_a','begin');
  select value into result from extensions.dblink('closing_a',a) r(value jsonb);
  if result->>'status' is distinct from 'rejected' then raise exception 'No quedó constancia del descarte'; end if;
  if extensions.dblink_send_query('closing_b',format('select public.test_closure_result(%L)',b))<>1 then
    raise exception 'No arrancó el reintento descartado'; end if;
  for t in 1..150 loop
    exit when a_pid=any(pg_blocking_pids(b_pid));
    perform pg_sleep(0.02);
  end loop;
  if not a_pid=any(pg_blocking_pids(b_pid)) then raise exception 'El reintento no respetó el bloqueo de recuperación'; end if;
  perform extensions.dblink_exec('closing_a','commit');
  select value into result from extensions.dblink_get_result('closing_b') r(value jsonb);
  perform value from extensions.dblink_get_result('closing_b') r(value jsonb);
  if result->>'code' is distinct from 'NV003' then raise exception 'Se ejecutó el envío descartado: %',result; end if;

  key:=gen_random_uuid();
  a:=format('select public.internal_billing(%L,%L,''void_payment'',%L)',shop,branch,
    jsonb_build_object('payment',f->>'payment','key',key,'reason','Cobro histórico registrado por error'));
  perform extensions.dblink_exec('closing_a','begin');
  perform value from extensions.dblink('closing_a',a) r(value jsonb);
  if extensions.dblink_send_query('closing_b',format('select public.test_closure_result(%L)',a))<>1 then
    raise exception 'No arrancó el reintento de anulación administrativa';
  end if;
  for t in 1..150 loop
    exit when a_pid=any(pg_blocking_pids(b_pid));
    perform pg_sleep(0.02);
  end loop;
  if not a_pid=any(pg_blocking_pids(b_pid)) then raise exception 'La corrección concurrente no esperó la primera';
  end if;
  perform extensions.dblink_exec('closing_a','commit');
  select value into result from extensions.dblink_get_result('closing_b') r(value jsonb);
  perform value from extensions.dblink_get_result('closing_b') r(value jsonb);
  if result->'result' is distinct from 'true'::jsonb
    or (select count(*) from nuvora_private.cash_post_close_corrections c where c.shift_id=turn and c.payment_id=(f->>'payment')::uuid)<>1 then
    raise exception 'Se duplicó la anulación administrativa: %',result; end if;
  perform extensions.dblink_disconnect('closing_a');
  perform extensions.dblink_disconnect('closing_b');
  select snapshot into strict raw from nuvora_private.cash_closures where shift_id=turn;
  expected:=(raw->>'expected')::numeric;
  if expected<>135 or (select count(*) from public.cash_movements where shift_id=turn)<>2
    or exists(select from public.payments where laundry_id=shop and order_id=(f->>'order')::uuid)
    or exists(select from public.refunds where laundry_id=shop)
    or exists(select from public.expense_disbursements where laundry_id=shop) then
    raise exception 'El cierre incluyó dinero tardío o dejó una operación parcial';
  end if;
end $$;
drop function public.test_closure_result(text);
