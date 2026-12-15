create extension if not exists dblink with schema extensions;
create function public.test_cash_money_outcome(sql_to_run text) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare value jsonb;
begin
  execute sql_to_run into value;
  return jsonb_build_object('ok',true,'result',value);
exception when others then
  return jsonb_build_object('sqlstate',sqlstate,'message',sqlerrm);
end $$;
grant execute on function public.test_cash_money_outcome(text) to authenticated;

begin;
do $$
declare owner_id uuid:=gen_random_uuid(); cashier_id uuid:=gen_random_uuid(); shop uuid; branch uuid; customer uuid; service uuid;
  own_box uuid; box uuid; turn uuid; last_box uuid; own_turn uuid; pos int; ids uuid[]:='{}';
begin
  insert into auth.users(id,email) values(owner_id,'race-cash-money-owner@example.invalid'),(cashier_id,'race-cash-money-cashier@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Concurrencia monetaria de caja','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into public.memberships(laundry_id,user_id,role,staff_name) values(shop,cashier_id,'cashier','Cajero de concurrencia');
  insert into public.membership_branches values(shop,cashier_id,branch) on conflict do nothing;
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.customers(laundry_id,name) values(shop,'Cliente de concurrencia monetaria') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado para concurrencia','pieza',100) returning id into service;
  for pos in 1..6 loop
    ids:=array_append(ids,public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
      jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1))));
  end loop;
  box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja de cobros','branch',branch));
  own_box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja de propietario','branch',branch));
  last_box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja libre','branch',branch));
  perform public.cash_command(shop,'assign',box,jsonb_build_object('revision',0,'users',array[cashier_id]));
  turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund','50','responsible',cashier_id));
  own_turn:=public.cash_command(shop,'open',own_box,jsonb_build_object('request',gen_random_uuid(),'fund','0'));
  perform set_config('nuvora.cash_money_fixture',jsonb_build_object('shop',shop,'branch',branch,'owner',owner_id,'cashier',cashier_id,
    'turn',turn,'own_turn',own_turn,'last_box',last_box,'orders',ids)::text,false);
end $$;
commit;

do $$
declare f jsonb:=current_setting('nuvora.cash_money_fixture')::jsonb;
  shop uuid:=(f->>'shop')::uuid; branch uuid:=(f->>'branch')::uuid; owner_id uuid:=(f->>'owner')::uuid; cashier_id uuid:=(f->>'cashier')::uuid;
  turn uuid:=(f->>'turn')::uuid; own_turn uuid:=(f->>'own_turn')::uuid; final_turn uuid;
  p1 int;p2 int;scenario int; a_actor uuid; b_actor uuid; a text; b text; state text; message text; wait_seen boolean;
  chosen uuid; chosen_item uuid; alternate record; initial_key uuid; attempt_key uuid; payload jsonb; result jsonb; competitor jsonb;
  collect_template text:='select public.internal_billing(%L,%L,''collect'',%L)';
  corr_template text:='select public.internal_billing(%L,%L,''refund_item'',%L)';
  manual_template text:='select to_jsonb(public.cash_manual_movement(%L,%L,%L,%L))';
  finish_template text:='select to_jsonb(public.cash_command(%L,''finish'',%L,%L))';
  close_template text:='select public.resolve_cash_request(%L,''movement'',%L,true)';
  conn text:=format('host=127.0.0.1 port=%s dbname=%s user=postgres',current_setting('port'),current_database());
