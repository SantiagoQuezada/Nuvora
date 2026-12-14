begin;
do $$
declare owner_id uuid:=gen_random_uuid(); cashier uuid:=gen_random_uuid(); shop uuid; branch uuid; box uuid; turn uuid;
  request uuid; count_key uuid; doc uuid; result jsonb; payload jsonb; opening jsonb;
begin
  insert into auth.users(id,email) values(owner_id,'legacy-cash-owner@example.invalid'),(cashier,'legacy-cash-operator@example.invalid');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Caja de moneda anterior','JPY');
  select id into strict branch from public.branches where laundry_id=shop and is_main;
  insert into public.memberships(laundry_id,user_id,role) values(shop,cashier,'cashier');
  insert into public.membership_branches values(shop,cashier,branch) on conflict do nothing;

  -- Build a pre-migration fixture, leaving every other constraint and trigger intact.
  alter table public.cash_registers disable trigger cash_register_supported_currency;
  alter table public.cash_shifts disable trigger cash_shift_supported_currency;
  box:=public.cash_command(shop,'save',null,jsonb_build_object('branch',branch,'name','Caja histórica'));
  perform public.cash_command(shop,'assign',box,jsonb_build_object('revision',0,'users',array[cashier]));
  opening:=jsonb_build_object('request',gen_random_uuid(),'fund','100.25','responsible',cashier);
  turn:=public.cash_command(shop,'open',box,opening);
  alter table public.cash_shifts enable trigger cash_shift_supported_currency;
  alter table public.cash_registers enable trigger cash_register_supported_currency;

  set local role authenticated;
  if public.cash_command(shop,'open',box,opening)<>turn then raise exception 'Se perdió la recuperación de apertura histórica'; end if;
  if public.cash_read(shop,branch,'registers','{}')#>>'{registers,0,currency_supported}' is distinct from 'false' then
    raise exception 'La caja histórica no informa que su moneda carece de catálogo';
  end if;
  begin
    perform public.cash_command(shop,'save',null,jsonb_build_object('branch',branch,'name','Caja no admitida'));
    raise exception 'Se creó una caja con moneda sin denominaciones';
  exception when sqlstate 'NV005' then null; end;
  perform set_config('request.jwt.claim.sub',cashier::text,true);
  begin
    perform public.cash_closure_command(shop,turn,'request',jsonb_build_object('key',gen_random_uuid()));
    raise exception 'El cajero inició la excepción supervisada';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.set_staff_active(shop,cashier,false);
  request:=public.cash_closure_command(shop,turn,'request',jsonb_build_object('key',gen_random_uuid()));
  payload:=jsonb_build_object('key',gen_random_uuid(),'close',request,'legacy_total','100.29','reason','Conteo físico anterior');
  begin
    perform public.cash_closure_command(shop,turn,'final',payload||'{"legacy_total":"100.291"}');
    raise exception 'Se aceptó precisión superior a la del libro';
  exception when sqlstate 'NV005' then null; end;
  begin
    perform public.cash_closure_command(shop,turn,'final',payload||'{"counts":{"100":1},"reason":""}');
    raise exception 'Se aceptaron denominaciones ficticias';
  exception when sqlstate 'NV005' then null; end;
  count_key:=public.cash_closure_command(shop,turn,'final',payload);
  if public.cash_closure_command(shop,turn,'final',payload)<>count_key then raise exception 'Conteo supervisado no idempotente'; end if;
  begin
    perform public.cash_closure_command(shop,turn,'final',payload||'{"legacy_total":"100.28"}');
    raise exception 'La solicitud se vinculó a un total diferente';
  exception when sqlstate 'NV003' then null; end;
  doc:=public.cash_closure_command(shop,turn,'confirm',jsonb_build_object('key',gen_random_uuid(),'close',request,
    'reason','Autoriza diferencia verificada'));
  result:=public.cash_closure_read(shop,branch,'closures',jsonb_build_object('id',doc))#>'{rows,0}';
  if result->>'currency' is distinct from 'JPY'
    or result#>>'{detail,snapshot,count_source}' is distinct from 'supervised_total'
    or (result#>>'{detail,snapshot,opening_fund}')::numeric is distinct from 100.25
    or (result#>>'{detail,snapshot,difference}')::numeric is distinct from 0.04
    or result#>>'{detail,snapshot,responsible_id}' is distinct from cashier::text then
    raise exception 'El cierre supervisado no conservó moneda, precisión o responsable';
  end if;
  begin
    perform public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund','0'));
    raise exception 'La caja anterior admitió un nuevo turno sin catálogo';
  exception when sqlstate 'NV005' then null; end;
  perform set_config('request.jwt.claim.sub',cashier::text,true);
  begin
    perform public.cash_closure_read(shop,branch,'closures','{}');
    raise exception 'El cierre supervisado restituyó privilegios';
  exception when insufficient_privilege then null; end;
  reset role;
  if (select currency from public.cash_registers where id=box) is distinct from 'JPY'
    or (select currency from public.cash_shifts where id=turn) is distinct from 'JPY'
    or exists(select from public.cash_movements where shift_id=turn) then raise exception 'Se alteró el histórico'; end if;
end $$;
rollback;