alter table public.billing_events add column context jsonb;

create function nuvora_private.assert_invoice_terms(shop uuid, condition text, due date)
returns void language plpgsql stable set search_path='' as $$
begin
  if condition is null or condition not in ('cash','credit') then
    raise exception 'Selecciona una condición de pago válida';
  end if;
  if condition='credit' then
    if public.my_role(shop) not in ('owner','manager') then
      raise insufficient_privilege using message='Solo el propietario o gerente puede autorizar crédito';
    end if;
    if due is null or due<(now() at time zone 'America/Santo_Domingo')::date then
      raise exception 'El vencimiento del crédito debe ser hoy o posterior';
    end if;
  elsif due is not null then
    raise exception 'Las facturas de contado no requieren fecha de vencimiento';
  end if;
end $$;

-- Callers lock the order before this function. Discarded drafts have never
-- consumed a document number, so only the draft snapshot is retired.
create function nuvora_private.discard_invoice_draft(p_order uuid,p_invoice uuid,p_reason text)
returns void language plpgsql set search_path='' as $$
declare draft public.invoices;
begin
  select * into draft from public.invoices where order_id=p_order and id=p_invoice for update;
  if not found or draft.status<>'draft' then raise exception 'Solo se puede descartar un borrador'; end if;
  if exists(select from public.payment_allocations where invoice_id=draft.id)
    or exists(select from public.payments where order_id=p_order and status='confirmed') then
    raise exception 'Resuelve los anticipos antes de descartar el borrador';
  end if;
  insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor,context)
    values(draft.laundry_id,draft.branch_id,draft.id,'invoice_draft_discarded',auth.uid(),
      jsonb_build_object('order',p_order,'revision',draft.revision,'total',draft.total,'currency',draft.currency,'reason',p_reason));
  delete from public.invoice_item_taxes where invoice_item_id in (select id from public.invoice_items where invoice_id=draft.id);
  delete from public.invoice_discounts where invoice_id=draft.id;
  delete from public.invoice_items where invoice_id=draft.id;
  delete from public.invoices where id=draft.id;
end $$;
revoke all on function nuvora_private.assert_invoice_terms(uuid,text,date),nuvora_private.discard_invoice_draft(uuid,uuid,text)
  from public,anon,authenticated;

