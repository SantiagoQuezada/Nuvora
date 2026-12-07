create table public.audit_log (
  id bigint generated always as identity primary key,
  laundry_id uuid not null references public.laundries,
  branch_id uuid,
  actor_id uuid,
  action text not null check (action in (
    'order_created','order_edited','order_status','order_cancelled','payment_recorded',
    'delivery_scheduled','delivery_updated','delivery_completed','expense_created','expense_removed',
    'branch_created','branch_edited','branch_enabled','branch_disabled',
    'staff_created','staff_edited','staff_enabled','staff_disabled',
    'access_granted','access_removed','recovery_requested','initial_password_changed'
  )),
  entity_id uuid not null,
  occurred_at timestamptz not null default clock_timestamp(),
  foreign key(laundry_id,branch_id) references public.branches(laundry_id,id)
);
alter table public.audit_log enable row level security;
revoke all on public.audit_log from public,anon,authenticated;
grant select on public.audit_log to authenticated;
create index audit_recent_actor_idx on public.audit_log(laundry_id,actor_id,occurred_at desc,id desc);
create index audit_recent_entity_idx on public.audit_log(laundry_id,entity_id,occurred_at desc,id desc);
create index audit_recent_branch_idx on public.audit_log(laundry_id,branch_id,occurred_at desc,id desc);
create policy audit_read on public.audit_log for select to authenticated using(
  public.my_role(laundry_id)='owner'
  or (branch_id is not null and nuvora_private.branch_access(laundry_id,branch_id)
    and (public.my_role(laundry_id)='manager' or actor_id=(select auth.uid())))
);

create function nuvora_private.append_audit(shop uuid,branch uuid,actor uuid,event text,entity uuid)
returns void language sql security definer set search_path='' as $$
  insert into public.audit_log(laundry_id,branch_id,actor_id,action,entity_id)
    values(shop,branch,actor,event,entity)
$$;
revoke all on function nuvora_private.append_audit(uuid,uuid,uuid,text,uuid) from public,anon,authenticated;

create function nuvora_private.audit_operation() returns trigger
language plpgsql security definer set search_path='' as $$
declare event text;
begin
  if tg_table_name='expenses' then
    if tg_op='DELETE' then
      perform nuvora_private.append_audit(old.laundry_id,old.branch_id,auth.uid(),'expense_removed',old.id);
    else
      perform nuvora_private.append_audit(new.laundry_id,new.branch_id,auth.uid(),'expense_created',new.id);
    end if;
    return null;
  end if;
  if tg_table_name='orders' then
    if tg_op='INSERT' then event:='order_created';
    elsif old.paid_at is null and new.paid_at is not null then event:='payment_recorded';
    elsif new.status is distinct from old.status then event:=case when new.status='cancelled' then 'order_cancelled' else 'order_status' end;
    elsif new.revision is distinct from old.revision then event:='order_edited'; end if;
  else
    if tg_op='INSERT' then event:='delivery_scheduled';
    elsif old.status is distinct from new.status and new.status='delivered' then event:='delivery_completed';
    elsif (new.status,new.scheduled_at,new.courier_id) is distinct from (old.status,old.scheduled_at,old.courier_id) then event:='delivery_updated'; end if;
  end if;
  if event is not null then perform nuvora_private.append_audit(new.laundry_id,new.branch_id,auth.uid(),event,new.id); end if;
  return null;
end $$;
revoke all on function nuvora_private.audit_operation() from public,anon,authenticated;
create trigger audit_orders after insert or update on public.orders for each row execute function nuvora_private.audit_operation();
create trigger audit_deliveries after insert or update on public.deliveries for each row execute function nuvora_private.audit_operation();
create trigger audit_expenses after insert or delete on public.expenses for each row execute function nuvora_private.audit_operation();

create function nuvora_private.audit_branch() returns trigger
language plpgsql security definer set search_path='' as $$
declare event text;
begin
  if tg_op='INSERT' then event:='branch_created';
  elsif old.active is distinct from new.active then event:=case when new.active then 'branch_enabled' else 'branch_disabled' end;
  elsif (new.name,new.address,new.phone,new.hours) is distinct from (old.name,old.address,old.phone,old.hours) then event:='branch_edited'; end if;
  if event is not null then perform nuvora_private.append_audit(new.laundry_id,new.id,auth.uid(),event,new.id); end if;
  return null;
end $$;
revoke all on function nuvora_private.audit_branch() from public,anon,authenticated;
create trigger audit_branches after insert or update on public.branches for each row execute function nuvora_private.audit_branch();

create function nuvora_private.audit_staff_access() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if auth.uid() is null then return null; end if;
  if tg_op='INSERT' then
    perform nuvora_private.append_audit(new.laundry_id,new.branch_id,auth.uid(),'access_granted',new.user_id);
  else
    perform nuvora_private.append_audit(old.laundry_id,old.branch_id,auth.uid(),'access_removed',old.user_id);
  end if;
  return null;
end $$;
revoke all on function nuvora_private.audit_staff_access() from public,anon,authenticated;
create trigger audit_assignments after insert or delete on public.membership_branches for each row execute function nuvora_private.audit_staff_access();

