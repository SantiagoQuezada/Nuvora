begin;
grant insert on storage.objects to authenticated;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); cashier_id uuid:=gen_random_uuid();
  operator_id uuid:=gen_random_uuid(); courier_id uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
  shop uuid; other_shop uuid; branch uuid; other_branch uuid; category uuid; box uuid; turn uuid; closed_box uuid; closed_turn uuid;
  cash_expense uuid; online_expense uuid; small_expense uuid; historical_id uuid; recurrence uuid; occurrence uuid;
  today date:=(now() at time zone 'America/Santo_Domingo')::date;
  input jsonb; payload jsonb; money_key uuid:=gen_random_uuid(); late_key uuid:=gen_random_uuid(); own_count jsonb;
  evidence text; reserve_after text; d uuid; initial_cash numeric; r jsonb; i int; role_actor uuid;
begin
  insert into auth.users(id,email) values(owner_id,'expense-owner@example.invalid'),(manager_id,'expense-manager@example.invalid'),
    (cashier_id,'expense-cashier@example.invalid'),(operator_id,'expense-operator@example.invalid'),(outsider,'expense-other@example.invalid'),
    (courier_id,'expense-courier@example.invalid');
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  other_shop:=public.create_laundry('Empresa de gastos ajena','DOP');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Prueba administración de gastos','DOP');
  select id into strict branch from public.branches where laundry_id=shop and is_main;
  insert into public.branches(laundry_id,name) values(shop,'Sede de gastos alterna') returning id into other_branch;
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.memberships(laundry_id,user_id,role) values
    (shop,manager_id,'manager'),(shop,cashier_id,'cashier'),(shop,operator_id,'operator'),(shop,courier_id,'courier');
  insert into public.membership_branches values(shop,manager_id,branch),(shop,cashier_id,branch),(shop,operator_id,branch),(shop,courier_id,branch)
    on conflict do nothing;
  select id into strict category from public.expense_categories where laundry_id=shop and legacy_code='servicios';
  if (select count(*) from public.expense_categories where laundry_id=shop)<>9 then raise exception 'Faltan categorías iniciales'; end if;
  input:=jsonb_build_object('category_id',category,'concept','Servicio de prueba','amount','75.00','spent_on',today,'due_on',today+1);
  insert into public.expenses(laundry_id,branch_id,category_id,category,concept,description,currency,amount,spent_on,created_by)
    values(shop,branch,category,'servicios','Histórico realista','Histórico realista','DOP',13.24,today-30,owner_id) returning id into historical_id;
  closed_box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja finalizada','branch',branch));
  closed_turn:=public.cash_command(shop,'open',closed_box,jsonb_build_object('request',gen_random_uuid(),'fund',0));
  perform public.cash_command(shop,'finish',closed_turn,'{"reason":"Turno sin movimientos"}');
  box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja de gastos','branch',branch));
  turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund',100));

  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  set local role authenticated;
  cash_expense:=(public.expense_command(shop,branch,'create',input||jsonb_build_object('key',gen_random_uuid()))#>>'{}')::uuid;
  perform public.expense_command(shop,branch,'submit',jsonb_build_object('id',cash_expense,'revision',0));
  begin
    perform public.expense_command(shop,branch,'approve',jsonb_build_object('id',cash_expense,'revision',1));
    raise exception 'Un cajero aprobó un gasto';
  exception when insufficient_privilege then null; end;
  begin
    perform public.expense_command(shop,branch,'pay',jsonb_build_object('id',cash_expense,'revision',1,'amount','75','key',gen_random_uuid()));
    raise exception 'Un cajero pagó un gasto';
  exception when insufficient_privilege then null; end;
  begin
    perform public.expense_command(shop,other_branch,'create',input||jsonb_build_object('key',gen_random_uuid()));
    raise exception 'Un cajero operó otra sucursal';
  exception when insufficient_privilege then null; end;
  own_count:=public.expense_read(shop,branch,'list','{}');
  if (own_count->>'total')::int<>1 then raise exception 'El cajero vio solicitudes ajenas'; end if;
  evidence:=public.expense_command(shop,branch,'attachment',jsonb_build_object('id',cash_expense,'mime','application/pdf','name','recibo.pdf','size',20))#>>'{}';
  reserve_after:=public.expense_command(shop,branch,'attachment',jsonb_build_object('id',cash_expense,'mime','image/png','name','otro.png','size',19))#>>'{}';
  if not public.may_upload_expense_evidence(evidence,'application/pdf',20) then
    raise exception 'No se autorizó la comprobación previa de Storage'; end if;
  if public.may_upload_expense_evidence(evidence||'-otra','application/pdf',20)
    or public.may_upload_expense_evidence(reserve_after,'image/png',20) then
    raise exception 'La autorización no está vinculada a la reserva'; end if;
  set local role service_role;
  insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',evidence,'{"mimetype":"application/pdf","size":20}');
  set local role authenticated;
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',evidence||'-otra','{"mimetype":"application/pdf","size":20}');
    raise exception 'Se aceptó una ruta arbitraria de Storage';
  exception when insufficient_privilege then null; end;
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',reserve_after,'{"mimetype":"image/png","size":20}');
    raise exception 'Se aceptó un archivo distinto a la reserva';
  exception when insufficient_privilege then null; end;
  begin
    perform public.expense_command(shop,branch,'attachment',jsonb_build_object('id',cash_expense,'mime','text/html','name','sitio.html','size',20));
    raise exception 'Se aceptó un formato ajeno';
  exception when sqlstate 'NV005' then null; end;
  begin
    delete from public.expenses where id=cash_expense;
    raise exception 'Un usuario pudo borrar el gasto';
  exception when insufficient_privilege then null; end;
  foreach role_actor in array array[operator_id,courier_id,outsider] loop
    perform set_config('request.jwt.claim.sub',role_actor::text,true);
    if exists(select from storage.objects where name=evidence) then raise exception 'El documento se expuso'; end if;
    begin
      perform public.expense_read(shop,branch,'list','{}');
      raise exception 'El rol obtuvo acceso a gastos';
    exception when insufficient_privilege then null; end;
  end loop;

  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  perform public.expense_command(shop,branch,'reject',jsonb_build_object('id',cash_expense,'revision',1,'reason','Revisar la solicitud'));
  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  perform public.expense_command(shop,branch,'submit',jsonb_build_object('id',cash_expense,'revision',2));
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  perform public.expense_command(shop,branch,'approve',jsonb_build_object('id',cash_expense,'revision',3));
  perform public.expense_command(shop,branch,'edit',input||jsonb_build_object('id',cash_expense,'revision',4,'provider','Proveedor de prueba'));
  payload:=jsonb_build_object('id',cash_expense,'revision',5,'key',money_key,'method','cash','shift',turn,'amount','75.00');
  begin
    perform public.expense_command(shop,branch,'pay',payload);
    raise exception 'Se pagó un gasto cuya aprobación ya no era válida';
  exception when sqlstate 'NV005' then null; end;
  if public.resolve_cash_request(shop,'expense',money_key,false)->>'status'<>'unknown' then raise exception 'El rechazo dejó un recibo'; end if;
  reset role;
  if exists(select from public.cash_movements where laundry_id=shop) then raise exception 'La aprobación generó movimiento'; end if;
  set local role authenticated;
  perform public.expense_command(shop,branch,'approve',jsonb_build_object('id',cash_expense,'revision',5));
  payload:=payload||'{"revision":6}';
  begin
    perform public.expense_command(shop,branch,'pay',payload||jsonb_build_object('shift',closed_turn));
    raise exception 'Se utilizó un turno finalizado';
  exception when sqlstate 'NV005' then null; end;
  perform public.expense_command(shop,branch,'pay',payload);
  if public.expense_command(shop,branch,'pay',payload) is distinct from to_jsonb(cash_expense)
    or public.resolve_cash_request(shop,'expense',money_key,true) is distinct from '{"status":"confirmed"}'::jsonb then
    raise exception 'El desembolso no se recuperó'; end if;
  begin
    perform public.expense_command(shop,branch,'pay',payload||'{"reference":"DISTINTA"}');
    raise exception 'Se reutilizó el identificador con otro contenido';
  exception when sqlstate 'NV003' then null; end;
  begin
    perform public.expense_command(shop,branch,'edit',input||jsonb_build_object('id',cash_expense,'revision',7));
    raise exception 'Se editó un gasto pagado';
  exception when sqlstate 'NV005' then null; end;
  perform set_config('request.jwt.claim.sub',cashier_id::text,true);
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',reserve_after,'{"mimetype":"image/png","size":19}');
    raise exception 'El gasto pagado aceptó un adjunto previamente reservado';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  for i in 1..2 loop
    d:=(public.expense_command(shop,branch,'create',input||jsonb_build_object('key',gen_random_uuid())||jsonb_build_object('amount',case when i=1 then '35' else '30' end))#>>'{}')::uuid;
    perform public.expense_command(shop,branch,'submit',jsonb_build_object('id',d,'revision',0));
    perform public.expense_command(shop,branch,'approve',jsonb_build_object('id',d,'revision',1));
    if i=1 then online_expense:=d; else small_expense:=d; end if;
  end loop;
  perform public.expense_command(shop,branch,'pay',jsonb_build_object('id',online_expense,'revision',2,'key',gen_random_uuid(),
    'shift',turn,'method','transfer','amount','35','reference','PAG-123'));
  payload:=jsonb_build_object('id',small_expense,'revision',2,'key',late_key,'shift',turn,'method','cash','amount','30');
  begin
    perform public.expense_command(shop,branch,'pay',payload);
    raise exception 'El desembolso excedió el efectivo disponible';
  exception when sqlstate 'NV005' then if sqlerrm not like 'El gasto supera%' then raise; end if; end;
  if public.resolve_cash_request(shop,'expense',late_key,true)->>'status'<>'rejected' then raise exception 'El cierre del intento falló'; end if;
  begin
    perform public.expense_command(shop,branch,'pay',payload);
    raise exception 'Se ejecutó un desembolso cerrado';
  exception when sqlstate 'NV003' then null; end;
  reset role;
  select nuvora_private.cash_expected(s) into initial_cash from public.cash_shifts s where s.id=turn;
  if initial_cash<>25 or exists(select from public.expense_disbursements where expense_id=small_expense) then
    raise exception 'El medio electrónico o el rechazo afectó el efectivo';
  end if;

  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  set local role authenticated;
  perform public.expense_command(shop,branch,'void',jsonb_build_object('id',small_expense,'revision',2,'key',gen_random_uuid(),'reason','No requerido'));
  begin
    perform public.expense_command(shop,branch,'pay',jsonb_build_object('id',historical_id,'revision',0,'key',gen_random_uuid(),
      'amount','13.24','method','cash','shift',turn));
    raise exception 'Se volvió a pagar un histórico sin revisar';
  exception when sqlstate 'NV005' then null; end;
  perform public.expense_command(shop,branch,'review_historical',jsonb_build_object('id',historical_id,'revision',0,
    'confirmed_unpaid',true,'reason','Verificado con el proveedor'));
  payload:=jsonb_build_object('id',cash_expense,'revision',7,'key',gen_random_uuid(),'shift',turn,
    'method','cash','amount','20','reason','Recuperación parcial');
  perform public.expense_command(shop,branch,'recover',payload);
  perform public.expense_command(shop,branch,'recover',payload);
  begin
    perform public.expense_command(shop,branch,'recover',payload||jsonb_build_object('revision',8,'key',gen_random_uuid(),'amount','56'));
    raise exception 'Se recuperó más del valor restante';
  exception when sqlstate 'NV005' then null; end;
  payload:=jsonb_build_object('id',online_expense,'revision',3,'key',gen_random_uuid(),'reason','El pago nunca se realizó','never_disbursed',true);
  perform public.expense_command(shop,branch,'correct',payload);
  perform public.expense_command(shop,branch,'correct',payload);
  r:=public.expense_read(shop,branch,'detail',jsonb_build_object('id',cash_expense));
  if jsonb_array_length(r->'files')<>1 or jsonb_array_length(r->'disbursements')<>2 or jsonb_array_length(r->'events')<7 then
    raise exception 'El detalle no conserva comprobantes, actorías y desembolsos: %',r; end if;
  recurrence:=(public.expense_command(shop,branch,'recurrence_save',jsonb_build_object('concept','Gasto mensual',
    'category_id',category,'amount','15','frequency','monthly','next_on',today))#>>'{}')::uuid;
  payload:=jsonb_build_object('id',recurrence,'revision',0,'occurrence_on',today);
  occurrence:=(public.expense_command(shop,branch,'recurrence_generate',payload)#>>'{}')::uuid;
  if public.expense_command(shop,branch,'recurrence_generate',payload) is distinct from to_jsonb(occurrence) then
    raise exception 'Se duplicó la ocurrencia mensual'; end if;
  perform public.expense_command(shop,branch,'recurrence_pause',jsonb_build_object('id',recurrence,'revision',1));
  perform public.expense_command(shop,null,'category_save',jsonb_build_object('id',category,'revision',0,'name','Servicios actualizados'));
  begin
    perform public.expense_command(shop,null,'category_save','{"name":"SERVICIOS ACTUALIZADOS"}');
    raise exception 'Se aceptó un nombre duplicado';
  exception when sqlstate 'NV005' then null; end;
  perform public.expense_command(shop,null,'category_toggle',jsonb_build_object('id',category,'revision',1));
  begin
    perform public.expense_command(shop,branch,'create',input||jsonb_build_object('key',gen_random_uuid()));
    raise exception 'Se usó una categoría desactivada';
  exception when sqlstate 'NV005' then null; end;
  r:=public.cash_movements_read(shop,branch,jsonb_build_object('summary_shift',turn));
  if (r#>>'{summary,expected}')::numeric<>45 or (r#>>'{summary,expense_cash}')::numeric<>75
    or (r#>>'{summary,expense_electronic}')::numeric<>35 or (r#>>'{summary,expense_recovery_cash}')::numeric<>20 then
    raise exception 'Los indicadores de Caja no conciliaron: %',r->'summary'; end if;
  r:=public.expense_read(shop,branch,'summary','{}');
  if (r#>>'{totals,0,paid}')::numeric<>75 or (r#>>'{totals,0,recovered}')::numeric<>20 then
    raise exception 'El resumen mezcló correcciones o estados: %',r; end if;
  reset role;
  set constraints reconcile_expense_movement immediate;
  if (select count(*) from public.expense_disbursements where laundry_id=shop)<>4
    or (select count(*) from public.cash_movements where laundry_id=shop and expense_disbursement_id is not null)<>4
    or (select count(*) from public.expenses where recurrence_id=recurrence and state='pending')<>1
    or (select x.category from public.expenses x where x.id=cash_expense)<>'Servicios'
    or (select count(*) from public.audit_log where laundry_id=shop and action='expense_activity' and cash_context->>'operation'='pay')<>2 then
    raise exception 'Los desembolsos o la categoría histórica no se conservaron'; end if;
end $$;
rollback;
