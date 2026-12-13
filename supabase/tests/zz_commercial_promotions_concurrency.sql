-- Dedicated fixtures and two genuine sessions in the disposable regression database.
begin;
create extension if not exists dblink with schema extensions;
create function public.test_campaign_race(is_coupon boolean) returns jsonb language plpgsql as $$
declare actor uuid:=gen_random_uuid(); shop uuid; branch uuid; customer uuid; service uuid; discount uuid;
  promotion uuid; doc uuid; ticket uuid; draft jsonb; selections jsonb:='[]'; step int;
  today date:=(clock_timestamp() at time zone 'America/Santo_Domingo')::date;
begin
  insert into auth.users(id,email) values(actor,actor::text||'@example.invalid');
  perform set_config('request.jwt.claim.sub',actor::text,true);
  shop:=public.create_laundry('Concurrencia de campañas','DOP');
  select id into branch from public.branches where laundry_id=shop and is_main;
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.customers(laundry_id,name) values(shop,'Cliente de prueba') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado','pieza',100) returning id into service;
  discount:=(public.manage_catalog_discount(shop,'save',null,
    '{"name":"Descuento del 100 %","kind":"percent","value":"100","needs_approval":false,"stackable":true,"active":true,"usage_mode":"campaign",
      "scope":{"services":[],"categories":[],"branches":[],"customers":[],"lists":[]}}')#>>'{}')::uuid;
  promotion:=(public.manage_catalog_campaign(shop,'promotion','save',null,jsonb_build_object('name','Campaña de prueba','discount_id',discount,
    'mode',case when is_coupon then 'coupon' else 'automatic' end,'status','active','starts_on',today-1,'ends_on',today+1,
    'weekdays',array[1,2,3,4,5,6,7],'first_purchase',not is_coupon))#>>'{}')::uuid;
  if is_coupon then
    perform public.manage_catalog_campaign(shop,'coupon','save',null,jsonb_build_object('promotion_id',promotion,'code','ULTIMO','usage_limit',1));
  end if;
  for step in 1..2 loop
    ticket:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
      jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    doc:=(public.internal_billing(shop,branch,'draft',jsonb_build_object('order',ticket,'revision',0,'condition','cash'))#>>'{}')::uuid;
    draft:=public.internal_billing(shop,branch,'draft_review',jsonb_build_object('order',ticket,'invoice',doc));
    if is_coupon then
      draft:=public.internal_billing(shop,branch,'draft_coupon_apply',jsonb_build_object('order',ticket,'invoice',doc,'code','ULTIMO','review',draft->>'review'));
    end if;
    if (draft->>'total')::numeric is distinct from 0::numeric then raise exception 'Los borradores debían ser elegibles antes de emitir'; end if;
    selections:=selections||jsonb_build_array(jsonb_build_object('order',ticket,'invoice',doc,'review',draft->>'review'));
  end loop;
  return jsonb_build_object('shop',shop,'branch',branch,'actor',actor,'promotion',promotion,'drafts',selections);
end $$;
commit;

do $$
declare
  conn text:=format('host=127.0.0.1 port=%s dbname=%L user=%L password=local-test-only',
    current_setting('port'),current_database(),current_user);
  fixture jsonb; first_pid int; second_pid int; attempt int; waited boolean; test_coupon boolean; result jsonb; key bigint;
  first_call text; second_call text;
  call_format text:='select public.internal_billing(%L::uuid,%L::uuid,''issue'',%L::jsonb)';
begin
  perform extensions.dblink_connect('campaign_a',conn);
  perform extensions.dblink_connect('campaign_b',conn);
  select pid into first_pid from extensions.dblink('campaign_a','select pg_backend_pid()') as r(pid int);
  select pid into second_pid from extensions.dblink('campaign_b','select pg_backend_pid()') as r(pid int);
  perform extensions.dblink_exec('campaign_a','set statement_timeout=''12s''');
  perform extensions.dblink_exec('campaign_b','set statement_timeout=''12s''');
  foreach test_coupon in array array[true,false] loop
    select value into fixture from extensions.dblink('campaign_a',format('select public.test_campaign_race(%L)',test_coupon)) as r(value jsonb);
    key:=hashtextextended('billing-ledger:'||(fixture->>'shop'),0);
    perform extensions.dblink_exec('campaign_a',format('set request.jwt.claim.sub=%L',fixture->>'actor'));
    perform extensions.dblink_exec('campaign_b',format('set request.jwt.claim.sub=%L',fixture->>'actor'));
    first_call:=format(call_format,fixture->>'shop',fixture->>'branch',fixture->'drafts'->0);
    second_call:=format(call_format,fixture->>'shop',fixture->>'branch',fixture->'drafts'->1);
    perform extensions.dblink_exec('campaign_a','begin');
    select value into result from extensions.dblink('campaign_a',first_call) as r(value jsonb);
    if result#>>'{}' not like 'FAC-%' then raise exception 'Falló la emisión ganadora'; end if;
    if extensions.dblink_send_query('campaign_b',second_call)<>1 then raise exception 'No se inició la emisión concurrente'; end if;
    waited:=false;
    for attempt in 1..75 loop
      if first_pid=any(pg_blocking_pids(second_pid)) and exists(select 1 from pg_locks where pid=second_pid and locktype='advisory' and not granted
        and objsubid=1 and classid::bigint=((key>>32)&4294967295) and objid::bigint=(key&4294967295)) then
        waited:=true; exit;
      end if;
      perform pg_sleep(0.02);
    end loop;
    if not waited then raise exception 'Las dos emisiones no compartieron el bloqueo financiero'; end if;
    perform extensions.dblink_exec('campaign_a','commit');
    select value into result from extensions.dblink_get_result('campaign_b',false) as r(value jsonb);
    if result is not null or extensions.dblink_error_message('campaign_b') not like '%Los importes cambiaron%' then
      raise exception 'Se emitió una segunda primera compra o se superó el último uso';
    end if;
    perform value from extensions.dblink_get_result('campaign_b',false) as r(value jsonb);
    perform value from extensions.dblink('campaign_a',first_call) as r(value jsonb);
    if (select count(*) from public.promotion_redemptions where promotion_id=(fixture->>'promotion')::uuid)<>1
      or exists(select 1 from public.payments where laundry_id=(fixture->>'shop')::uuid) then
      raise exception 'Canjes duplicados o cobro de cero';
    end if;
  end loop;
  perform extensions.dblink_disconnect('campaign_a');
  perform extensions.dblink_disconnect('campaign_b');
end $$;
drop function public.test_campaign_race(boolean);
