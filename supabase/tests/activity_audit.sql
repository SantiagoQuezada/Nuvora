begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); staff_id uuid:=gen_random_uuid();
  shop uuid; principal uuid; secondary uuid; customer uuid; service uuid;
  local_order uuid; other_order uuid; totals record;
begin
  insert into auth.users(id) values(owner_id),(manager_id),(staff_id);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  set local role authenticated;
  shop:=public.create_laundry('Prueba de auditoría','DOP');
  -- Modela una lavandería anterior a la integración de Caja.
  reset role;
  delete from nuvora_private.cash_ledger_enabled where laundry_id=shop;
  set local role authenticated;
  select id into strict principal from public.branches where laundry_id=shop and is_main;
  perform public.assign_staff(shop,manager_id,'manager');
  perform public.assign_staff(shop,staff_id,'operator');
  secondary:=public.open_branch(shop,'Otra sucursal',null,null,null,null);
  customer:=public.customer_change(shop,null,null,null,'create','{"name":"Cliente de prueba","document_type":"cedula"}',false);
  service:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado','price','20',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='kg')));
  local_order:=public.create_branch_order(shop,principal,customer,now()+interval '1 day','normal','Texto privado',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  other_order:=public.create_branch_order(shop,secondary,customer,now()+interval '1 day','normal','',
    jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  perform public.record_payment(shop,local_order,'cash');
  if not public.begin_staff_recovery(shop,staff_id) then raise exception 'Recuperación no registrada'; end if;
  if not exists(select 1 from public.audit_log where entity_id=local_order and actor_id=owner_id and action='payment_recorded')
     or not exists(select 1 from public.audit_log where entity_id=staff_id and action='recovery_requested') then
    raise exception 'Faltan eventos de auditoría';
  end if;
  if exists(select 1 from public.audit_log where laundry_id=shop and to_jsonb(audit_log)::text like '%Texto privado%') then raise exception 'Se copiaron notas privadas'; end if;
  if has_table_privilege('authenticated','public.audit_log','insert,update,delete') then raise exception 'Auditoría modificable'; end if;
  if has_table_privilege('anon','public.audit_log','select') then raise exception 'Auditoría pública'; end if;
  select * into totals from public.staff_activity_totals(shop,owner_id,principal);
  if totals.orders_handled<>1 then raise exception 'La métrica cuenta la misma orden varias veces'; end if;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  if exists(select 1 from public.audit_log where entity_id=other_order)
    or not exists(select 1 from public.audit_log where entity_id=local_order) then raise exception 'Alcance de auditoría incorrecto'; end if;
  perform set_config('request.jwt.claim.sub',staff_id::text,true);
  if exists(select 1 from public.audit_log where entity_id=local_order) then raise exception 'El operador puede leer actividad ajena'; end if;
end $$;
rollback;
