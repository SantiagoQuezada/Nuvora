create function nuvora_private.branch_access(shop uuid,branch uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists (
    select 1 from public.branches b
    join public.memberships m on m.laundry_id=b.laundry_id
    where b.laundry_id=shop and b.id=branch and m.user_id=(select auth.uid()) and m.active
      and (m.role='owner' or (b.active and exists (
        select 1 from public.membership_branches a
        where (a.laundry_id,a.user_id,a.branch_id)=(m.laundry_id,m.user_id,b.id)
      )))
  )
$$;

create function nuvora_private.staff_scope(shop uuid,member uuid,manage boolean)
returns boolean language sql stable security definer set search_path='' as $$
  select exists (
    select 1 from public.memberships actor
    join public.memberships target on target.laundry_id=actor.laundry_id
    where actor.laundry_id=shop and actor.user_id=(select auth.uid()) and actor.active and target.user_id=member
      and (actor.role='owner' or (actor.role='manager' and target.role in ('cashier','operator','courier')
        and exists (select 1 from public.membership_branches a
          where a.laundry_id=shop and a.user_id=member and nuvora_private.branch_access(shop,a.branch_id))
        and (not manage or not exists (select 1 from public.membership_branches a
          where a.laundry_id=shop and a.user_id=member and not nuvora_private.branch_access(shop,a.branch_id)))))
  )
$$;
revoke all on function nuvora_private.branch_access(uuid,uuid),nuvora_private.staff_scope(uuid,uuid,boolean) from public,anon,authenticated;
grant execute on function nuvora_private.branch_access(uuid,uuid),nuvora_private.staff_scope(uuid,uuid,boolean) to authenticated;

create function nuvora_private.active_role(p_laundry uuid) returns public.staff_role
language sql stable security definer set search_path='' as $$
  select m.role from public.memberships m
  where m.laundry_id=p_laundry and m.user_id=(select auth.uid()) and m.active
    and (m.role='owner' or exists(select 1 from public.membership_branches a
      join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
      where (a.laundry_id,a.user_id)=(m.laundry_id,m.user_id) and b.active))
$$;
revoke all on function nuvora_private.active_role(uuid) from public,anon,authenticated;
grant execute on function nuvora_private.active_role(uuid) to authenticated;
create or replace function public.my_role(p_laundry uuid) returns public.staff_role
language sql stable security invoker set search_path='' as $$
  select nuvora_private.active_role(p_laundry)
$$;
revoke all on function public.my_role(uuid) from public,anon;
grant execute on function public.my_role(uuid) to authenticated;

grant select on public.branches,public.membership_branches to authenticated;
grant insert(laundry_id,name,address,phone,hours),update(name,address,phone,hours,active) on public.branches to authenticated;
grant insert,delete on public.membership_branches to authenticated;
create policy branches_read on public.branches for select to authenticated using(nuvora_private.branch_access(laundry_id,id));
create policy branches_create on public.branches for insert to authenticated with check(public.my_role(laundry_id)='owner');
create policy branches_edit on public.branches for update to authenticated
  using(public.my_role(laundry_id)='owner') with check(public.my_role(laundry_id)='owner');
create policy assignments_read on public.membership_branches for select to authenticated using(
  nuvora_private.branch_access(laundry_id,branch_id) and (
    user_id=(select auth.uid()) or nuvora_private.staff_scope(laundry_id,user_id,false)
  ));
create policy assignments_create on public.membership_branches for insert to authenticated
  with check(public.my_role(laundry_id)='owner');
create policy assignments_remove on public.membership_branches for delete to authenticated
  using(public.my_role(laundry_id)='owner');
alter policy membership_read on public.memberships using(
  (user_id=(select auth.uid()) and active and public.my_role(laundry_id) is not null)
  or nuvora_private.staff_scope(laundry_id,user_id,false)
);

alter policy customers_read on public.customers using(public.my_role(laundry_id) in ('owner','manager','cashier','operator'));
alter policy services_read on public.services using(public.my_role(laundry_id) in ('owner','manager','cashier','operator'));
alter policy customers_create on public.customers with check(public.my_role(laundry_id) in ('owner','manager','cashier'));
alter policy customers_edit on public.customers using(not archived and public.my_role(laundry_id) in ('owner','manager','cashier'))
  with check(public.my_role(laundry_id) in ('owner','manager','cashier') and (not archived or public.my_role(laundry_id) in ('owner','manager')));
alter policy settings_read on public.store_settings using(public.my_role(laundry_id) is not null);
alter policy orders_read on public.orders using(nuvora_private.branch_access(laundry_id,branch_id) and public.my_role(laundry_id) in ('owner','manager','cashier','operator'));
alter policy orders_create on public.orders with check(nuvora_private.branch_access(laundry_id,branch_id)
  and public.my_role(laundry_id) in ('owner','manager','cashier')
  and exists(select 1 from public.customers c where (c.laundry_id,c.id)=(orders.laundry_id,orders.customer_id) and not c.archived));
alter policy orders_update on public.orders using(nuvora_private.branch_access(laundry_id,branch_id) and public.my_role(laundry_id) in ('owner','manager','cashier','operator'))
  with check(nuvora_private.branch_access(laundry_id,branch_id) and public.my_role(laundry_id) in ('owner','manager','cashier','operator'));
alter policy order_items_read on public.order_items using(exists(
  select 1 from public.orders o where (o.laundry_id,o.id)=(order_items.laundry_id,order_items.order_id)));
alter policy delivery_read on public.deliveries using(nuvora_private.branch_access(laundry_id,branch_id) and
  (public.my_role(laundry_id) in ('owner','manager') or (public.my_role(laundry_id)='courier' and courier_id=(select auth.uid()))));
alter policy delivery_create on public.deliveries with check(nuvora_private.branch_access(laundry_id,branch_id) and public.my_role(laundry_id) in ('owner','manager'));
alter policy delivery_update on public.deliveries using(nuvora_private.branch_access(laundry_id,branch_id) and
  (public.my_role(laundry_id) in ('owner','manager') or (public.my_role(laundry_id)='courier' and courier_id=(select auth.uid()))))
  with check(nuvora_private.branch_access(laundry_id,branch_id) and
  (public.my_role(laundry_id) in ('owner','manager') or (public.my_role(laundry_id)='courier' and courier_id=(select auth.uid()))));
alter policy expenses_read on public.expenses using(nuvora_private.branch_access(laundry_id,branch_id) and public.my_role(laundry_id) in ('owner','manager'));
alter policy expenses_create on public.expenses with check(nuvora_private.branch_access(laundry_id,branch_id) and public.my_role(laundry_id) in ('owner','manager') and created_by=(select auth.uid()));
alter policy expenses_delete on public.expenses using(nuvora_private.branch_access(laundry_id,branch_id) and public.my_role(laundry_id) in ('owner','manager'));
alter table nuvora_private.delivery_codes enable row level security;
alter table nuvora_private.delivery_audit enable row level security;

create function nuvora_private.guard_branch_operation() returns trigger
language plpgsql security definer set search_path='' as $$
declare actor_role public.staff_role:=public.my_role(new.laundry_id);
begin
  if not nuvora_private.branch_access(new.laundry_id,new.branch_id) then
    raise exception 'Sucursal no autorizada';
  end if;
  if tg_op='UPDATE' and (old.laundry_id,old.branch_id) is distinct from (new.laundry_id,new.branch_id) then
    raise exception 'La sucursal de la operación es permanente';
  end if;
  if tg_table_name='orders' then
    if tg_op='INSERT' or (new.paid_at,new.payment_method,new.revision) is distinct from (old.paid_at,old.payment_method,old.revision) then
      if actor_role not in ('owner','manager','cashier') then raise exception 'Operación no autorizada'; end if;
    elsif actor_role='operator' and new.status not in ('washing','ready') then
      raise exception 'El operador solo puede actualizar el proceso';
    elsif actor_role='cashier' and new.status not in ('completed',old.status) then
      raise exception 'Recepción solo puede marcar la entrega';
    end if;
  else
    if not exists(select 1 from public.orders o where (o.laundry_id,o.id,o.branch_id)=(new.laundry_id,new.order_id,new.branch_id)) then
      raise exception 'La entrega debe pertenecer a la sucursal de su orden';
    end if;
    if new.courier_id is not null and (tg_op='INSERT' or new.courier_id is distinct from old.courier_id)
      and not exists(select 1 from public.membership_branches a join public.memberships m using(laundry_id,user_id)
        where (a.laundry_id,a.branch_id,a.user_id)=(new.laundry_id,new.branch_id,new.courier_id) and m.active and m.role='courier') then
      raise exception 'Repartidor sin acceso a esta sucursal';
    end if;
  end if;
  return new;
end $$;
revoke all on function nuvora_private.guard_branch_operation() from public,anon,authenticated;
create trigger zz_order_branch_guard before insert or update on public.orders for each row execute function nuvora_private.guard_branch_operation();
create trigger zz_delivery_branch_guard before insert or update on public.deliveries for each row execute function nuvora_private.guard_branch_operation();

create function nuvora_private.protect_membership() returns trigger
language plpgsql set search_path='' as $$
begin
  if tg_op='DELETE' then raise exception 'Desactiva la cuenta en lugar de eliminarla'; end if;
  if ((old.role='owner' or old.user_id=(select auth.uid())) and (new.role,new.active) is distinct from (old.role,old.active))
    or (new.role='owner' and old.role<>'owner') then raise exception 'Rol o estado protegido'; end if;
  return new;
end $$;
revoke all on function nuvora_private.protect_membership() from public,anon,authenticated;
create trigger protected_memberships before update or delete on public.memberships for each row execute function nuvora_private.protect_membership();

-- Scope existing privileged entry points as well as direct table access.
create or replace function nuvora_private.record_payment(p_laundry uuid,p_order uuid,p_method text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.my_role(p_laundry) is null or public.my_role(p_laundry) not in ('owner','manager','cashier')
  then raise exception 'Permiso denegado'; end if;
  update public.orders set paid_at=now(),payment_method=p_method
    where laundry_id=p_laundry and id=p_order and nuvora_private.branch_access(laundry_id,branch_id) and paid_at is null and status <> 'cancelled';
  if not found then raise exception 'El pedido no admite un cobro'; end if;
end $$;

create or replace function nuvora_private.issue_delivery_code(p_laundry uuid,p_delivery uuid) returns text
language plpgsql security definer set search_path='' as $$
declare code text; salt uuid:=gen_random_uuid();
begin
  if public.my_role(p_laundry) is null or public.my_role(p_laundry) not in ('owner','manager') then
    raise exception 'Operación no autorizada';
  end if;
  perform 1 from public.deliveries where id=p_delivery and laundry_id=p_laundry and nuvora_private.branch_access(laundry_id,branch_id)
    and status in ('scheduled','in_transit') and courier_id is not null for update;
  if not found then raise exception 'La entrega debe estar activa y asignada'; end if;
  if exists (select 1 from nuvora_private.delivery_codes where delivery_id=p_delivery and expires_at>now()) then
    raise exception 'Ya existe un código activo. Espera su vencimiento';
  end if;
  code := lpad((('x'||left(replace(gen_random_uuid()::text,'-',''),8))::bit(32)::bigint % 100000000)::text,8,'0');
  insert into nuvora_private.delivery_codes(delivery_id,encoded,salt,expires_at)
    values(p_delivery,nuvora_private.delivery_digest(p_delivery,salt,code),salt,now()+interval '30 minutes')
  on conflict(delivery_id) do update set encoded=excluded.encoded,salt=excluded.salt,
    expires_at=excluded.expires_at,attempts=0,verified=false;
  insert into nuvora_private.delivery_audit(laundry_id,delivery_id,actor_id,action)
    values(p_laundry,p_delivery,auth.uid(),'code_created');
  return code;
end $$;

create or replace function nuvora_private.complete_delivery(p_laundry uuid,p_delivery uuid,p_code text) returns boolean
language plpgsql security definer set search_path='' as $$
declare token nuvora_private.delivery_codes%rowtype;
begin
  if p_code is null or p_code !~ '^[0-9]{8}$' or public.my_role(p_laundry) is distinct from 'courier' then return false; end if;
  perform 1 from public.deliveries where id=p_delivery and laundry_id=p_laundry and nuvora_private.branch_access(laundry_id,branch_id) and courier_id=auth.uid()
    and status='in_transit' for update;
  if not found then return false; end if;
  select * into token from nuvora_private.delivery_codes where delivery_id=p_delivery
    and expires_at>now() and attempts<5 and not verified for update;
  if not found then return false; end if;
  if token.encoded is distinct from nuvora_private.delivery_digest(p_delivery,token.salt,p_code) then
    update nuvora_private.delivery_codes set attempts=attempts+1 where delivery_id=p_delivery;
    insert into nuvora_private.delivery_audit(laundry_id,delivery_id,actor_id,action)
      values(p_laundry,p_delivery,auth.uid(),'confirmation_rejected');
    return false;
  end if;
  update nuvora_private.delivery_codes set verified=true where delivery_id=p_delivery;
  update public.deliveries set status='delivered' where id=p_delivery;
  delete from nuvora_private.delivery_codes where delivery_id=p_delivery;
  insert into nuvora_private.delivery_audit(laundry_id,delivery_id,actor_id,action)
    values(p_laundry,p_delivery,auth.uid(),'confirmed');
  return true;
end $$;

create or replace function nuvora_private.create_item_order(p_shop uuid,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  v_id uuid;
  v_line jsonb;
  v_items jsonb := '[]';
  v_service public.services%rowtype;
  v_quantity numeric;
  v_total numeric := 0;
begin
  if public.my_role(p_shop) is null or public.my_role(p_shop) not in ('owner','manager','cashier') then raise exception 'Permiso denegado'; end if;
  if p_due is null or p_due < now() or p_priority is null or p_priority not in ('normal','urgent') or coalesce(char_length(p_notes),0)>600
    or jsonb_typeof(p_lines) is distinct from 'array' then raise exception 'Datos de orden inválidos'; end if;
  if jsonb_array_length(p_lines) not between 1 and 30 then raise exception 'Selecciona de 1 a 30 líneas'; end if;
  perform 1 from public.customers where id=p_customer and laundry_id=p_shop and not archived for share;
  if not found then raise exception 'Cliente no disponible'; end if;
  for v_line in select * from jsonb_array_elements(p_lines) loop
    select * into v_service from public.services where id=(v_line->>'service_id')::uuid and laundry_id=p_shop and active for share;
    if not found then raise exception 'Servicio no disponible'; end if;
    if jsonb_typeof(v_line->'quantity') is distinct from 'number' then raise exception 'Cantidad inválida'; end if;
    v_quantity := (v_line->>'quantity')::numeric;
    if v_quantity not between 0.01 and 9999 or v_quantity<>round(v_quantity,2)
      or (v_service.unit<>'kg' and v_quantity<>trunc(v_quantity)) or coalesce(char_length(v_line->>'article'),0)>120 then
      raise exception 'Cantidad o artículo inválido';
    end if;
    v_items := v_items || jsonb_build_array(jsonb_build_object('service_id',v_service.id,'name',v_service.name,'unit',v_service.unit,
      'quantity',v_quantity,'price',v_service.price,'article',nullif(btrim(v_line->>'article'),'')));
    v_total := v_total + round(v_quantity*v_service.price,2);
  end loop;
  insert into public.orders(laundry_id,customer_id,service_id,quantity,due_at,priority,notes,items_total)
    values(p_shop,p_customer,(v_items->0->>'service_id')::uuid,(v_items->0->>'quantity')::numeric,p_due,p_priority,nullif(btrim(p_notes),''),v_total)
    returning id into v_id;
  insert into public.order_items(order_id,laundry_id,position,service_id,service_name,unit,quantity,unit_price,article)
    select v_id,p_shop,idx,(item->>'service_id')::uuid,item->>'name',item->>'unit',(item->>'quantity')::numeric,(item->>'price')::numeric,item->>'article'
    from jsonb_array_elements(v_items) with ordinality as x(item,idx);
  return v_id;
end $$;

create or replace function nuvora_private.edit_item_order(p_shop uuid,p_order uuid,p_revision integer,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare
  ticket public.orders%rowtype;
  service public.services%rowtype;
  original public.order_items%rowtype;
  line jsonb;
  snapshots jsonb:='[]';
  quantity_value numeric;
  amount numeric:=0;
begin
  if coalesce(public.my_role(p_shop)::text,'') not in ('owner','manager','cashier') then raise exception 'Permiso denegado'; end if;
  select * into strict ticket from public.orders where laundry_id=p_shop and id=p_order and nuvora_private.branch_access(laundry_id,branch_id) for update;
  if ticket.paid_at is not null or ticket.status in ('completed','cancelled') or ticket.revision is distinct from p_revision then raise exception 'Orden cerrada o modificada'; end if;
  if p_due is null or (p_due is distinct from ticket.due_at and p_due<now()) or p_priority is null or p_priority not in ('normal','urgent') or char_length(p_notes)>600
    or jsonb_typeof(p_lines) is distinct from 'array' then raise exception 'Datos inválidos'; end if;
  if jsonb_array_length(p_lines) not between 1 and 30 then raise exception 'Selecciona entre 1 y 30 servicios'; end if;
  perform 1 from public.customers where id=p_customer and laundry_id=p_shop and not archived for share;
  if not found then raise exception 'Cliente no disponible'; end if;
  if p_customer<>ticket.customer_id and exists(select 1 from public.deliveries where order_id=p_order and laundry_id=p_shop) then raise exception 'La orden tiene delivery asociado'; end if;
  for line in select * from jsonb_array_elements(p_lines) loop
    select * into strict service from public.services where id=(line->>'service_id')::uuid and laundry_id=p_shop for share;
    if line->>'original_position' is not null then
      select * into original from public.order_items where order_id=p_order and laundry_id=p_shop and position=(line->>'original_position')::int and service_id=service.id;
      if found then service.price:=original.unit_price;service.name:=original.service_name;service.unit:=original.unit;
      elsif ticket.items_total is null and service.id=ticket.service_id and line->>'original_position'='1' then service.price:=ticket.unit_price;service.name:=coalesce(ticket.service_name,service.name);
      else raise exception 'Línea original inválida'; end if;
    elsif not service.active then raise exception 'Servicio inactivo'; end if;
    if jsonb_typeof(line->'quantity') is distinct from 'number' then raise exception 'Cantidad inválida'; end if;
    quantity_value:=(line->>'quantity')::numeric;
    if quantity_value not between 0.01 and 9999 or quantity_value<>round(quantity_value,2) or
      (service.unit<>'kg' and quantity_value<>trunc(quantity_value)) or char_length(line->>'article')>120 then raise exception 'Cantidad o artículo inválido'; end if;
    amount:=amount+round(quantity_value*service.price,2);
    snapshots:=snapshots||jsonb_build_array(jsonb_build_object('service_id',service.id,'service_name',service.name,'unit',service.unit,'quantity',quantity_value,'unit_price',service.price,'article',nullif(btrim(line->>'article'),'')));
  end loop;
  delete from public.order_items where order_id=p_order and laundry_id=p_shop;
  insert into public.order_items(order_id,laundry_id,position,service_id,service_name,unit,quantity,unit_price,article)
    select p_order,p_shop,i,(v->>'service_id')::uuid,v->>'service_name',v->>'unit',(v->>'quantity')::numeric,(v->>'unit_price')::numeric,v->>'article' from jsonb_array_elements(snapshots) with ordinality as x(v,i);
  update public.orders set customer_id=p_customer,due_at=p_due,priority=p_priority,notes=nullif(btrim(p_notes),''),
    service_id=(snapshots->0->>'service_id')::uuid,service_name=snapshots->0->>'service_name',unit_price=(snapshots->0->>'unit_price')::numeric,
    quantity=(snapshots->0->>'quantity')::numeric,items_total=amount,revision=revision+1 where laundry_id=p_shop and id=p_order;
end $$;

create or replace function nuvora_private.team_directory(p_shop uuid) returns table(id uuid,name text,email text,role public.staff_role,active boolean,last_login timestamptz)
language sql stable security definer set search_path='' as $$
select m.user_id,coalesce(m.staff_name,nullif(u.raw_user_meta_data->>'display_name',''),split_part(u.email,'@',1)),u.email::text,m.role,m.active,u.last_sign_in_at
from public.memberships m join auth.users u on u.id=m.user_id where m.laundry_id=p_shop and nuvora_private.staff_scope(p_shop,m.user_id,false) order by m.role,m.user_id
$$;

create or replace function public.staff_profiles(p_shop uuid) returns table(id uuid,first_name text,last_name text,document_type text,document_no text,birth_date date)
language sql stable security definer set search_path='' as $$
 select s.user_id,s.first_name,s.last_name,s.document_type,s.document_no,s.birth_date from nuvora_private.staff_identity s
 where s.laundry_id=p_shop and nuvora_private.staff_scope(p_shop,s.user_id,false)
$$;

create or replace function public.edit_staff_profile(p_shop uuid,p_member uuid,p_details jsonb,p_role public.staff_role,p_active boolean)
returns void language plpgsql security definer set search_path='' as $$
declare old_role public.staff_role;
begin
 perform 1 from public.memberships where laundry_id=p_shop and user_id=auth.uid() and active for share;
 if not found or not nuvora_private.staff_scope(p_shop,p_member,true) or (public.my_role(p_shop)='manager' and p_role not in ('cashier','operator','courier')) then raise exception 'Permiso denegado'; end if;
 select role into strict old_role from public.memberships where laundry_id=p_shop and user_id=p_member for update;
 if (old_role='owner' and (p_role<>'owner' or not p_active)) or (old_role<>'owner' and p_role='owner') then raise exception 'Rol protegido'; end if;
 perform nuvora_private.write_staff_identity(p_shop,p_member,p_details);
 update public.memberships set role=p_role,active=p_active,staff_name=trim(p_details->>'first')||' '||trim(p_details->>'last') where laundry_id=p_shop and user_id=p_member;
end $$;