create function nuvora_private.audit_member() returns trigger
language plpgsql security definer set search_path='' as $$
declare event text; seat uuid;
begin
  if auth.uid() is null then return null; end if;
  if tg_op='INSERT' then event:='staff_created';
  elsif old.active is distinct from new.active then event:=case when new.active then 'staff_enabled' else 'staff_disabled' end;
  elsif (new.role,new.staff_name) is distinct from (old.role,old.staff_name) then event:='staff_edited'; end if;
  if event is null then return null; end if;
  for seat in select branch_id from public.membership_branches where laundry_id=new.laundry_id and user_id=new.user_id loop
    perform nuvora_private.append_audit(new.laundry_id,seat,auth.uid(),event,new.user_id);
  end loop;
  if not found then perform nuvora_private.append_audit(new.laundry_id,null,auth.uid(),event,new.user_id); end if;
  return null;
end $$;
revoke all on function nuvora_private.audit_member() from public,anon,authenticated;
create trigger zz_audit_member after insert or update on public.memberships for each row execute function nuvora_private.audit_member();

create function nuvora_private.audit_identity_update() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if (new.document_type,new.document_no,new.birth_date) is distinct from (old.document_type,old.document_no,old.birth_date) then
    insert into public.audit_log(laundry_id,branch_id,actor_id,action,entity_id)
      select new.laundry_id,a.branch_id,auth.uid(),'staff_edited',new.user_id from (values (1)) seed(id)
      left join public.membership_branches a on (a.laundry_id,a.user_id)=(new.laundry_id,new.user_id);
  end if;
  return null;
end $$;
revoke all on function nuvora_private.audit_identity_update() from public,anon,authenticated;
create trigger audit_identity_updates after update on nuvora_private.staff_identity for each row execute function nuvora_private.audit_identity_update();

create function nuvora_private.audit_initial_password() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  insert into public.audit_log(laundry_id,branch_id,actor_id,action,entity_id)
    select m.laundry_id,a.branch_id,new.id,'initial_password_changed',new.id
    from public.memberships m left join public.membership_branches a using(laundry_id,user_id) where m.user_id=new.id;
  return null;
end $$;
revoke all on function nuvora_private.audit_initial_password() from public,anon,authenticated;
create trigger audit_initial_password after update of raw_app_meta_data on auth.users for each row
when (old.raw_app_meta_data->>'nuvora_password_change'='true' and new.raw_app_meta_data->>'nuvora_password_change'='false'
  and old.encrypted_password is distinct from new.encrypted_password)
execute function nuvora_private.audit_initial_password();

create function nuvora_private.begin_staff_recovery(shop uuid,member uuid) returns boolean
language plpgsql security definer set search_path='' as $$
begin
  if not nuvora_private.may_recover_staff(shop,member) then return false; end if;
  insert into public.audit_log(laundry_id,branch_id,actor_id,action,entity_id)
    select shop,a.branch_id,auth.uid(),'recovery_requested',member from (values (1)) seed(id)
    left join public.membership_branches a on a.laundry_id=shop and a.user_id=member;
  return true;
end $$;
create function public.begin_staff_recovery(shop uuid,member uuid) returns boolean
language sql security invoker set search_path='' as $$ select nuvora_private.begin_staff_recovery(shop,member) $$;
revoke all on function nuvora_private.begin_staff_recovery(uuid,uuid),public.begin_staff_recovery(uuid,uuid) from public,anon,authenticated;
grant execute on function nuvora_private.begin_staff_recovery(uuid,uuid),public.begin_staff_recovery(uuid,uuid) to authenticated;

create function public.staff_activity_totals(shop uuid,member uuid,branch uuid)
returns table(orders_handled bigint,deliveries_completed bigint) language sql stable security invoker set search_path='' as $$
  select count(distinct entity_id) filter(where action in ('order_created','order_edited','order_status','order_cancelled','payment_recorded')),
    count(distinct entity_id) filter(where action='delivery_completed')
  from public.audit_log where laundry_id=shop and actor_id=member and (branch is null or branch_id=branch)
$$;
revoke all on function public.staff_activity_totals(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.staff_activity_totals(uuid,uuid,uuid) to authenticated;

create or replace function nuvora_private.attach_new_staff() returns trigger
language plpgsql security definer set search_path='' as $$
declare draft nuvora_private.staff_intake%rowtype; seats uuid[];
begin
  delete from nuvora_private.staff_intake where id=(new.raw_app_meta_data->>'nuvora_intake')::uuid and email=lower(new.email) and expires_at>now() returning * into strict draft;
  select array_agg(value::uuid) into seats from jsonb_array_elements_text(draft.details->'branches');
  perform 1 from public.memberships where laundry_id=draft.shop and user_id=draft.actor for share;
  perform 1 from public.branches where laundry_id=draft.shop and id=any(seats) order by id for share;
  if nuvora_private.may_enroll_staff(draft.shop,draft.actor,draft.role,seats) is distinct from true then raise exception 'Permiso denegado'; end if;
  insert into public.memberships(laundry_id,user_id,staff_name,role,active)
    values(draft.shop,new.id,trim(draft.details->>'first')||' '||trim(draft.details->>'last'),draft.role,draft.active);
  delete from public.membership_branches where laundry_id=draft.shop and user_id=new.id and not (branch_id=any(seats));
  insert into public.membership_branches(laundry_id,user_id,branch_id)
    select draft.shop,new.id,seat from unnest(seats) as x(seat) on conflict do nothing;
  perform nuvora_private.write_staff_identity(draft.shop,new.id,draft.details);
  if auth.uid() is null then
    insert into public.audit_log(laundry_id,branch_id,actor_id,action,entity_id)
      select draft.shop,seat,draft.actor,'staff_created',new.id from unnest(seats) as x(seat);
  end if;
  return new;
end $$;
