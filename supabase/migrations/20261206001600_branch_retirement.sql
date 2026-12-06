-- Keep branch activity when a never-used branch is removed.
alter table public.audit_log drop constraint audit_log_action_check;
alter table public.audit_log add constraint audit_log_action_check check (action in (
  'order_created','order_edited','order_status','order_cancelled','payment_recorded',
  'delivery_scheduled','delivery_updated','delivery_completed','expense_created','expense_removed',
  'branch_created','branch_edited','branch_enabled','branch_disabled','branch_deleted',
  'staff_created','staff_edited','staff_enabled','staff_disabled',
  'access_granted','access_removed','recovery_requested','initial_password_changed'
));
revoke update(active) on public.branches from authenticated;

create function nuvora_private.manage_branch_retirement(p_shop uuid,p_branch uuid,p_action text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  selected public.branches;
  assigned boolean;
  pending boolean;
  history boolean;
begin
  if public.my_role(p_shop) is distinct from 'owner' then
    raise insufficient_privilege using message='Solo el propietario puede administrar el cierre de sucursales';
  end if;
  if p_action is null or p_action not in ('inspect','delete','archive','restore') then
    raise exception 'Acción de sucursal inválida';
  end if;

  if p_action='inspect' then
    select * into selected from public.branches where laundry_id=p_shop and id=p_branch;
  else
    select * into selected from public.branches where laundry_id=p_shop and id=p_branch for update;
  end if;
  if selected.id is null then raise exception 'La sucursal ya no está disponible'; end if;
  if selected.is_main then raise exception 'La sucursal principal no se puede eliminar ni archivar'; end if;

  if p_action='restore' then
    update public.branches set active=true where id=p_branch and active=false;
    return jsonb_build_object('action','restore');
  end if;
  assigned:=exists(select from public.membership_branches where laundry_id=p_shop and branch_id=p_branch);
  pending:=exists(select from public.orders where laundry_id=p_shop and branch_id=p_branch and status in ('received','washing','ready'))
    or exists(select from public.deliveries where laundry_id=p_shop and branch_id=p_branch and status in ('scheduled','in_transit'));
  history:=exists(select from public.orders where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.deliveries where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.expenses where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.payments where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.billing_events where laundry_id=p_shop and branch_id=p_branch)
    or exists(select from public.audit_log where laundry_id=p_shop and branch_id=p_branch
      and action not in ('branch_created','branch_edited','branch_enabled','branch_disabled','access_granted','access_removed'));

  if p_action='inspect' then
    return jsonb_build_object('history',history,'assigned',assigned,'pending',pending);
  end if;
  if p_action='archive' then
    if pending then raise exception 'Completa las órdenes y entregas pendientes antes de archivar la sucursal'; end if;
    update public.branches set active=false where id=p_branch and active=true;
    return jsonb_build_object('action','archive');
  end if;

  if assigned then raise exception 'Reasigna el personal antes de eliminar la sucursal'; end if;
  if history then raise exception 'La sucursal tiene historial. Puedes archivarla'; end if;
  begin
    update public.audit_log set branch_id=null where laundry_id=p_shop and branch_id=p_branch;
    delete from public.branches where laundry_id=p_shop and id=p_branch;
    perform nuvora_private.append_audit(p_shop,null,auth.uid(),'branch_deleted',p_branch);
  exception when foreign_key_violation then
    raise exception 'La sucursal conserva registros asociados. Puedes archivarla';
  end;
  return jsonb_build_object('action','delete');
end $$;

create function public.manage_branch_retirement(p_shop uuid,p_branch uuid,p_action text)
returns jsonb language sql security invoker set search_path='' as $$
  select nuvora_private.manage_branch_retirement(p_shop,p_branch,p_action)
$$;
revoke all on function public.manage_branch_retirement(uuid,uuid,text),nuvora_private.manage_branch_retirement(uuid,uuid,text)
  from public,anon,authenticated;
grant execute on function public.manage_branch_retirement(uuid,uuid,text),nuvora_private.manage_branch_retirement(uuid,uuid,text)
  to authenticated;

-- The owner may read archived branches. Serialize new records with branch retirement.
create function nuvora_private.reject_new_archived_branch_record() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  perform 1 from public.branches
  where laundry_id=new.laundry_id and id=new.branch_id and active for share;
  if not found then raise exception 'Selecciona una sucursal activa'; end if;
  return new;
end $$;
revoke all on function nuvora_private.reject_new_archived_branch_record() from public,anon,authenticated;
create trigger zz_active_branch_order before insert on public.orders
  for each row execute function nuvora_private.reject_new_archived_branch_record();
create trigger zz_active_branch_delivery before insert on public.deliveries
  for each row execute function nuvora_private.reject_new_archived_branch_record();
create trigger zz_active_branch_expense before insert on public.expenses
  for each row execute function nuvora_private.reject_new_archived_branch_record();
