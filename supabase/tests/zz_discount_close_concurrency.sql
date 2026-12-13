-- Two independently connected transactions in the disposable test database.
begin;
create extension if not exists dblink with schema extensions;
create function public.test_discount_close_fixture() returns jsonb language plpgsql as $$
declare actor uuid:=gen_random_uuid(); shop uuid; branch uuid; customer uuid; service uuid; discount uuid; ticket uuid; invoice_key uuid;
begin
  insert into auth.users(id,email) values(actor,actor::text||'@example.invalid');
  perform set_config('request.jwt.claim.sub',actor::text,true);
  shop:=public.create_laundry('Prueba de concurrencia','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  perform public.cash_command(shop,'open',public.cash_command(shop,'save',null,
    jsonb_build_object('name','Caja de pruebas','branch',branch)),jsonb_build_object('request',gen_random_uuid(),'fund',10000));
  insert into public.customers(laundry_id,name) values(shop,'Cliente de prueba') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado','pieza',100) returning id into service;
  discount:=(public.manage_catalog_discount(shop,'save',null,
    '{"name":"Revisión","kind":"percent","value":"10","needs_approval":true,"stackable":true,"active":true,
      "scope":{"services":[],"categories":[],"branches":[],"customers":[],"lists":[]}}')#>>'{}')::uuid;
  ticket:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  invoice_key:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ticket,'revision',0,'condition','cash'))#>>'{}')::uuid;
  return jsonb_build_object('shop',shop,'branch',branch,'actor',actor,'order',ticket,'invoice',invoice_key,'discount',discount);
end $$;
commit;

do $$
declare
  conn text:=format('host=127.0.0.1 port=%s dbname=%L user=%L password=local-test-only',
    current_setting('port'),current_database(),current_user);
  fixture jsonb; context jsonb; review jsonb; first_result jsonb; second_result jsonb;
  first_pid integer; second_pid integer; round_no integer; attempt integer; awaited boolean;
  first_command text; last_command text; first_payload jsonb; last_payload jsonb;
  ledger_key bigint;
  call_format text:='select public.internal_billing(%L::uuid,%L::uuid,%L,%L::jsonb)';
begin
  perform extensions.dblink_connect('discount_a',conn);
  perform extensions.dblink_connect('discount_b',conn);
  select pid into first_pid from extensions.dblink('discount_a','select pg_backend_pid()') as r(pid int);
  select pid into second_pid from extensions.dblink('discount_b','select pg_backend_pid()') as r(pid int);
  perform extensions.dblink_exec('discount_a','set statement_timeout=''12s''');
  perform extensions.dblink_exec('discount_b','set statement_timeout=''12s''');

  for round_no in 1..3 loop
    select value into fixture from extensions.dblink('discount_a','select public.test_discount_close_fixture()') as r(value jsonb);
    ledger_key:=hashtextextended('billing-ledger:'||(fixture->>'shop'),0);
    perform set_config('request.jwt.claim.sub',fixture->>'actor',true);
    perform extensions.dblink_exec('discount_a',format('set request.jwt.claim.sub=%L',fixture->>'actor'));
    perform extensions.dblink_exec('discount_b',format('set request.jwt.claim.sub=%L',fixture->>'actor'));
    context:=jsonb_build_object('order',fixture->'order','invoice',fixture->'invoice','discount',fixture->'discount');
    select value into review from extensions.dblink('discount_a',format(call_format,fixture->>'shop',fixture->>'branch','draft_review',context)) as r(value jsonb);
    if round_no>=2 then
      select value into review from extensions.dblink('discount_a',format(call_format,fixture->>'shop',fixture->>'branch',
        'draft_catalog_apply',context||jsonb_build_object('review',review->>'review'))) as r(value jsonb);
    end if;
    if round_no=3 then
      select value into review from extensions.dblink('discount_a',format(call_format,fixture->>'shop',fixture->>'branch',
        'draft_catalog_authorize',context||jsonb_build_object('review',review->>'review'))) as r(value jsonb);
    end if;

    first_command:=case round_no when 1 then 'draft_catalog_apply' when 2 then 'draft_catalog_authorize' else 'collect' end;
    last_command:=case round_no when 1 then 'draft_catalog_authorize' else 'issue' end;
    first_payload:=case when round_no=3 then jsonb_build_object('order',fixture->'order','key',gen_random_uuid(),'balance',100,
      'expected_revision',0,'mode','partial','methods','[{"method":"cash","amount":"20.00"}]'::jsonb)
      else context||jsonb_build_object('review',review->>'review') end;

    perform extensions.dblink_exec('discount_a','begin');
    select value into first_result from extensions.dblink('discount_a',format(call_format,fixture->>'shop',fixture->>'branch',first_command,first_payload)) as r(value jsonb);
    last_payload:=context||jsonb_build_object('review',case when round_no=1 then first_result->>'review' else review->>'review' end);
    if extensions.dblink_send_query('discount_b',format(call_format,fixture->>'shop',fixture->>'branch',last_command,last_payload))<>1 then
      raise exception 'No se inició la segunda transacción';
    end if;

    awaited:=false;
    for attempt in 1..75 loop
      if first_pid=any(pg_blocking_pids(second_pid)) and exists(
        select 1 from pg_locks where pid=second_pid and locktype='advisory' and not granted and objsubid=1
          and classid::bigint=((ledger_key>>32)&4294967295) and objid::bigint=(ledger_key&4294967295)
      ) then awaited:=true; exit; end if;
      perform pg_sleep(0.02);
    end loop;
    if not awaited then raise exception 'La operación % no esperó al bloqueo del libro financiero',round_no; end if;
    perform extensions.dblink_exec('discount_a','commit');

    select value into second_result from extensions.dblink_get_result('discount_b',false) as r(value jsonb);
    if round_no=1 then
      if second_result#>>'{configured,0,state}' is distinct from 'applied' then raise exception 'Falló aplicación/autorización concurrente'; end if;
    else
      if second_result is not null or extensions.dblink_error_message('discount_b') not like '%Los importes cambiaron%' then
        raise exception 'Se emitió con una revisión obsoleta en la prueba %',round_no;
      end if;
      if round_no=2 then
        select value into review from extensions.dblink('discount_a',format(call_format,fixture->>'shop',fixture->>'branch',
          'issue',context||jsonb_build_object('review',first_result->>'review'))) as r(value jsonb);
        if review#>>'{}' not like 'FAC-%' then raise exception 'Falló la emisión con la revisión correcta'; end if;
      else
        select value into review from extensions.dblink('discount_a',format(call_format,fixture->>'shop',fixture->>'branch','draft_review',context)) as r(value jsonb);
        if (review->>'advances')::numeric is distinct from 20::numeric or review#>>'{configured,0,state}' is distinct from 'pending' then
          raise exception 'No se invalidó la autorización después del anticipo';
        end if;
      end if;
    end if;
    perform value from extensions.dblink_get_result('discount_b',false) as r(value jsonb);
  end loop;
  perform extensions.dblink_disconnect('discount_a');
  perform extensions.dblink_disconnect('discount_b');
end $$;

drop function public.test_discount_close_fixture();
