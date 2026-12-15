create extension if not exists dblink with schema extensions;
create function public.test_cash_correction_outcome(statement text) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare result jsonb;
begin
  execute statement into result;
  return jsonb_build_object('result',result);
exception when others then
  return jsonb_build_object('sqlstate',sqlstate,'message',sqlerrm);
end $$;
revoke all on function public.test_cash_correction_outcome(text) from public,anon;
grant execute on function public.test_cash_correction_outcome(text) to authenticated;

-- The two authenticated connections must see the same committed fixture.
begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
  shop uuid; other_shop uuid; branch uuid; customer uuid; service uuid; box uuid; turn uuid;
  ord uuid; payment uuid; component uuid; voidable uuid; n int;
begin
  insert into auth.users(id,email) values(owner_id,'correction-race-owner@example.invalid'),
    (manager_id,'correction-race-manager@example.invalid'),(outsider,'correction-race-outsider@example.invalid');
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  other_shop:=public.create_laundry('Correcciones de otra lavandería','DOP');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Carreras de correcciones de Caja','DOP');
  select id into strict branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled(laundry_id) values(shop);
  insert into public.memberships(laundry_id,user_id,role) values(shop,manager_id,'manager');
  insert into public.membership_branches values(shop,manager_id,branch) on conflict do nothing;
  insert into public.customers(laundry_id,name) values(shop,'Cliente de devoluciones') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado de prueba','pieza',100) returning id into service;
  box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja de correcciones','branch',branch));
  turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund',100));
  for n in 1..2 loop
    ord:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
      jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    voidable:=(public.internal_billing(shop,branch,'collect',jsonb_build_object('order',ord,'balance',100,
      'expected_revision',0,'mode','partial','key',gen_random_uuid(),'cash_shift',turn,
      'methods',case when n=1 then '[{"method":"debit","amount":40}]'::jsonb else '[{"method":"cash","amount":40}]'::jsonb end))->>'id')::uuid;
    if n=1 then payment:=voidable; end if;
  end loop;
  select id into strict component from public.payment_items where payment_id=payment;
  perform set_config('nuvora.test_correction_fixture',jsonb_build_object('shop',shop,'other_shop',other_shop,'branch',branch,
    'owner',owner_id,'manager',manager_id,'outsider',outsider,'shift',turn,'payment',payment,'component',component,'voidable',voidable)::text,false);
end $$;
commit;

do $$
declare f jsonb:=current_setting('nuvora.test_correction_fixture')::jsonb;
  shop uuid:=(f->>'shop')::uuid; branch uuid:=(f->>'branch')::uuid; manager_id uuid:=(f->>'manager')::uuid;
  key uuid; payload jsonb; base jsonb; first_payload jsonb; first_id uuid;
  a_pid int; b_pid int; scenario int; a text; b text; a_result jsonb; b_result jsonb; blocked boolean;
  correction_call text:='select public.internal_billing(%L,%L,%L,%L)';
  resolve_call text:='select public.resolve_cash_request(%L,''correction'',%L,true)';
  conn text:=format('host=127.0.0.1 port=%s dbname=%s user=postgres',current_setting('port'),current_database());
