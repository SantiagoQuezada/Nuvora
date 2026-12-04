alter table public.orders add column revision integer not null default 0;

create function nuvora_private.edit_item_order(p_shop uuid,p_order uuid,p_revision integer,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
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
  if coalesce(public.my_role(p_shop)::text,'') not in ('owner','manager','operator') then raise exception 'Permiso denegado'; end if;
  select * into strict ticket from public.orders where laundry_id=p_shop and id=p_order for update;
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
create function public.edit_item_order(p_shop uuid,p_order uuid,p_revision integer,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns void language sql security invoker set search_path='' as $$ select nuvora_private.edit_item_order(p_shop,p_order,p_revision,p_customer,p_due,p_priority,p_notes,p_lines) $$;

create function public.record_reviewed_payment(p_laundry uuid,p_order uuid,p_method text,p_revision integer)
returns void language plpgsql security invoker set search_path='' as $$
begin
  perform 1 from public.orders where laundry_id=p_laundry and id=p_order and revision=p_revision for update;
  if not found then raise exception 'Revisa la orden actualizada'; end if;
  perform public.record_payment(p_laundry,p_order,p_method);
end $$;
revoke all on function nuvora_private.edit_item_order(uuid,uuid,integer,uuid,timestamptz,text,text,jsonb),public.edit_item_order(uuid,uuid,integer,uuid,timestamptz,text,text,jsonb),public.record_reviewed_payment(uuid,uuid,text,integer) from public,anon;
grant execute on function nuvora_private.edit_item_order(uuid,uuid,integer,uuid,timestamptz,text,text,jsonb),public.edit_item_order(uuid,uuid,integer,uuid,timestamptz,text,text,jsonb),public.record_reviewed_payment(uuid,uuid,text,integer) to authenticated;

