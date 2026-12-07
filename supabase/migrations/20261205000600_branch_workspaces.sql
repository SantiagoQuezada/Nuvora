create function nuvora_private.create_branch_order(p_shop uuid,p_branch uuid,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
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
  if p_branch is not null and not exists(select 1 from public.branches where laundry_id=p_shop and id=p_branch and active and nuvora_private.branch_access(p_shop,p_branch)) then raise exception 'Sucursal no autorizada'; end if;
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
  insert into public.orders(laundry_id,branch_id,customer_id,service_id,quantity,due_at,priority,notes,items_total)
    values(p_shop,p_branch,p_customer,(v_items->0->>'service_id')::uuid,(v_items->0->>'quantity')::numeric,p_due,p_priority,nullif(btrim(p_notes),''),v_total)
    returning id into v_id;
  insert into public.order_items(order_id,laundry_id,position,service_id,service_name,unit,quantity,unit_price,article)
    select v_id,p_shop,idx,(item->>'service_id')::uuid,item->>'name',item->>'unit',(item->>'quantity')::numeric,(item->>'price')::numeric,item->>'article'
    from jsonb_array_elements(v_items) with ordinality as x(item,idx);
  return v_id;
end $$;

create function public.branch_daily_sales(p_laundry uuid,p_branch uuid,p_from date,p_to date,p_timezone text)
returns table(day date, sales numeric, payments bigint)
language sql stable security invoker set search_path = '' as $$
  select (paid_at at time zone p_timezone)::date,sum(total),count(*)
  from public.orders
  where laundry_id = p_laundry and (p_branch is null or branch_id=p_branch) and public.my_role(p_laundry) in ('owner','manager')
    and p_to - p_from between 0 and 366
    and paid_at >= (p_from::timestamp at time zone p_timezone)
    and paid_at < ((p_to+1)::timestamp at time zone p_timezone)
  group by 1 order by 1
$$;

create function public.branch_client_directory(p_shop uuid,p_branch uuid) returns table(
  id uuid,name text,phone text,email text,address text,document_no text,document_type text,
  district text,created_at timestamptz,orders_count bigint,spent numeric,last_order timestamptz
)
language sql stable security invoker set search_path='' as $$
select c.id,c.name,c.phone,c.email,c.address,c.document_no,c.document_type,c.district,c.created_at,
  count(o.id),coalesce(sum(o.total) filter(where o.paid_at is not null),0),max(o.created_at)
from public.customers c left join public.orders o on o.laundry_id=c.laundry_id and o.customer_id=c.id and o.branch_id=p_branch
where c.laundry_id=p_shop and not c.archived group by c.id
$$;

create or replace function nuvora_private.create_item_order(p_shop uuid,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns uuid language sql security invoker set search_path='' as $$
  select nuvora_private.create_branch_order(p_shop,null,p_customer,p_due,p_priority,p_notes,p_lines)
$$;
create function public.create_branch_order(p_shop uuid,p_branch uuid,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns uuid language sql security invoker set search_path='' as $$
  select nuvora_private.create_branch_order(p_shop,p_branch,p_customer,p_due,p_priority,p_notes,p_lines)
$$;
revoke all on function public.create_branch_order(uuid,uuid,uuid,timestamptz,text,text,jsonb),nuvora_private.create_branch_order(uuid,uuid,uuid,timestamptz,text,text,jsonb),public.branch_daily_sales(uuid,uuid,date,date,text),public.branch_client_directory(uuid,uuid) from public,anon,authenticated;
grant execute on function public.create_branch_order(uuid,uuid,uuid,timestamptz,text,text,jsonb),nuvora_private.create_branch_order(uuid,uuid,uuid,timestamptz,text,text,jsonb),public.branch_daily_sales(uuid,uuid,date,date,text),public.branch_client_directory(uuid,uuid) to authenticated;
grant insert(branch_id) on public.deliveries, public.expenses to authenticated;

create function nuvora_private.open_branch(p_shop uuid,p_name text,p_address text,p_phone text,p_hours text,p_manager uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare new_branch uuid;
begin
  if public.my_role(p_shop) is distinct from 'owner' then
    raise insufficient_privilege using message='Solo el propietario puede crear una sucursal';
  end if;
  if p_manager is not null and not exists(select 1 from public.memberships
    where laundry_id=p_shop and user_id=p_manager and role='manager' and active) then
    raise exception 'Selecciona un administrador activo de la empresa';
  end if;
  insert into public.branches(laundry_id,name,address,phone,hours)
    values(p_shop,btrim(p_name),nullif(btrim(p_address),''),nullif(btrim(p_phone),''),nullif(btrim(p_hours),''))
    returning id into new_branch;
  if p_manager is not null then
    insert into public.membership_branches(laundry_id,user_id,branch_id) values(p_shop,p_manager,new_branch);
  end if;
  return new_branch;
end $$;
create function public.open_branch(p_shop uuid,p_name text,p_address text,p_phone text,p_hours text,p_manager uuid)
returns uuid language sql security invoker set search_path='' as $$
  select nuvora_private.open_branch(p_shop,p_name,p_address,p_phone,p_hours,p_manager)
$$;
revoke all on function public.open_branch(uuid,text,text,text,text,uuid),nuvora_private.open_branch(uuid,text,text,text,text,uuid) from public,anon,authenticated;
grant execute on function public.open_branch(uuid,text,text,text,text,uuid),nuvora_private.open_branch(uuid,text,text,text,text,uuid) to authenticated;
alter table public.branches add constraint branch_contact_limits check (
  char_length(address)<=300 and char_length(phone)<=40 and char_length(hours)<=160
);
alter policy expenses_create on public.expenses with check(
  nuvora_private.branch_access(laundry_id,branch_id) and public.my_role(laundry_id) in ('owner','manager')
  and created_by=(select auth.uid()) and exists(select 1 from public.branches b where b.laundry_id=expenses.laundry_id and b.id=expenses.branch_id and b.active)
);

create function nuvora_private.has_multiple_branches(shop uuid) returns boolean
language sql stable security definer set search_path='' as $$
  select public.my_role(shop) is not null and
    (select count(*) from public.branches where laundry_id=shop and active)>1
$$;
create function public.has_multiple_branches(shop uuid) returns boolean
language sql stable security invoker set search_path='' as $$ select nuvora_private.has_multiple_branches(shop) $$;
revoke all on function public.has_multiple_branches(uuid),nuvora_private.has_multiple_branches(uuid) from public,anon,authenticated;
grant execute on function public.has_multiple_branches(uuid),nuvora_private.has_multiple_branches(uuid) to authenticated;