begin
  perform extensions.dblink_connect('corr_a',conn);
  perform extensions.dblink_connect('corr_b',conn);
  select pid into a_pid from extensions.dblink('corr_a','select pg_backend_pid()') r(pid int);
  select pid into b_pid from extensions.dblink('corr_b','select pg_backend_pid()') r(pid int);
  perform extensions.dblink_exec('corr_a','set role authenticated');
  perform extensions.dblink_exec('corr_b','set role authenticated');
  perform extensions.dblink_exec('corr_a',format('set request.jwt.claim.sub=%L',manager_id));
  perform extensions.dblink_exec('corr_b',format('set request.jwt.claim.sub=%L',manager_id));
  perform extensions.dblink_exec('corr_b','set statement_timeout=''35s''');
  base:=jsonb_build_object('payment',f->>'payment','line',f->>'component','amount','8.00','reason','Devolución revisada',
    'reference','DEV-PRUEBA','refund_method','transfer','cash_shift',f->>'shift');
  for scenario in 1..4 loop
    key:=gen_random_uuid();
    payload:=base||jsonb_build_object('key',key);
    a:=format(correction_call,shop,branch,'refund_item',payload);
    b:=a;
    case scenario
      when 1 then
        first_payload:=payload;
        b:=format(resolve_call,shop,key);
      when 2 then
        a:=format(resolve_call,shop,key);
      when 3 then null;
      when 4 then
        payload:=jsonb_build_object('payment',f->>'voidable','reason','Cobro registrado por error','key',key);
        a:=format(correction_call,shop,branch,'void_payment',payload);
        b:=a;
    end case;
    perform extensions.dblink_exec('corr_a','begin');
    select value into strict a_result from extensions.dblink('corr_a',
      format('select public.test_cash_correction_outcome(%L)',a)) r(value jsonb);
    if a_result ? 'sqlstate' then raise exception 'Corrección inicial % falló: %',scenario,a_result; end if;
    if extensions.dblink_send_query('corr_b',format('select public.test_cash_correction_outcome(%L)',b))<>1 then
      raise exception 'No se inició la conexión concurrente'; end if;
    blocked:=false;
    for attempt in 1..200 loop
      if a_pid=any(pg_blocking_pids(b_pid)) then blocked:=true; exit; end if;
      if extensions.dblink_is_busy('corr_b')=0 then
        select value into b_result from extensions.dblink_get_result('corr_b') r(value jsonb);
        raise exception 'La operación concurrente % terminó sin esperar: %',scenario,b_result;
      end if;
      perform pg_sleep(0.1);
    end loop;
    if not blocked then raise exception 'No se observó el bloqueo entre conexiones en el escenario %',scenario; end if;
    perform extensions.dblink_exec('corr_a','commit');
    select value into strict b_result from extensions.dblink_get_result('corr_b') r(value jsonb);
    perform value from extensions.dblink_get_result('corr_b') r(value jsonb);
    case scenario
      when 1 then
        first_id:=(a_result->>'result')::uuid;
        if b_result#>>'{result,status}' is distinct from 'confirmed' or b_result#>>'{result,document}' is distinct from first_id::text then
          raise exception 'Cerrar la solicitud ocultó la devolución confirmada: %',b_result; end if;
      when 2 then
        if a_result#>>'{result,status}' is distinct from 'rejected' or b_result->>'sqlstate' is distinct from 'NV003'
          or exists(select from public.refunds r where r.laundry_id=shop and r.request_key=key) then
          raise exception 'El cierre no bloqueó la devolución tardía: %',b_result; end if;
      when 3 then
        if b_result is distinct from a_result or (a_result->>'result')::uuid=first_id then
          raise exception 'El reintento concurrente no recuperó la misma devolución: %',b_result; end if;
      when 4 then
        if a_result->'result' is distinct from 'true'::jsonb or b_result is distinct from a_result then
          raise exception 'La anulación administrativa concurrente no fue idempotente: %',b_result; end if;
    end case;
  end loop;
  if (select count(*) from public.refunds where laundry_id=shop)<>2
    or (select count(distinct receipt_number) from public.refunds where laundry_id=shop)<>2
    or (select count(*) from public.payment_voids where payment_id=(f->>'voidable')::uuid)<>1
    or (select count(*) from public.cash_movements where laundry_id=shop and kind='refund')<>2
    or (select count(*) from public.cash_movements where laundry_id=shop and kind='void')<>1
    or (select count(*) from public.billing_events where laundry_id=shop and action='payment_refunded')<>2
    or (select count(*) from public.billing_events where laundry_id=shop and action='payment_voided')<>1
    or (select count(*) from public.audit_log where laundry_id=shop and action='cash_movement_recorded')<>5 then
    raise exception 'Los reintentos cambiaron movimientos, devoluciones, documentos o auditoría';
  end if;
  perform set_config('nuvora.test_correction_confirmed',jsonb_build_object('id',first_id,'payload',first_payload)::text,false);
  perform extensions.dblink_disconnect('corr_a');
  perform extensions.dblink_disconnect('corr_b');
exception when others then
  if 'corr_a'=any(extensions.dblink_get_connections()) then perform extensions.dblink_disconnect('corr_a'); end if;
  if 'corr_b'=any(extensions.dblink_get_connections()) then perform extensions.dblink_disconnect('corr_b'); end if;
  raise;
end $$;