begin
  perform extensions.dblink_connect('money_a',conn);
  perform extensions.dblink_connect('money_b',conn);
  select pid into p1 from extensions.dblink('money_a','select pg_backend_pid()') z(pid int);
  select pid into p2 from extensions.dblink('money_b','select pg_backend_pid()') z(pid int);
  perform extensions.dblink_exec('money_a','set role authenticated');
  perform extensions.dblink_exec('money_b','set role authenticated');
  perform extensions.dblink_exec('money_b','set statement_timeout=''12s''');
  for scenario in 1..10 loop
    a_actor:=cashier_id;b_actor:=cashier_id;state:=null;message:=null;
    payload:=jsonb_build_object('order',f->'orders'->(scenario-1),'balance',100,'expected_revision',0,'mode','partial',
      'key',gen_random_uuid(),'methods','[{"method":"cash","amount":10}]'::jsonb,'cash_shift',turn);
    case scenario
      when 1 then
        initial_key:=(payload->>'key')::uuid;
        a:=format(collect_template,shop,branch,payload); b:=a;
      when 2 then
        a:=format(collect_template,shop,branch,payload);
        b:=format(collect_template,shop,branch,payload||jsonb_build_object('key',gen_random_uuid(),'order',f->'orders'->2));
      when 3 then
        a_actor:=owner_id;b_actor:=owner_id;
        payload:=jsonb_build_object('kind','manual_out','amount','50','reason','Retiro concurrente','key',gen_random_uuid());
        a:=format(manual_template,shop,branch,turn,payload);
        b:=format(manual_template,shop,branch,turn,payload||jsonb_build_object('key',gen_random_uuid()));
        state:='P0001'; message:='El retiro supera el efectivo esperado del turno';
      when 4 then
        a_actor:=owner_id;b_actor:=owner_id;
        select id into chosen from public.payments where laundry_id=shop and idempotency_key=initial_key;
        select id into chosen_item from public.payment_items where payment_id=chosen;
        payload:=jsonb_build_object('payment',chosen,'line',chosen_item,'amount',7,'reason','Devolución concurrente',
          'reference','REF-CARRERA','refund_method','transfer','cash_shift',turn,'key',gen_random_uuid());
        a:=format(corr_template,shop,branch,payload);b:=format(corr_template,shop,branch,payload||jsonb_build_object('key',gen_random_uuid()));
        state:='P0001';message:='La devolución supera los fondos disponibles';
      when 5 then
        a_actor:=owner_id;
        a:=format('select to_jsonb(public.set_staff_active(%L,%L,false))',shop,cashier_id);
        b:=format(collect_template,shop,branch,payload);
        state:='42501';message:='insufficient_privilege';
      when 6 then
        a_actor:=owner_id;b_actor:=owner_id;
        a:=format(finish_template,shop,own_turn,'{"reason":"Turno aún sin movimientos"}');
        b:=format(collect_template,shop,branch,payload||jsonb_build_object('cash_shift',own_turn));
        state:='NV005';message:='El turno se cerró o requiere supervisión';
      when 7 then
        a_actor:=owner_id;b_actor:=owner_id;
        perform extensions.dblink_exec('money_a',format('set request.jwt.claim.sub=%L',owner_id));
        select v into final_turn from extensions.dblink('money_a',format('select public.cash_command(%L,''open'',%L,%L)',shop,
          f->>'last_box',jsonb_build_object('request',gen_random_uuid(),'fund',0))) r(v uuid);
        a:=format(collect_template,shop,branch,payload||jsonb_build_object('cash_shift',final_turn,'order',f->'orders'->5));
        b:=format(finish_template,shop,final_turn,'{"reason":"Compitiendo con cobro"}');
        state:='P0001';message:='El turno contiene movimientos y requiere un cierre financiero';
      when 8 then
        a_actor:=owner_id;b_actor:=owner_id;
        select p.id,i.id into strict chosen,chosen_item from public.payments p join public.payment_items i on i.payment_id=p.id
          where p.laundry_id=shop and p.idempotency_key<>initial_key order by p.payment_number limit 1;
        select p.id payment,i.id item into strict alternate from public.payments p join public.payment_items i on i.payment_id=p.id
          where p.laundry_id=shop and p.idempotency_key<>initial_key and p.id<>chosen order by p.payment_number limit 1;
        payload:=jsonb_build_object('payment',chosen,'line',chosen_item,'amount',7,'reason','Dos devoluciones en un turno',
          'reference','REF-EFECTIVO','refund_method','cash','cash_shift',final_turn,'key',gen_random_uuid());
        a:=format(corr_template,shop,branch,payload);
        b:=format(corr_template,shop,branch,payload||jsonb_build_object('payment',alternate.payment,'line',alternate.item,'key',gen_random_uuid()));
        state:='NV005';message:='La devolución supera el efectivo disponible del turno';
      when 9 then
        a_actor:=owner_id;b_actor:=owner_id;attempt_key:=gen_random_uuid();
        payload:=jsonb_build_object('kind','manual_in','amount','2','reason','Envío anterior al cierre','key',attempt_key);
        a:=format(manual_template,shop,branch,final_turn,payload);
        b:=format(close_template,shop,attempt_key);
      when 10 then
        a_actor:=owner_id;b_actor:=owner_id;attempt_key:=gen_random_uuid();
        payload:=jsonb_build_object('kind','manual_in','amount','2','reason','Envío posterior al cierre','key',attempt_key);
        a:=format(close_template,shop,attempt_key);
        b:=format(manual_template,shop,branch,final_turn,payload);
        state:='NV003';message:='Esta solicitud de movimiento se cerró sin registrar dinero';
    end case;
    perform extensions.dblink_exec('money_a',format('set request.jwt.claim.sub=%L',a_actor));
    perform extensions.dblink_exec('money_b',format('set request.jwt.claim.sub=%L',b_actor));
    perform extensions.dblink_exec('money_a','begin');
    select v into result from extensions.dblink('money_a',format('select public.test_cash_money_outcome(%L)',a)) r(v jsonb);
    if result->>'ok' is distinct from 'true' then raise exception 'Primera operación inválida en %: %',scenario,result; end if;
    if extensions.dblink_send_query('money_b',format('select public.test_cash_money_outcome(%L)',b))<>1 then raise exception 'No se inició la segunda conexión'; end if;
    wait_seen:=false;
    for attempt in 1..100 loop
      if p1=any(pg_blocking_pids(p2)) then wait_seen:=true;exit; end if;
      perform pg_sleep(0.02);
    end loop;
    if not wait_seen then raise exception 'El escenario % no compartió el bloqueo previsto',scenario; end if;
    perform extensions.dblink_exec('money_a','commit');
    select v into competitor from extensions.dblink_get_result('money_b') r(v jsonb);
    perform v from extensions.dblink_get_result('money_b') r(v jsonb);
    if (state is null and competitor->>'ok' is distinct from 'true') or
      (state is not null and (competitor->>'sqlstate' is distinct from state or competitor->>'message' is distinct from message)) then
      raise exception 'Resultado de concurrencia inesperado en %: %',scenario,competitor; end if;
    if scenario=1 then
      if competitor->'result' is distinct from result->'result' then raise exception 'El reintento cambió de recibo'; end if;
      select v into result from extensions.dblink('money_b',format('select public.internal_billing(%L,%L,''collection_status'',%L)',
        shop,branch,jsonb_build_object('key',initial_key))) r(v jsonb);
      if result->>'state' is distinct from 'processed' then raise exception 'No se recuperó el cobro confirmado'; end if;
    end if;
    if scenario=9 and competitor#>>'{result,status}' is distinct from 'confirmed' then
      raise exception 'El cierre ocultó un movimiento confirmado'; end if;
  end loop;
  if (select count(*) from public.payments where laundry_id=shop)<>4
    or (select count(*) from public.refunds where laundry_id=shop)<>2
    or (select count(*) from public.cash_movements where laundry_id=shop)<>8
    or (select count(*) from public.audit_log where laundry_id=shop and action='cash_movement_recorded')<>8 then
    raise exception 'Los cobros, devoluciones, movimientos o eventos no conciliaron'; end if;
  if (select sum(m.direction*m.amount) from public.cash_movements m where m.shift_id=turn and m.physical_cash)<>-20 then
    raise exception 'Saldo efectivo inconsistente tras las carreras'; end if;
  perform extensions.dblink_disconnect('money_a');
  perform extensions.dblink_disconnect('money_b');
end $$;
drop function public.test_cash_money_outcome(text);