create function nuvora_private.change_invoice_draft(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  ord public.orders;
  condition text:=coalesce(payload->>'condition','cash');
  due date:=(payload->>'due')::date;
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command='draft' then
    perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
  end if;
  select * into ord from public.orders
    where id=(payload->>'order')::uuid and laundry_id=shop and branch_id=$2 for update;
  if not found then raise exception 'Orden no disponible'; end if;
  if command='draft_discard' then
    perform nuvora_private.discard_invoice_draft(ord.id,(payload->>'invoice')::uuid,'Descarte explícito');
    return 'true'::jsonb;
  end if;
  perform nuvora_private.assert_invoice_terms(shop,condition,due);
  return nuvora_private.bill_operations(shop,branch,'draft',payload||jsonb_build_object('condition',condition));
end $$;
revoke all on function nuvora_private.change_invoice_draft(uuid,uuid,text,jsonb) from public,anon,authenticated;

create or replace function nuvora_private.edit_item_order(p_shop uuid,p_order uuid,p_revision integer,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare
  ticket public.orders%rowtype;
  draft_id uuid;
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
  if exists(select from public.invoices where order_id=p_order and status='issued')
    or exists(select from public.payments where order_id=p_order and status='confirmed') then
    raise exception 'La orden tiene movimientos financieros';
  end if;
  select id into draft_id from public.invoices where order_id=p_order and status='draft';
  if draft_id is not null then
    perform nuvora_private.discard_invoice_draft(p_order,draft_id,'Edición de la orden');
  end if;
  delete from public.order_items where order_id=p_order and laundry_id=p_shop;
  insert into public.order_items(order_id,laundry_id,position,service_id,service_name,unit,quantity,unit_price,article)
    select p_order,p_shop,i,(v->>'service_id')::uuid,v->>'service_name',v->>'unit',(v->>'quantity')::numeric,(v->>'unit_price')::numeric,v->>'article' from jsonb_array_elements(snapshots) with ordinality as x(v,i);
  update public.orders set customer_id=p_customer,due_at=p_due,priority=p_priority,notes=nullif(btrim(p_notes),''),
    service_id=(snapshots->0->>'service_id')::uuid,service_name=snapshots->0->>'service_name',unit_price=(snapshots->0->>'unit_price')::numeric,
    quantity=(snapshots->0->>'quantity')::numeric,items_total=amount,revision=revision+1 where laundry_id=p_shop and id=p_order;
end $$;

create or replace function nuvora_private.review_billing_draft(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  ord public.orders;
  inv public.invoices;
  item uuid := (payload->>'line')::uuid;
  actor uuid;
  quote jsonb;
  review_token text;
  discount_kind text := payload->>'kind';
  discount_value numeric;
begin
  perform nuvora_private.billing_scope(shop,branch);
  perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
  actor:=nuvora_private.billing_actor(shop,branch,command='draft_discount');
  select * into ord from public.orders
  where id=(payload->>'order')::uuid and laundry_id=shop and branch_id=$2 for update;
  if not found then raise exception 'Orden no disponible'; end if;
  select * into inv from public.invoices where id=(payload->>'invoice')::uuid and order_id=ord.id for update;
  if not found then raise exception 'Factura no disponible'; end if;
  if command='issue' and inv.status='issued' then return to_jsonb(inv.invoice_number); end if;
  if inv.status<>'draft' or ord.revision<>inv.revision or ord.status='cancelled' or ord.paid_at is not null then
    raise exception 'El borrador necesita revisión';
  end if;

  if command='draft_update_terms' then
    perform nuvora_private.assert_invoice_terms(shop,payload->>'condition',(payload->>'due')::date);
    update public.invoices set payment_condition=payload->>'condition',due_at=(payload->>'due')::date where id=inv.id;
    insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor)
      values(shop,$2,inv.id,'draft_terms_changed',actor);
  elsif command='issue' then
    perform nuvora_private.assert_invoice_terms(shop,inv.payment_condition,inv.due_at);
  end if;

  if command='draft_discount' then
    if item is not null and not exists(select from public.invoice_items where invoice_id=inv.id and id=item) then
      raise exception 'Concepto no disponible';
    end if;
    if discount_kind='remove' then
      delete from public.invoice_discounts where invoice_id=inv.id and invoice_item_id is not distinct from item;
    else
      if discount_kind is null or discount_kind not in ('fixed','percent')
        or coalesce(length(trim(payload->>'reason')),0) not between 3 and 500 then
        raise exception 'Selecciona el tipo de descuento y escribe el motivo';
      end if;
      discount_value:=nuvora_private.billing_money(payload->>'value');
      insert into public.invoice_discounts(invoice_id,invoice_item_id,kind,value,applied_amount,reason,authorized_by)
      values(inv.id,item,discount_kind,discount_value,0,trim(payload->>'reason'),actor)
      on conflict(invoice_id,invoice_item_id) do update
      set kind=excluded.kind,value=excluded.value,reason=excluded.reason,authorized_by=excluded.authorized_by;
    end if;
    insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor)
    values(shop,$2,inv.id,'draft_discount_changed',actor);
  end if;

  perform nuvora_private.reprice_draft(inv.id);
  select jsonb_build_object('order',ord.id,'revision',ord.revision,'currency',i.currency,
    'condition',i.payment_condition,'due',i.due_at,
    'advances',coalesce((select sum(nuvora_private.net_payment(p)) from public.payments p
      where p.order_id=ord.id and p.status='confirmed' and p.currency=i.currency),0),
    'subtotal',i.subtotal,'discount',i.discount_total,'tax',i.tax_total,'total',i.total,
    'lines',(select jsonb_agg(jsonb_build_object('id',l.id,'name',l.description_snapshot,'discount',l.discount_amount,
      'tax',l.tax_amount,'taxRate',t.tax_rate_snapshot,'taxCode',t.tax_code_snapshot,'included',t.included,'total',l.total)
      order by l.position) from public.invoice_items l left join public.invoice_item_taxes t on t.invoice_item_id=l.id where l.invoice_id=i.id),
    'discounts',(select coalesce(jsonb_agg(jsonb_build_object('line',d.invoice_item_id,'kind',d.kind,'value',d.value) order by d.id),'[]')
      from public.invoice_discounts d where d.invoice_id=i.id))
  into quote from public.invoices i where i.id=inv.id;
  review_token:=md5(inv.id::text||quote::text);
  if command='issue' then
    if payload->>'review' is distinct from review_token then raise exception 'Los importes cambiaron. Revisa la factura antes de emitir.'; end if;
    return to_jsonb(nuvora_private.issue_invoice(shop,ord.id,inv.id));
  end if;
  return quote||jsonb_build_object('review',review_token);
end $$;
create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language sql security definer set search_path='' as $$
  select case
    when command='collect' then nuvora_private.collect_reviewed_order(shop,branch,payload)
    when command in ('tax_access','tax_services','tax_save') then nuvora_private.configure_service_tax(shop,branch,command,payload)
    when command in ('draft','draft_discard') then nuvora_private.change_invoice_draft(shop,branch,command,payload)
    when command in ('draft_review','draft_discount','draft_update_terms','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line','refund_item','void_payment')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end
$$;