begin;
do $$
declare f jsonb:=current_setting('nuvora.test_correction_fixture')::jsonb;
  r jsonb:=current_setting('nuvora.test_correction_confirmed')::jsonb;
  shop uuid:=(f->>'shop')::uuid; branch uuid:=(f->>'branch')::uuid; turn uuid:=(f->>'shift')::uuid;
  manager_id uuid:=(f->>'manager')::uuid; refund_key uuid:=(r->>'id')::uuid;
  payload jsonb:=r->'payload'; key uuid:=(payload->>'key')::uuid;
  doc jsonb; movement jsonb; refund jsonb; totals jsonb; changed jsonb;
begin
  perform set_config('request.jwt.claim.sub',f->>'owner',true);
  set local role authenticated;
  begin
    perform public.cash_command(shop,'finish',turn,'{"reason":"El cierre provisional debe fallar"}');
    raise exception 'Se permitió finalizar provisionalmente un turno con dinero';
  exception when raise_exception then
    if sqlerrm<>'El turno contiene movimientos y requiere un cierre financiero' then raise; end if;
  end;
  reset role;

  -- Only this synthetic transaction models the result of a future financial close.
  alter table public.cash_shifts disable trigger cash_block_provisional_finish;
  perform public.cash_command(shop,'finish',turn,'{"reason":"Simulación local de cierre financiero"}');
  alter table public.cash_shifts enable trigger cash_block_provisional_finish;
  if (select status from public.cash_shifts where id=turn) is distinct from 'finished' then
    raise exception 'El escenario no tiene un turno finalizado'; end if;

  select to_jsonb(x) into strict refund from public.refunds x where x.id=refund_key;
  select to_jsonb(m) into strict movement from public.cash_movements m where m.refund_id=refund_key;
  select jsonb_build_array((select count(*) from public.refunds where laundry_id=shop),
    (select count(*) from public.cash_movements where laundry_id=shop),
    (select count(*) from public.payment_receipts p join public.payments x on x.id=p.payment_id where x.laundry_id=shop),
    (select count(*) from public.billing_events where laundry_id=shop),
    (select count(*) from public.audit_log where laundry_id=shop and action='cash_movement_recorded')) into totals;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  set local role authenticated;
  if has_function_privilege(current_user,'nuvora_private.post_cash_manual_movement(uuid,uuid,uuid,jsonb)','EXECUTE')
    or has_function_privilege(current_user,'nuvora_private.post_payment_correction(uuid,uuid,text,jsonb)','EXECUTE') then
    raise exception 'Un autenticado puede ejecutar una función privada anterior al bloqueo'; end if;
  begin
    perform nuvora_private.post_cash_manual_movement(shop,branch,turn,
      jsonb_build_object('kind','manual_in','amount','1','reason','Prueba de permiso','key',gen_random_uuid()));
    raise exception 'El escritor privado de movimientos fue ejecutable';
  exception when insufficient_privilege then
    if sqlerrm not like 'permission denied for function%' then raise; end if;
  end;
  begin
    perform nuvora_private.post_payment_correction(shop,branch,'refund_item',payload);
    raise exception 'El escritor privado de correcciones fue ejecutable';
  exception when insufficient_privilege then
    if sqlerrm not like 'permission denied for function%' then raise; end if;
  end;
  if public.internal_billing(shop,branch,'refund_item',payload) is distinct from to_jsonb(refund_key)
    or public.resolve_cash_request(shop,'correction',key,false)->>'document' is distinct from refund_key::text then
    raise exception 'No se recuperó el identificador original después de finalizar el turno'; end if;
  doc:=public.internal_billing(shop,branch,'refund_document',jsonb_build_object('id',refund_key));
  if (doc->>'total')::numeric is distinct from (refund->>'amount')::numeric or (doc->>'total')::numeric<>8
    or doc->>'method' is distinct from 'Transferencia' or doc->>'method' is distinct from movement->>'method_name'
    or doc->>'number' is distinct from refund->>'receipt_number' or movement->>'method_code' is distinct from 'transfer'
    or movement->>'shift_id' is distinct from turn::text or (movement->>'amount')::numeric<>8 then
    raise exception 'La devolución recuperada no coincide con su comprobante y movimiento'; end if;
  foreach changed in array array['{"amount":"9.00"}'::jsonb,'{"refund_method":"cash"}'::jsonb,
    '{"reason":"Motivo diferente"}'::jsonb,'{"reference":"REFERENCIA-DISTINTA"}'::jsonb,
    jsonb_build_object('cash_shift',gen_random_uuid())] loop
    begin
      perform public.internal_billing(shop,branch,'refund_item',payload||changed);
      raise exception 'El reintento aceptó datos diferentes';
    exception when sqlstate 'NV003' then null;
    end;
  end loop;
  reset role;
  delete from public.membership_branches where (laundry_id,branch_id,user_id)=(shop,branch,manager_id);
  set local role authenticated;
  if public.resolve_cash_request(shop,'correction',key,true) is distinct from '{"status":"confirmed"}'::jsonb
    or public.resolve_cash_request((f->>'other_shop')::uuid,'correction',key,false) is distinct from '{"status":"unknown"}'::jsonb then
    raise exception 'La recuperación mínima perdió acceso o expuso información de otra lavandería'; end if;
  begin
    perform public.internal_billing(shop,branch,'refund_document',jsonb_build_object('id',refund_key));
    raise exception 'El rol revocado pudo leer el comprobante';
  exception when insufficient_privilege then null;
  end;
  perform set_config('request.jwt.claim.sub',f->>'outsider',true);
  if public.resolve_cash_request(shop,'correction',key,false) is distinct from '{"status":"unknown"}'::jsonb then
    raise exception 'Otro usuario pudo verificar la devolución'; end if;
  reset role;
  if refund is distinct from (select to_jsonb(x) from public.refunds x where x.id=refund_key)
    or movement is distinct from (select to_jsonb(m) from public.cash_movements m where m.refund_id=refund_key)
    or totals is distinct from jsonb_build_array((select count(*) from public.refunds where laundry_id=shop),
      (select count(*) from public.cash_movements where laundry_id=shop),
      (select count(*) from public.payment_receipts p join public.payments x on x.id=p.payment_id where x.laundry_id=shop),
      (select count(*) from public.billing_events where laundry_id=shop),
      (select count(*) from public.audit_log where laundry_id=shop and action='cash_movement_recorded')) then
    raise exception 'La recuperación modificó o duplicó el registro financiero';
  end if;
