begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); clerk uuid:=gen_random_uuid(); operator_id uuid:=gen_random_uuid();
  shop uuid; branch uuid; other_branch uuid; box uuid; other_box uuid; turn uuid; other_turn uuid;
  customer uuid; svc uuid; ord uuid; pid uuid; component_move uuid; report jsonb; snapshot_rows jsonb;
begin
  insert into auth.users(id) values(owner_id),(manager_id),(clerk),(operator_id);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Conciliación aislada','DOP');
  insert into nuvora_private.billing_enabled values(shop);
  select id into strict branch from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Sucursal reservada') returning id into other_branch;
  insert into public.memberships(laundry_id,user_id,role) values(shop,manager_id,'manager'),(shop,clerk,'cashier'),(shop,operator_id,'operator');
  insert into public.membership_branches values(shop,manager_id,branch),(shop,clerk,branch),(shop,operator_id,branch) on conflict do nothing;
  insert into public.customers(laundry_id,name) values(shop,'Cliente conciliación') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado de conciliación','pieza',100) returning id into svc;
  ord:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',svc,'quantity',1)));
  box:=public.cash_command(shop,'save',null,jsonb_build_object('branch',branch,'name','Caja visible'));
  perform public.cash_command(shop,'assign',box,jsonb_build_object('revision',0,'users',array[clerk]));
  turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund',10,'responsible',clerk));
  other_box:=public.cash_command(shop,'save',null,jsonb_build_object('branch',other_branch,'name','Caja privada'));
  other_turn:=public.cash_command(shop,'open',other_box,jsonb_build_object('request',gen_random_uuid(),'fund',10));
  perform public.cash_manual_movement(shop,other_branch,other_turn,
    jsonb_build_object('key',gen_random_uuid(),'kind','manual_in','amount','155','reason','Dato restringido'));

  pid:=(public.internal_billing(shop,branch,'collect',jsonb_build_object('order',ord,'balance',100,'expected_revision',0,
    'mode','partial','key',gen_random_uuid(),'cash_shift',turn,'methods','[{"method":"cash","amount":20},{"method":"debit","amount":10}]'::jsonb))->>'id')::uuid;
  set constraints cash_payment_reconciled immediate;
  select id into strict component_move from public.cash_movements where payment_id=pid and method_code='cash';
  report:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'status','difference'));
  if report#>>'{counts,difference}' is distinct from '0' then raise exception 'Falso positivo de cobro mixto: %',report->'rows'; end if;
  -- Corrupt a committed-looking ledger fixture only inside this rolled-back test.
  alter table public.cash_movements disable trigger cash_movements_immutable;
  update public.cash_movements set amount=19.99 where id=component_move;
  alter table public.cash_movements enable trigger cash_movements_immutable;
  select jsonb_agg(to_jsonb(m) order by m.id) into snapshot_rows from public.cash_movements m where m.laundry_id=shop;

  set local role authenticated;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  report:=public.cash_reconciliation(shop,'{"status":"difference"}');
  if report#>>'{counts,difference}' is distinct from '1' or report#>>'{rows,0,id}' is distinct from pid::text
    or report#>>'{rows,0,issue}' is distinct from 'movement_match' or jsonb_array_length(report->'registers')<>1
    or exists(select from jsonb_array_elements(report->'totals') t where (t->>'entries')::numeric<>0) then
    raise exception 'No detectó el descuadre o filtró datos de otra sucursal: %',report;
  end if;
  begin
    perform public.cash_reconciliation(shop,jsonb_build_object('branch',other_branch));
    raise exception 'Administrador accedió directamente a otra sucursal';
  exception when insufficient_privilege then null; end;
  report:=public.cash_reconciliation(shop,jsonb_build_object('register',other_box,'status','all'));
  if jsonb_array_length(report->'rows')<>0 or jsonb_array_length(report->'totals')<>0 then raise exception 'La caja ajena filtró datos'; end if;
  perform set_config('request.jwt.claim.sub',clerk::text,true);
  report:=public.cash_reconciliation(shop,'{"status":"all"}');
  if report->>'administrative' is distinct from 'false' or jsonb_array_length(report->'balances')<>1
    or report#>>'{counts,difference}' is distinct from '1'
    or jsonb_array_length(report->'obligations')<>0 or jsonb_array_length(report->'adjustments')<>0 then
    raise exception 'Cajero recibió indicadores administrativos o de otro turno';
  end if;
  perform set_config('request.jwt.claim.sub',operator_id::text,true);
  begin
    perform public.cash_reconciliation(shop,'{}');
    raise exception 'El operador recibió datos financieros';
  exception when insufficient_privilege then null; end;
  reset role;
  if (select jsonb_agg(to_jsonb(m) order by m.id) from public.cash_movements m where m.laundry_id=shop) is distinct from snapshot_rows
    or has_function_privilege('anon','public.cash_reconciliation(uuid,jsonb)','execute') then raise exception 'La conciliación escribió o permite acceso anónimo'; end if;
end $$;
rollback;
