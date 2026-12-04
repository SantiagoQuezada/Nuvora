alter table public.customers add column document_type text not null default 'cedula'
  check(document_type in ('cedula','passport'));
drop index public.customers_document_unique;
create unique index customers_document_unique on public.customers(laundry_id,document_type,document_no)
  where document_no is not null and not archived;
grant insert(document_type), update(document_type) on public.customers to authenticated;
drop function public.client_directory(uuid);
create function public.client_directory(p_shop uuid) returns table(
  id uuid,name text,phone text,email text,address text,document_no text,document_type text,
  district text,created_at timestamptz,orders_count bigint,spent numeric,last_order timestamptz
)
language sql stable security invoker set search_path='' as $$
select c.id,c.name,c.phone,c.email,c.address,c.document_no,c.document_type,c.district,c.created_at,
  count(o.id),coalesce(sum(o.total) filter(where o.paid_at is not null),0),max(o.created_at)
from public.customers c left join public.orders o on o.laundry_id=c.laundry_id and o.customer_id=c.id
where c.laundry_id=p_shop and not c.archived group by c.id
$$;
revoke all on function public.client_directory(uuid) from public,anon;
grant execute on function public.client_directory(uuid) to authenticated;

alter table public.services drop constraint services_unit_check;
alter table public.services add constraint services_unit_check check(unit in ('kg','pieza','par','carga'));
alter table public.services add column category text not null default 'Básico'
  check(category in ('Básico','Especializado','Hogar','Tratamientos','Extras'));
grant insert(category) on public.services to authenticated;

alter table public.orders add column priority text not null default 'normal' check(priority in ('normal','urgent')),
  add column notes text check(char_length(notes)<=600),
  add column items_total numeric(16,2) check(items_total>=0);
alter table public.orders alter column total set expression as (coalesce(items_total,round(quantity*unit_price,2)));

create table public.order_items (
  order_id uuid not null, laundry_id uuid not null, position smallint not null,
  service_id uuid not null, service_name text not null, unit text not null,
  quantity numeric(8,2) not null check(quantity>0),
  unit_price numeric(12,2) not null check(unit_price>=0),
  article text check(char_length(article)<=120),
  primary key(order_id,position),
  foreign key(laundry_id,order_id) references public.orders(laundry_id,id),
  foreign key(laundry_id,service_id) references public.services(laundry_id,id)
);
alter table public.order_items enable row level security;
revoke all on public.order_items from public,anon,authenticated;
grant select on public.order_items to authenticated;
create policy order_items_read on public.order_items for select to authenticated
  using (public.my_role(laundry_id) in ('owner','manager','operator'));

create function nuvora_private.create_item_order(p_shop uuid,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  v_id uuid;
  v_line jsonb;
  v_items jsonb := '[]';
  v_service public.services%rowtype;
  v_quantity numeric;
  v_total numeric := 0;
begin
  if public.my_role(p_shop) is null or public.my_role(p_shop) not in ('owner','manager','operator') then raise exception 'Permiso denegado'; end if;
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

create function public.create_item_order(p_shop uuid,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns uuid language sql security invoker set search_path='' as $$
select nuvora_private.create_item_order(p_shop,p_customer,p_due,p_priority,p_notes,p_lines)
$$;
revoke all on function public.create_item_order(uuid,uuid,timestamptz,text,text,jsonb), nuvora_private.create_item_order(uuid,uuid,timestamptz,text,text,jsonb) from public,anon;
grant execute on function public.create_item_order(uuid,uuid,timestamptz,text,text,jsonb), nuvora_private.create_item_order(uuid,uuid,timestamptz,text,text,jsonb) to authenticated;