end $$;
rollback;
drop function public.test_cash_correction_outcome(text);

begin;
do $$
declare f jsonb:=current_setting('nuvora.test_correction_fixture')::jsonb;
  first_shop uuid:=(f->>'shop')::uuid; second_shop uuid:=(f->>'other_shop')::uuid;
  branch uuid; customer uuid; service uuid; box uuid; turn uuid;
  ticket uuid; payment uuid; reused uuid; payload jsonb;
begin
  select v.request_key into strict reused from public.payment_voids v
    where v.laundry_id=first_shop and v.payment_id=(f->>'voidable')::uuid;
  perform set_config('request.jwt.claim.sub',f->>'outsider',true);
  select id into strict branch from public.branches where laundry_id=second_shop and is_main;
  insert into nuvora_private.billing_enabled values(second_shop);
  insert into public.customers(laundry_id,name) values(second_shop,'Cliente de aislamiento') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(second_shop,'Lavado de aislamiento','pieza',100) returning id into service;
  set local role authenticated;
  box:=public.cash_command(second_shop,'save',null,jsonb_build_object('name','Caja de aislamiento','branch',branch));
  turn:=public.cash_command(second_shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund',100));
  ticket:=public.create_branch_order(second_shop,branch,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  payment:=(public.internal_billing(second_shop,branch,'collect',jsonb_build_object(
    'order',ticket,'balance',100,'expected_revision',0,'mode','partial','key',gen_random_uuid(),'cash_shift',turn,
    'methods','[{"method":"cash","amount":40}]'::jsonb))->>'id')::uuid;
  payload:=jsonb_build_object('payment',payment,'key',reused,'reason','Corrección en empresa aislada');
  for attempt in 1..2 loop
    if public.internal_billing(second_shop,branch,'void_payment',payload) is distinct from 'true'::jsonb then
      raise exception 'La anulación no recuperó el resultado aislado'; end if;
  end loop;
  begin
    perform public.internal_billing(second_shop,branch,'void_payment',payload||'{"reason":"Otro contenido"}');
    raise exception 'La clave se reutilizó con otros datos';
  exception when sqlstate 'NV003' then null; end;
  reset role;
  if (select count(*) from public.payment_voids v where v.request_key=reused and v.laundry_id in (first_shop,second_shop))<>2
    or (select count(*) from public.cash_movements m where m.laundry_id=second_shop and m.kind='void')<>1 then
    raise exception 'La corrección no se aisló por empresa y pago'; end if;
end $$;
rollback;
