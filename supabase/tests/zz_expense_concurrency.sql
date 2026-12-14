create extension if not exists dblink with schema extensions;
create function public.test_expense_race(statement text) returns jsonb
language plpgsql security invoker set search_path='' as $$
declare answer jsonb;
begin
  execute statement into answer;
  return jsonb_build_object('value',answer);
exception when others then
  return jsonb_build_object('sqlstate',sqlstate,'message',sqlerrm);
end $$;
revoke all on function public.test_expense_race(text) from public,anon;
grant execute on function public.test_expense_race(text) to authenticated;

begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); shop uuid; branch uuid; category uuid;
  box uuid; turn uuid; expense uuid; i int; entries uuid[]:='{}';
begin
  insert into auth.users(id,email) values(owner_id,'expense-race-owner@example.invalid'),(manager_id,'expense-race-manager@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Carreras de gastos','DOP');
  select id into strict branch from public.branches where laundry_id=shop and is_main;
  select id into strict category from public.expense_categories where laundry_id=shop and legacy_code='otros';
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.memberships(laundry_id,user_id,role) values(shop,manager_id,'manager');
  insert into public.membership_branches values(shop,manager_id,branch) on conflict do nothing;
  box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja de concurrencia','branch',branch));
  turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund',100));
  for i in 1..4 loop
    expense:=(public.expense_command(shop,branch,'create',jsonb_build_object('concept','Gasto de concurrencia '||i,'category_id',category,
      'amount',case when i=2 then '65.00' else '10.00' end,'spent_on',(now() at time zone 'America/Santo_Domingo')::date))#>>'{}')::uuid;
    perform public.expense_command(shop,branch,'submit',jsonb_build_object('id',expense,'revision',0));
    if i<>1 then perform public.expense_command(shop,branch,'approve',jsonb_build_object('id',expense,'revision',1)); end if;
    entries:=array_append(entries,expense);
  end loop;
  perform set_config('nuvora.expense_race_fixture',jsonb_build_object('shop',shop,'branch',branch,'shift',turn,'owner',owner_id,
    'manager',manager_id,'category',category,'expenses',entries)::text,false);
end $$;
commit;

do $$
declare f jsonb:=current_setting('nuvora.expense_race_fixture')::jsonb;
  shop uuid:=(f->>'shop')::uuid; branch uuid:=(f->>'branch')::uuid; turn uuid:=(f->>'shift')::uuid;
  owner_id uuid:=(f->>'owner')::uuid; manager_id uuid:=(f->>'manager')::uuid;
  first_actor uuid; second_actor uuid; aid int; bid int; round int; a text; b text; pending_key uuid;
  body jsonb; first jsonb; second jsonb; blocked boolean; expected text;
  command text:='select public.expense_command(%L,%L,%L,%L)';
  conn text:=format('host=127.0.0.1 port=%s dbname=%s user=postgres',current_setting('port'),current_database());
begin
  perform extensions.dblink_connect('exp_a',conn);
  perform extensions.dblink_connect('exp_b',conn);
  select pid into aid from extensions.dblink('exp_a','select pg_backend_pid()') q(pid int);
  select pid into bid from extensions.dblink('exp_b','select pg_backend_pid()') q(pid int);
  perform extensions.dblink_exec('exp_a','set role authenticated');
  perform extensions.dblink_exec('exp_b','set role authenticated');
  perform extensions.dblink_exec('exp_b','set statement_timeout=''35s''');
  for round in 1..7 loop
    first_actor:=owner_id; second_actor:=manager_id; expected:=null;
    body:=jsonb_build_object('id',f->'expenses'->0,'revision',2,'key',gen_random_uuid(),'shift',turn,'method','cash','amount','10.00');
    case round
      when 1 then
        a:=format(command,shop,branch,'approve',jsonb_build_object('id',f->'expenses'->0,'revision',1));
        b:=a; expected:='NV001';
      when 2 then
        first_actor:=manager_id;
        a:=format(command,shop,branch,'pay',body);
        b:=a;
      when 3 then
        a:=format(command,shop,branch,'pay',body||jsonb_build_object('id',f->'expenses'->1,'amount','65.00'));
        b:=format('select to_jsonb(public.cash_manual_movement(%L,%L,%L,%L))',shop,branch,turn,
          jsonb_build_object('kind','manual_out','amount','30','reason','Retiro concurrente','key',gen_random_uuid()));
        expected:='P0001';
      when 4 then
        a:=format('select to_jsonb(public.set_staff_active(%L,%L,false))',shop,manager_id);
        b:=format(command,shop,branch,'pay',body||jsonb_build_object('id',f->'expenses'->2));
        expected:='42501';
      when 5 then
        first_actor:=owner_id; second_actor:=owner_id; pending_key:=gen_random_uuid();
        a:=format('select public.resolve_cash_request(%L,''expense'',%L,true)',shop,pending_key);
        b:=format(command,shop,branch,'pay',body||jsonb_build_object('id',f->'expenses'->2,'key',pending_key));
        expected:='NV003';
      when 6 then
        second_actor:=owner_id; pending_key:=gen_random_uuid();
        a:=format(command,shop,branch,'pay',body||jsonb_build_object('id',f->'expenses'->2,'key',pending_key));
        b:=format('select public.resolve_cash_request(%L,''expense'',%L,true)',shop,pending_key);
      when 7 then
        second_actor:=owner_id;
        a:=format(command,shop,branch,'edit',jsonb_build_object('id',f->'expenses'->3,'revision',2,
          'category_id',f->>'category','concept','Concepto corregido durante el pago','amount','11.00',
          'spent_on',(now() at time zone 'America/Santo_Domingo')::date));
        b:=format(command,shop,branch,'pay',body||jsonb_build_object('id',f->'expenses'->3));
        expected:='NV001';
    end case;
    perform extensions.dblink_exec('exp_a',format('set request.jwt.claim.sub=%L',first_actor));
    perform extensions.dblink_exec('exp_b',format('set request.jwt.claim.sub=%L',second_actor));
    perform extensions.dblink_exec('exp_a','begin');
    select answer into strict first from extensions.dblink('exp_a',format('select public.test_expense_race(%L)',a)) q(answer jsonb);
    if first ? 'sqlstate' then raise exception 'La primera operación falló en %: %',round,first; end if;
    if extensions.dblink_send_query('exp_b',format('select public.test_expense_race(%L)',b))<>1 then raise exception 'No se inició la conexión B'; end if;
    blocked:=false;
    for attempt in 1..200 loop
      if aid=any(pg_blocking_pids(bid)) then blocked:=true; exit; end if;
      if extensions.dblink_is_busy('exp_b')=0 then
        select answer into second from extensions.dblink_get_result('exp_b') q(answer jsonb);
        raise exception 'La segunda operación % no esperó el bloqueo: %',round,second;
      end if;
      perform pg_sleep(0.1);
    end loop;
    if not blocked then raise exception 'No se observó el bloqueo en %',round; end if;
    perform extensions.dblink_exec('exp_a','commit');
    select answer into strict second from extensions.dblink_get_result('exp_b') q(answer jsonb);
    perform answer from extensions.dblink_get_result('exp_b') q(answer jsonb);
    if (second->>'sqlstate') is distinct from expected then raise exception 'Resultado inesperado en %: %',round,second; end if;
    if round=2 and first is distinct from second then raise exception 'El reintento duplicó el desembolso'; end if;
    if round=6 and second#>>'{value,status}' is distinct from 'confirmed' then raise exception 'Se ocultó el desembolso confirmado'; end if;
  end loop;
  if (select count(*) from public.expense_disbursements where laundry_id=shop)<>3
    or (select count(*) from public.cash_movements where laundry_id=shop)<>3
    or (select count(*) from public.audit_log where laundry_id=shop and action='expense_activity' and cash_context->>'operation'='pay')<>3
    or (select nuvora_private.cash_expected(s) from public.cash_shifts s where s.id=turn)<>15 then
    raise exception 'La carrera de gastos modificó el saldo o duplicó registros';
  end if;
  perform extensions.dblink_disconnect('exp_a');
  perform extensions.dblink_disconnect('exp_b');
exception when others then
  if 'exp_a'=any(extensions.dblink_get_connections()) then perform extensions.dblink_disconnect('exp_a'); end if;
  if 'exp_b'=any(extensions.dblink_get_connections()) then perform extensions.dblink_disconnect('exp_b'); end if;
  raise;
end $$;
drop function public.test_expense_race(text);
