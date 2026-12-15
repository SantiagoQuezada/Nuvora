begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); clerk uuid:=gen_random_uuid(); operator_id uuid:=gen_random_uuid();
  shop uuid; branch uuid; other_branch uuid; box uuid; other_box uuid; turn uuid; other_turn uuid;
  customer uuid; svc uuid; ord uuid; pid uuid; component_move uuid; report jsonb; snapshot_rows jsonb;
  new_payment uuid; historical_payment uuid; paid_id uuid; outside_shop uuid; recorded_cutover timestamptz;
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
    or exists(select from jsonb_array_elements(report->'totals') t where t ?| array['expenses','recoveries'])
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
  -- Create two legitimate receipts, then remove their ledger movements only here.
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  update nuvora_private.cash_ledger_enabled set enabled_at=now()-interval '1 hour' where laundry_id=shop
    returning enabled_at into strict recorded_cutover;
  set constraints cash_payment_reconciled deferred;
  for i in 1..2 loop
    ord:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
      jsonb_build_array(jsonb_build_object('service_id',svc,'quantity',1)));
    paid_id:=(public.internal_billing(shop,branch,'collect',jsonb_build_object('order',ord,'balance',100,'expected_revision',0,
      'mode','partial','key',gen_random_uuid(),'cash_shift',turn,'methods','[{"method":"cash","amount":10}]'::jsonb))->>'id')::uuid;
    if i=1 then new_payment:=paid_id;
    else historical_payment:=paid_id; end if;
  end loop;
  set constraints cash_payment_reconciled immediate;
  update public.payments set created_at=recorded_cutover-interval '1 minute',paid_at=recorded_cutover-interval '1 minute'
    where id=historical_payment;
  alter table public.cash_movements disable trigger cash_movements_immutable;
  delete from public.cash_movements where laundry_id=shop and payment_id in (new_payment,historical_payment);
  alter table public.cash_movements enable trigger cash_movements_immutable;

  set local role authenticated;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  report:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'register',box,'turn_number',
    (public.cash_read(shop,branch,'shifts','{}')#>>'{shifts,0,number}')::bigint,'status','difference'));
  if report->>'scope' is distinct from 'turn' or report#>>'{counts,difference}' is distinct from '1'
     or report#>>'{branch_counts,difference}' is distinct from '2' or report->>'unassigned_differences' is distinct from '1'
     or report#>>'{branch_counts,historical}' is distinct from '1' or report#>>'{rows,0,id}' is distinct from pid::text then
    raise exception 'El ámbito del turno ocultó o absorbió una discrepancia sin asignar: %',report;
  end if;
  report:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'unassigned',true,'status','difference'));
  if report->>'scope' is distinct from 'unassigned' or jsonb_array_length(report->'rows')<>1
     or report#>>'{rows,0,id}' is distinct from new_payment::text or report#>>'{rows,0,shift_number}' is not null
     or jsonb_array_length(report->'balances')<>0 or jsonb_array_length(report->'totals')<>0 then
    raise exception 'Se atribuyó un turno o un saldo a un cobro sin movimiento';
  end if;
  report:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'unassigned',true,'status','difference','offset',12));
  if jsonb_array_length(report->'rows')<>0 or report#>>'{counts,difference}' is distinct from '1'
     or report#>>'{branch_counts,difference}' is distinct from '2' then
    raise exception 'La paginación cambió los indicadores o repitió operaciones'; end if;
  report:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'unassigned',true,'status','difference',
    'from',(now() at time zone 'America/Santo_Domingo')::date-3,'to',(now() at time zone 'America/Santo_Domingo')::date-2));
  if jsonb_array_length(report->'rows')<>0 or report->>'unassigned_differences' is distinct from '0' then
    raise exception 'El período no limitó las discrepancias sin turno'; end if;
  report:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'id',historical_payment,'status','historical'));
  if report#>>'{rows,0,issue}' is distinct from 'before_integration' then raise exception 'Se perdió la evidencia de corte histórico'; end if;
  reset role;
  delete from nuvora_private.billing_enabled where laundry_id=shop;
  report:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'id',historical_payment,'status','historical'));
  if report#>>'{rows,0,id}' is distinct from historical_payment::text then
    raise exception 'La falta de un indicador borró una fecha de corte existente'; end if;
  delete from nuvora_private.cash_ledger_enabled where laundry_id=shop;
  report:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'id',new_payment,'status','difference'));
  if report#>>'{rows,0,issue}' is distinct from 'activation_unknown' then
    raise exception 'Una integración incompleta ocultó el cobro sin movimiento'; end if;
  delete from public.membership_branches where laundry_id=shop and user_id=manager_id;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  begin
    perform public.cash_reconciliation(shop,jsonb_build_object('branch',branch));
    raise exception 'El administrador conservó acceso tras perder la sucursal';
  exception when insufficient_privilege then null; end;
  begin
    perform public.cash_reconciliation(shop,'{}');
    raise exception 'Un administrador sin sucursales recibió indicadores generales';
  exception when insufficient_privilege then null; end;
  reset role;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.set_staff_active(shop,clerk,false);
  perform set_config('request.jwt.claim.sub',operator_id::text,true);
  outside_shop:=public.create_laundry('Otra lavandería conciliación','DOP');
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',clerk::text,true);
  begin
    perform public.cash_reconciliation(shop,'{}');
    raise exception 'El cajero desactivado conservó acceso';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  begin
    perform public.cash_reconciliation(outside_shop,'{}');
    raise exception 'Se accedió a otra lavandería';
  exception when insufficient_privilege then null; end;
  reset role;
end $$;
rollback;
