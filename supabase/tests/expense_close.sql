begin;
grant insert,update,delete on storage.objects to authenticated;
create unique index test_expense_storage_object on storage.objects(bucket_id,name);
do $$
declare proprietor uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
  shop uuid; branch uuid; other_branch uuid; category uuid; other_category uuid; e uuid; duplicate uuid; corrected uuid;
  key uuid:=gen_random_uuid(); pay_key uuid:=gen_random_uuid(); late uuid:=gen_random_uuid();
  today date:=(now() at time zone 'America/Santo_Domingo')::date;
  input jsonb; payload jsonb; audit jsonb; expense_doc jsonb; proof text; stale text; late_file text;
  box uuid; turn uuid; recurrence uuid; occurrence uuid; event_count int; file_input jsonb;
begin
  insert into auth.users(id,email) values(proprietor,'expense-close-proprietor@example.invalid'),
    (manager_id,'expense-close-manager@example.invalid'),(outsider,'expense-close-outsider@example.invalid');
  perform set_config('request.jwt.claim.sub',proprietor::text,true);
  shop:=public.create_laundry('Cierre de gastos','DOP');
  select id into strict branch from public.branches b where b.laundry_id=shop and b.is_main;
  insert into public.branches(laundry_id,name) values(shop,'Otra sucursal de cierre') returning id into other_branch;
  select id into strict category from public.expense_categories x where x.laundry_id=shop and x.legacy_code='otros';
  select id into strict other_category from public.expense_categories x where x.laundry_id=shop and x.legacy_code='servicios';
  insert into public.memberships(laundry_id,user_id,role) values(shop,manager_id,'manager');
  insert into public.membership_branches values(shop,manager_id,branch) on conflict do nothing;
  insert into nuvora_private.billing_enabled values(shop);
  box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja de cierre','branch',branch));
  turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund',250));
  input:=jsonb_build_object('key',key,'category_id',category,'concept','Agua del local','amount','75',
    'provider','Proveedor inicial','spent_on',today-2,'due_on',today+4,'reference','FAC-PREVIA');

  set local role authenticated;
  e:=(public.expense_command(shop,branch,'create',input)#>>'{}')::uuid;
  if public.expense_command(shop,branch,'create',input||'{"concept":" Agua del local ","amount":"75.00"}') is distinct from to_jsonb(e)
    or public.resolve_cash_request(shop,'expense',key,false) is distinct from '{"status":"confirmed"}'::jsonb then
    raise exception 'El reintento de registro no conservó la solicitud'; end if;
  begin
    perform public.expense_command(shop,other_branch,'create',input);
    raise exception 'La solicitud se reutilizó en otra sucursal';
  exception when sqlstate 'NV003' then null; end;
  begin
    perform public.expense_command(shop,branch,'create',input||'{"amount":"76.00"}');
    raise exception 'La solicitud aceptó un importe distinto';
  exception when sqlstate 'NV003' then null; end;
  if public.resolve_cash_request(shop,'expense',late,true)->>'status'<>'rejected' then raise exception 'No se cerró el pendiente'; end if;
  begin
    perform public.expense_command(shop,branch,'create',input||jsonb_build_object('key',late));
    raise exception 'El registro tardío creó un gasto';
  exception when sqlstate 'NV003' then null; end;
  duplicate:=(public.expense_command(shop,branch,'create',input||jsonb_build_object('key',gen_random_uuid()))#>>'{}')::uuid;
  if duplicate=e then raise exception 'Se mezclaron dos gastos legítimamente iguales'; end if;
  corrected:=(public.expense_command(shop,branch,'create',input||jsonb_build_object('key',gen_random_uuid(),'amount','20.00'))#>>'{}')::uuid;
  perform public.expense_command(shop,branch,'edit',input||jsonb_build_object('id',e,'revision',0,'amount','80',
    'category_id',other_category,'concept','Agua y mantenimiento','provider','Proveedor nuevo','spent_on',today-1,
    'due_on',today+5,'reference','FAC-NUEVA'));
  expense_doc:=public.expense_read(shop,branch,'detail',jsonb_build_object('id',e));
  select x->'details' into audit from jsonb_array_elements(expense_doc->'events') x where x#>>'{details,operation}'='edit';
  if (audit#>>'{before,amount}')::numeric is distinct from 75::numeric or (audit#>>'{after,amount}')::numeric is distinct from 80::numeric
    or audit#>>'{before,provider}' is distinct from 'Proveedor inicial' or audit#>>'{after,provider}' is distinct from 'Proveedor nuevo'
    or audit#>>'{before,category_id}' is distinct from category::text or audit#>>'{after,category_id}' is distinct from other_category::text
    or audit#>>'{before,concept}' is distinct from 'Agua del local' or audit#>>'{after,concept}' is distinct from 'Agua y mantenimiento'
    or audit#>>'{before,reference}' is distinct from 'FAC-PREVIA' or audit#>>'{after,reference}' is distinct from 'FAC-NUEVA'
    or (audit#>>'{before,spent_on}')::date is distinct from today-2 or (audit#>>'{after,spent_on}')::date is distinct from today-1
    or (audit#>>'{before,due_on}')::date is distinct from today+4 or (audit#>>'{after,due_on}')::date is distinct from today+5 then
    raise exception 'La edición perdió valores anteriores o posteriores: %',audit; end if;
  perform public.expense_command(shop,null,'category_save',jsonb_build_object('id',other_category,'revision',0,
    'name','Servicios renombrados','description','Descripción actualizada'));
  perform public.expense_command(shop,null,'category_toggle',jsonb_build_object('id',other_category,'revision',1));
  reset role;
  select a.cash_context into audit from public.audit_log a where a.entity_id=other_category and a.cash_context->>'operation'='category_save';
  if audit#>>'{before,name}' is distinct from 'Servicios' or audit#>>'{after,name}' is distinct from 'Servicios renombrados'
    or audit#>>'{after,description}' is distinct from 'Descripción actualizada'
    or (select x.category from public.expenses x where x.id=e) is distinct from 'Servicios' then
    raise exception 'La categoría perdió su auditoría o alteró el histórico'; end if;
  select a.cash_context into audit from public.audit_log a where a.entity_id=other_category and a.cash_context->>'operation'='category_toggle';
  if audit#>>'{before,active}' is distinct from 'true' or audit#>>'{after,active}' is distinct from 'false' then
    raise exception 'No se auditó el cambio de estado'; end if;
  select count(*) into event_count from public.audit_log a where a.entity_id=e and a.cash_context->>'operation'='create';
  if event_count<>1 then raise exception 'El reintento duplicó la auditoría de creación'; end if;

  set local role authenticated;
  file_input:=jsonb_build_object('id',duplicate,'mime','application/pdf','name','prueba.pdf','size',26,'fingerprint',repeat('a',64));
  proof:=public.expense_command(shop,branch,'attachment',file_input)#>>'{}';
  if public.expense_command(shop,branch,'attachment',file_input) is distinct from to_jsonb(proof)
    or public.expense_evidence_status(proof,'application/pdf',26,repeat('a',64))<>'reserved'
    or public.expense_evidence_status(proof,'application/pdf',26,repeat('b',64))<>'unavailable' then
    raise exception 'El reintento no recuperó la reserva original con el mismo contenido';
  end if;
  stale:=public.expense_command(shop,branch,'attachment',jsonb_build_object('id',duplicate,'mime','application/pdf','name','vencido.pdf','size',26))#>>'{}';
  late_file:=public.expense_command(shop,branch,'attachment',jsonb_build_object('id',duplicate,'mime','image/png','name','tardio.png','size',29))#>>'{}';
  if not public.may_upload_expense_evidence(proof,'application/pdf',26) then
    raise exception 'El actor de la reserva no puede enviar sus comprobantes'; end if;
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',proof,'{"mimetype":"application/pdf","size":26}');
    raise exception 'La carga directa omitió la validación de la función Edge';
  exception when insufficient_privilege then null; end;
  set local role service_role;
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',proof,'{"mimetype":"application/pdf"}');
    set constraints storage.expense_evidence_metadata_required immediate;
    raise exception 'Storage dejó confirmar un comprobante sin tamaño';
  exception when insufficient_privilege then null; end;
  insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',proof,'{"mimetype":"application/pdf","size":26}');
  begin
    update storage.objects set version='replacement' where name=proof;
    raise exception 'Storage permitió sustituir el contenido confirmado';
  exception when insufficient_privilege then null; end;
  set local role authenticated;
  if public.expense_evidence_status(proof,'application/pdf',26,repeat('a',64))<>'uploaded' then
    raise exception 'La carga confirmada no se pudo recuperar'; end if;
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',proof,'{"mimetype":"application/pdf","size":26}')
      on conflict(bucket_id,name) do update set metadata=excluded.metadata;
    raise exception 'Se sobrescribió un comprobante mediante upsert';
  exception when insufficient_privilege then null; end;
  update storage.objects set metadata='{"mimetype":"image/png","size":26}' where name=proof;
  if found then raise exception 'Se modificó un comprobante confirmado'; end if;
  delete from storage.objects where name=proof;
  if found then raise exception 'Se eliminó un comprobante confirmado'; end if;
  reset role;
  update public.expense_attachments set created_at=now()-interval '31 minutes' where path=stale;
  set local role authenticated;
  if public.may_upload_expense_evidence(stale,'application/pdf',26) then raise exception 'La reserva vencida sigue activa'; end if;
  set local role service_role;
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',stale,'{"mimetype":"application/pdf","size":26}');
    raise exception 'La reserva vencida permitió almacenar un documento';
  exception when insufficient_privilege then null; end;
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',late_file,'{"mimetype":"text/html","size":29}');
    raise exception 'Storage aceptó un MIME distinto a la reserva';
  exception when insufficient_privilege then null; end;
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',late_file,'{"mimetype":"image/png","size":10485761}');
    raise exception 'Storage aceptó un objeto por encima del límite';
  exception when insufficient_privilege then null; end;
  set local role authenticated;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  if exists(select from storage.objects where name=proof)
    or public.may_upload_expense_evidence(late_file,'image/png',29)
    or public.resolve_cash_request(shop,'expense',key,false) is distinct from '{"status":"unknown"}'::jsonb then
    raise exception 'Un tercero obtuvo el comprobante o su solicitud'; end if;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  perform public.expense_command(shop,branch,'submit',jsonb_build_object('id',duplicate,'revision',0));
  perform public.expense_command(shop,branch,'approve',jsonb_build_object('id',duplicate,'revision',1));
  reset role;
  -- Modela la etapa final del servicio de Storage, incluso con RLS omitido.
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',late_file,'{"mimetype":"image/png","size":29}');
    raise exception 'La carga finalizó después de aprobar';
  exception when insufficient_privilege then null; end;
  set local role authenticated;
  payload:=jsonb_build_object('id',duplicate,'revision',2,'key',pay_key,'amount','75','method','cash','shift',turn);
  perform public.expense_command(shop,branch,'pay',payload);
  perform public.expense_command(shop,branch,'submit',jsonb_build_object('id',corrected,'revision',0));
  perform public.expense_command(shop,branch,'approve',jsonb_build_object('id',corrected,'revision',1));
  reset role;
  begin
    insert into storage.objects(bucket_id,name,metadata) values('expense-evidence',late_file,'{"mimetype":"image/png","size":29}');
    raise exception 'La carga finalizó después de pagar';
  exception when insufficient_privilege then null; end;
  delete from public.membership_branches where (laundry_id,branch_id,user_id)=(shop,branch,manager_id);
  set local role authenticated;
  if public.resolve_cash_request(shop,'expense',pay_key,true) is distinct from '{"status":"confirmed"}'::jsonb then
    raise exception 'No se pudo recuperar el pago propio al revocar la sucursal'; end if;
  if exists(select from storage.objects where name=proof) then raise exception 'La revocación no retiró el acceso al comprobante'; end if;
  perform set_config('request.jwt.claim.sub',proprietor::text,true);
  perform public.expense_command(shop,branch,'recover',jsonb_build_object('id',duplicate,'revision',3,'key',gen_random_uuid(),
    'method','cash','shift',turn,'amount','25','reason','Recuperación parcial en la sede'));
  perform public.expense_command(shop,branch,'pay',jsonb_build_object('id',corrected,'revision',2,'key',gen_random_uuid(),
    'method','cash','shift',turn,'amount','20'));
  perform public.expense_command(shop,branch,'correct',jsonb_build_object('id',corrected,'revision',3,'key',gen_random_uuid(),
    'reason','El desembolso nunca ocurrió','never_disbursed',true));
  begin
    perform public.cash_command(shop,'finish',turn,'{"reason":"Solicita finalizar provisionalmente"}');
    raise exception 'El turno con desembolsos se pudo finalizar provisionalmente';
  exception when raise_exception then if sqlerrm<>'El turno contiene movimientos y requiere un cierre financiero' then raise; end if; end;
  reset role;
  if (select count(*) from public.cash_movements m
    join public.expense_disbursements d on d.id=m.expense_disbursement_id where d.laundry_id=shop and
    ((d.kind='payment' and m.authorized_by=manager_id) or
      (d.kind in ('recovery','correction') and m.authorized_by=proprietor and d.actor=proprietor))
    and (m.amount,m.method_code,m.shift_id)=(d.amount,d.method_code,d.shift_id))<>4
    or (select count(*) from public.audit_log a where a.laundry_id=shop and a.cash_context->>'operation' in ('recover','correct')
      and a.cash_context->>'original_approver'=manager_id::text and a.cash_context->>'authorized_by'=proprietor::text
      and a.actor_id=proprietor)<>2 then
    raise exception 'La auditoría atribuyó una corrección al aprobador original o el libro no concilió'; end if;
  set constraints reconcile_expense_movement immediate;

  insert into public.expense_recurrences(laundry_id,branch_id,category_id,concept,currency,amount,frequency,anchor_on,next_on,created_by)
  values(shop,branch,category,'Mensual de fin de mes','DOP',20,'monthly','2024-01-31','2024-01-31',proprietor) returning id into recurrence;
  set local role authenticated;
  payload:=jsonb_build_object('id',recurrence,'revision',0,'occurrence_on','2024-01-31');
  occurrence:=(public.expense_command(shop,branch,'recurrence_generate',payload)#>>'{}')::uuid;
  if public.expense_command(shop,branch,'recurrence_generate',payload) is distinct from to_jsonb(occurrence) then
    raise exception 'La recurrencia de fin de mes se duplicó'; end if;
  perform public.expense_command(shop,branch,'recurrence_generate',jsonb_build_object('id',recurrence,'revision',1,'occurrence_on','2024-02-29'));
  reset role;
  if (select r.next_on from public.expense_recurrences r where r.id=recurrence) is distinct from date '2024-03-31'
    or (select count(*) from public.expenses x where x.recurrence_id=recurrence and x.state='pending')<>2 then
    raise exception 'La frecuencia mensual perdió el día de cierre del mes'; end if;
end $$;
rollback;
