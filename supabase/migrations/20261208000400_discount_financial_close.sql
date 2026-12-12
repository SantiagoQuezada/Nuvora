-- New lines keep the category and assigned list at pricing time, including a known null assignment.
-- Older lines use the current service category. A historical tariff list proves the assignment at
-- pricing time; otherwise use the current assignment as an explicit fallback, without backfilling.
create function nuvora_private.catalog_discount_line_context(inv public.invoices, scope jsonb)
returns table(id uuid,line_position integer,gross_amount numeric, commercial_context jsonb)
language sql stable set search_path='' as $$
  select i.id,i.position,i.gross_amount,
    jsonb_build_object('service_id',i.service_id,'category_id',resolved.category_id,
      'category_source',case when o.commercial_price ? 'category_id' then 'order' else 'current_fallback' end,
      'assigned_list_id',resolved.assigned_list_id,'assignment_source',case
        when o.commercial_price ? 'assigned_list_id' then 'order'
        when o.commercial_price->>'list_id' is not null then 'historical_tariff'
        else 'current_fallback' end,
      'tariff_list_id',o.commercial_price->>'list_id','rate_id',o.commercial_price->>'rate_id',
      'price_source',o.commercial_price->>'source','unit_price',i.unit_price)
  from public.invoice_items i
  left join public.services s on s.laundry_id=i.laundry_id and s.id=i.service_id
  left join public.order_items o on o.order_id=i.order_id and o.position=i.order_position and o.laundry_id=i.laundry_id
  left join public.catalog_customer_lists c on c.laundry_id=inv.laundry_id and c.customer_id=inv.customer_id
  cross join lateral (select
    case when o.commercial_price ? 'category_id' then o.commercial_price->>'category_id' else s.category_id::text end as category_id,
    case when o.commercial_price ? 'assigned_list_id' then o.commercial_price->>'assigned_list_id'
      else coalesce(o.commercial_price->>'list_id',c.list_id::text) end as assigned_list_id
  ) resolved
  where i.invoice_id=inv.id and
    (scope->'branches'='[]'::jsonb or (scope->'branches') ? inv.branch_id::text) and
    (scope->'customers'='[]'::jsonb or (scope->'customers') ? inv.customer_id::text) and
    (scope->'services'='[]'::jsonb or (scope->'services') ? i.service_id::text) and
    (scope->'categories'='[]'::jsonb or (scope->'categories') ? resolved.category_id) and
    (scope->'lists'='[]'::jsonb or (scope->'lists') ? resolved.assigned_list_id)
$$;

revoke all on function nuvora_private.catalog_discount_line_context(public.invoices,jsonb) from public,anon,authenticated;

create or replace function nuvora_private.catalog_discount_lines(inv public.invoices, scope jsonb)
returns table(id uuid,line_position integer,gross_amount numeric)
language sql stable set search_path='' as $$
  select l.id,l.line_position,l.gross_amount from nuvora_private.catalog_discount_line_context(inv,scope) l
$$;

create or replace function nuvora_private.apply_catalog_discounts(inv public.invoices, discounts jsonb) returns jsonb
language plpgsql set search_path='' as $$
declare
  rule record;
  line record;
  context jsonb;
  signature text;
  selected_scope jsonb;
  matched_lines jsonb;
  matched_scope jsonb;
  allocation_by_line jsonb;
  eligible uuid[];
  gross numeric;
  available numeric;
  amount numeric;
  allocated numeric;
  running numeric;
  portion numeric;
  snapshots jsonb:='[]';
  rule_state text;
  approved boolean;
  incompatible boolean;
  asof date:=(clock_timestamp() at time zone 'America/Santo_Domingo')::date;
begin
  if not exists(select 1 from public.invoice_catalog_discounts where invoice_id=inv.id) then
    if inv.configured_discounts is not null then update public.invoices set configured_discounts=null where id=inv.id; end if;
    return discounts;
  end if;
  select jsonb_build_object('invoice',inv.id,'revision',inv.revision,'terms',jsonb_build_array(inv.payment_condition,inv.due_at),
    'advances',(select jsonb_agg(jsonb_build_array(p.id,p.status,nuvora_private.net_payment(p)) order by p.id)
      from public.payments p where p.order_id=inv.order_id and p.currency=inv.currency),
    'tax',(select jsonb_agg(jsonb_build_array(i.id,r.classification,r.included,to_jsonb(t)) order by i.position)
      from public.invoice_items i left join public.service_tax_rules r using(laundry_id,service_id)
      left join public.taxes t on t.id=r.tax_id where i.invoice_id=inv.id),
    'manual',(select jsonb_agg(jsonb_build_array(m.id,m.kind,m.value,m.reason,m.applied_amount,m.authorized_by) order by m.id)
      from public.invoice_discounts m where m.invoice_id=inv.id),
    'rules',jsonb_agg(jsonb_build_array(d.id,d.revision) order by d.id)),
    bool_or(not d.stackable) and (count(*)>1 or exists(select 1 from public.invoice_discounts where invoice_id=inv.id))
  into context,incompatible
  from public.invoice_catalog_discounts x join public.catalog_discounts d on d.laundry_id=x.laundry_id and d.id=x.discount_id
  where x.invoice_id=inv.id;
  for rule in
    select d.*,x.applied_by,x.authorized_by,x.authorized_at,x.approval_signature
    from public.invoice_catalog_discounts x join public.catalog_discounts d on d.laundry_id=x.laundry_id and d.id=x.discount_id
    where x.invoice_id=inv.id order by d.code,d.id
  loop
    selected_scope:=nuvora_private.discount_scope(inv.laundry_id,rule.id);
    select array_agg(i.id order by i.line_position),sum(i.gross_amount),sum(i.gross_amount-(discounts->>i.id::text)::numeric),
      coalesce(jsonb_agg(i.commercial_context||jsonb_build_object('invoice_line_id',i.id,'position',i.line_position,
        'gross',i.gross_amount,'base_before_discount',i.gross_amount-(discounts->>i.id::text)::numeric) order by i.line_position),'[]')
      into eligible,gross,available,matched_lines from nuvora_private.catalog_discount_line_context(inv,selected_scope) i;
    signature:=md5(jsonb_build_array(context,matched_lines,inv.currency,rule.id)::text);
    -- Only store the IDs that matched this invoice. The versioned catalog audit retains the full rule.
    select jsonb_build_object(
      'branches',case when eligible is not null and selected_scope->'branches'<>'[]' then jsonb_build_array(inv.branch_id) else '[]'::jsonb end,
      'customers',case when eligible is not null and selected_scope->'customers'<>'[]' then jsonb_build_array(inv.customer_id) else '[]'::jsonb end,
      'services',case when selected_scope->'services'='[]' then '[]'::jsonb else coalesce(jsonb_agg(distinct m->>'service_id'),'[]') end,
      'categories',case when selected_scope->'categories'='[]' then '[]'::jsonb else coalesce(jsonb_agg(distinct m->>'category_id'),'[]') end,
      'lists',case when selected_scope->'lists'='[]' then '[]'::jsonb else coalesce(jsonb_agg(distinct m->>'assigned_list_id'),'[]') end)
      into matched_scope from jsonb_array_elements(matched_lines) m;
    allocation_by_line:='{}'::jsonb;
    approved:=rule.approval_signature is not distinct from signature and exists(
      select 1 from public.memberships m where m.laundry_id=inv.laundry_id and m.user_id=rule.authorized_by and m.active
        and nuvora_private.account_ready(m.user_id) and (m.role='owner' or (m.role='manager' and exists(
          select 1 from public.membership_branches a join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
          where (a.laundry_id,a.user_id,a.branch_id)=(m.laundry_id,m.user_id,inv.branch_id) and b.active
        )))
    ) and not exists(select 1 from public.audit_log a where a.laundry_id=inv.laundry_id
      and a.occurred_at>rule.authorized_at and (
        (a.entity_id=rule.authorized_by and (a.action='staff_disabled' or (a.action='access_removed' and a.branch_id=inv.branch_id)))
        or (a.entity_id=inv.branch_id and a.action='branch_disabled')
      ));
    rule_state:=case when incompatible then 'incompatible'
      when not rule.active or asof<rule.starts_on or asof>rule.ends_on
        or gross is null or gross<rule.minimum_amount then 'ineligible'
      when rule.needs_approval and not approved then 'pending'
      else 'applied' end;
    amount:=0;
    if rule_state='applied' then
      amount:=least(available,case when rule.kind='fixed' then rule.value else round(available*rule.value/100,2) end,
        coalesce(rule.maximum_amount,available));
      if amount>0 then
        running:=0;
        allocated:=0;
        for line in select i.id,i.gross_amount-(discounts->>i.id::text)::numeric as balance from public.invoice_items i
          where i.invoice_id=inv.id and i.id=any(eligible) order by i.position loop
          running:=running+line.balance;
          portion:=round(amount*running/available,2)-allocated;
          allocated:=allocated+portion;
          allocation_by_line:=jsonb_set(allocation_by_line,array[line.id::text],to_jsonb(portion));
          discounts:=jsonb_set(discounts,array[line.id::text],to_jsonb((discounts->>line.id::text)::numeric+portion));
        end loop;
      end if;
    end if;
    update public.invoice_catalog_discounts set current_signature=signature,
      authorized_by=case when approved then authorized_by end,
      authorized_at=case when approved then authorized_at end,
      approval_signature=case when approved then approval_signature end
    where invoice_id=inv.id and discount_id=rule.id;
    select coalesce(jsonb_agg(m||jsonb_build_object('amount',coalesce((allocation_by_line->>(m->>'invoice_line_id'))::numeric,0))
      order by (m->>'position')::int),'[]') into matched_lines from jsonb_array_elements(matched_lines) m;
    snapshots:=snapshots||jsonb_build_array(jsonb_build_object(
      'id',rule.id,'code',rule.code,'name',rule.name,'kind',rule.kind,'value',rule.value,'amount',amount,
      'currency',inv.currency,'state',rule_state,'revision',rule.revision,'eligible_line_ids',eligible,
      'scope',(select jsonb_object_agg(key,value<>'[]'::jsonb) from jsonb_each(selected_scope)),
      'restrictions',matched_scope,'lines',matched_lines,
      'maximum',rule.maximum_amount,'minimum',rule.minimum_amount,'starts_on',rule.starts_on,'ends_on',rule.ends_on,
      'needs_approval',rule.needs_approval,'stackable',rule.stackable,'applied_by',rule.applied_by,
      'authorized_by',case when approved then rule.authorized_by end,'authorized_at',case when approved then rule.authorized_at end));
  end loop;
  update public.invoices set configured_discounts=snapshots where id=inv.id;
  return discounts;
end $$;

create or replace function nuvora_private.eligible_catalog_discounts(inv public.invoices) returns jsonb
language sql stable set search_path='' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',d.id,'code',d.code,'name',d.name,'kind',d.kind,'value',d.value,
    'needs_approval',d.needs_approval) order by d.name,d.code),'[]')
  from public.catalog_discounts d
  cross join lateral (
    select sum(i.gross_amount) gross from nuvora_private.catalog_discount_lines(inv,nuvora_private.discount_scope(inv.laundry_id,d.id)) i
  ) eligible
  where d.laundry_id=inv.laundry_id and d.active and eligible.gross is not null and eligible.gross>=d.minimum_amount
    and (d.starts_on is null or d.starts_on<=(clock_timestamp() at time zone 'America/Santo_Domingo')::date)
    and (d.ends_on is null or d.ends_on>=(clock_timestamp() at time zone 'America/Santo_Domingo')::date)
    and not exists(select 1 from public.invoice_catalog_discounts a where a.invoice_id=inv.id and a.discount_id=d.id)
    and (d.stackable or (
      not exists(select 1 from public.invoice_catalog_discounts a where a.invoice_id=inv.id) and
      not exists(select 1 from public.invoice_discounts m where m.invoice_id=inv.id)))
    and not exists(select 1 from public.invoice_catalog_discounts a join public.catalog_discounts selected
      on selected.laundry_id=a.laundry_id and selected.id=a.discount_id where a.invoice_id=inv.id and not selected.stackable)
$$;

create or replace function nuvora_private.checked_catalog_price(shop uuid, branch uuid, customer uuid, service public.services, line jsonb)
returns jsonb language plpgsql set search_path='' as $$
declare
  effective jsonb:=nuvora_private.catalog_price(shop,branch,customer,service.id,statement_timestamp());
begin
  if effective is null then raise exception 'Servicio no disponible en la sucursal'; end if;
  if line ?| array['price','unit_price','total'] then raise exception 'El servidor determina el precio de cada servicio'; end if;
  -- Older integrations can still use an unchanged base price during rollout.
  if (line ? 'quote_key' or effective->>'source'<>'base' or exists(
    select 1 from public.catalog_price_history h
    where h.laundry_id=shop and h.service_id=service.id and h.after_context->>'source'='base'
  )) and (line->>'quote_key') is distinct from
    nuvora_private.catalog_quote_key(service.id,effective,service.unit,service.quantity_precision) then
    raise exception using errcode='P4090',message='Actualizar cotización';
  end if;
  return effective||jsonb_build_object('category_id',service.category_id,'assigned_list_id',
    (select c.list_id from public.catalog_customer_lists c where c.laundry_id=shop and c.customer_id=customer));
end $$;

create or replace function nuvora_private.create_branch_order(p_shop uuid,p_branch uuid,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  v_id uuid;
  v_line jsonb;
  v_items jsonb := '[]';
  v_service public.services%rowtype;
  v_quantity numeric;
  v_total numeric := 0;
  effective jsonb;
begin
  if public.my_role(p_shop) is null or public.my_role(p_shop) not in ('owner','manager','cashier') then raise exception 'Permiso denegado'; end if;
  perform pg_advisory_xact_lock_shared(hashtextextended('commercial_catalog:'||p_shop::text,0));
  if p_branch is null then
    select id into p_branch from public.branches where laundry_id=p_shop and is_main and active;
  end if;
  perform 1 from public.branches where laundry_id=p_shop and id=p_branch and active and nuvora_private.branch_access(p_shop,p_branch) for share;
  if not found then raise exception 'Sucursal no autorizada'; end if;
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
    if v_quantity not between 0.01 and 9999 or v_quantity<>round(v_quantity,v_service.quantity_precision) or coalesce(char_length(v_line->>'article'),0)>120 then
      raise exception 'Cantidad o artículo inválido';
    end if;
    effective:=nuvora_private.checked_catalog_price(p_shop,p_branch,p_customer,v_service,v_line);
    v_service.price:=(effective->>'price')::numeric;
    v_items := v_items || jsonb_build_array(jsonb_build_object('service_id',v_service.id,'name',v_service.name,'unit',v_service.unit,
      'quantity',v_quantity,'precision',v_service.quantity_precision,'price',v_service.price,'commercial',effective,'article',nullif(btrim(v_line->>'article'),'')));
    v_total := v_total + round(v_quantity*v_service.price,2);
  end loop;
  insert into public.orders(laundry_id,branch_id,customer_id,service_id,quantity,due_at,priority,notes,items_total)
    values(p_shop,p_branch,p_customer,(v_items->0->>'service_id')::uuid,(v_items->0->>'quantity')::numeric,p_due,p_priority,nullif(btrim(p_notes),''),v_total)
    returning id into v_id;
  insert into public.order_items(order_id,laundry_id,position,service_id,service_name,unit,quantity,unit_price,article,quantity_precision,commercial_price)
    select v_id,p_shop,idx,(item->>'service_id')::uuid,item->>'name',item->>'unit',(item->>'quantity')::numeric,(item->>'price')::numeric,item->>'article',(item->>'precision')::smallint,item->'commercial'
    from jsonb_array_elements(v_items) with ordinality as x(item,idx);
  return v_id;
end $$;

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
  effective jsonb;
  original_positions integer[]:='{}';
  original_position integer;
begin
  if coalesce(public.my_role(p_shop)::text,'') not in ('owner','manager','cashier') then raise exception 'Permiso denegado'; end if;
  perform pg_advisory_xact_lock_shared(hashtextextended('commercial_catalog:'||p_shop::text,0));
  select * into strict ticket from public.orders where laundry_id=p_shop and id=p_order and nuvora_private.branch_access(laundry_id,branch_id) for update;
  if ticket.paid_at is not null or ticket.status in ('completed','cancelled') or ticket.revision is distinct from p_revision then raise exception 'Orden cerrada o modificada'; end if;
  if p_due is null or (p_due is distinct from ticket.due_at and p_due<now()) or p_priority is null or p_priority not in ('normal','urgent') or char_length(p_notes)>600
    or jsonb_typeof(p_lines) is distinct from 'array' then raise exception 'Datos inválidos'; end if;
  if jsonb_array_length(p_lines) not between 1 and 30 then raise exception 'Selecciona entre 1 y 30 servicios'; end if;
  perform 1 from public.customers where id=p_customer and laundry_id=p_shop and not archived for share;
  if not found then raise exception 'Cliente no disponible'; end if;
  if p_customer<>ticket.customer_id and exists(select 1 from public.deliveries where order_id=p_order and laundry_id=p_shop) then raise exception 'La orden tiene delivery asociado'; end if;
  for line in select * from jsonb_array_elements(p_lines) loop
    effective:=null;
    if line ?| array['price','unit_price','total'] then raise exception 'El servidor determina el precio de cada servicio'; end if;
    select * into strict service from public.services where id=(line->>'service_id')::uuid and laundry_id=p_shop for share;
    if line->>'original_position' is not null then
      if p_customer<>ticket.customer_id and line->'retain_original_prices' is distinct from 'true'::jsonb then
        raise exception 'Confirma que deseas conservar las tarifas originales para el nuevo cliente';
      end if;
      original_position:=(line->>'original_position')::int;
      if original_position=any(original_positions) then raise exception 'Línea original duplicada'; end if;
      original_positions:=array_append(original_positions,original_position);
      select * into original from public.order_items where order_id=p_order and laundry_id=p_shop and position=original_position and service_id=service.id;
      if found then
        effective:=original.commercial_price;
        service.price:=original.unit_price;service.name:=original.service_name;service.unit:=original.unit;
        service.quantity_precision:=coalesce(original.quantity_precision,case when original.unit='kg' then 2 else 0 end);
      elsif ticket.items_total is null and service.id=ticket.service_id and line->>'original_position'='1' then service.price:=ticket.unit_price;service.name:=coalesce(ticket.service_name,service.name);
        service.unit:=service.initial_unit;service.quantity_precision:=case when service.initial_unit='kg' then 2 else 0 end;
      else raise exception 'Línea original inválida'; end if;
    else
      perform 1 from public.branches where laundry_id=p_shop and id=ticket.branch_id and active for share;
      if not found then raise exception 'Sucursal no disponible para añadir servicios'; end if;
      effective:=nuvora_private.checked_catalog_price(p_shop,ticket.branch_id,p_customer,service,line);
      service.price:=(effective->>'price')::numeric;
    end if;
    if jsonb_typeof(line->'quantity') is distinct from 'number' then raise exception 'Cantidad inválida'; end if;
    quantity_value:=(line->>'quantity')::numeric;
    if quantity_value not between 0.01 and 9999 or quantity_value<>round(quantity_value,service.quantity_precision) or char_length(line->>'article')>120 then raise exception 'Cantidad o artículo inválido'; end if;
    amount:=amount+round(quantity_value*service.price,2);
    snapshots:=snapshots||jsonb_build_array(jsonb_build_object('service_id',service.id,'service_name',service.name,'unit',service.unit,'quantity',quantity_value,'precision',service.quantity_precision,'unit_price',service.price,'commercial',effective,'article',nullif(btrim(line->>'article'),'')));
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
  insert into public.order_items(order_id,laundry_id,position,service_id,service_name,unit,quantity,unit_price,article,quantity_precision,commercial_price)
    select p_order,p_shop,i,(v->>'service_id')::uuid,v->>'service_name',v->>'unit',(v->>'quantity')::numeric,(v->>'unit_price')::numeric,v->>'article',(v->>'precision')::smallint,nullif(v->'commercial','null'::jsonb) from jsonb_array_elements(snapshots) with ordinality as x(v,i);
  update public.orders set customer_id=p_customer,due_at=p_due,priority=p_priority,notes=nullif(btrim(p_notes),''),
    service_id=(snapshots->0->>'service_id')::uuid,service_name=snapshots->0->>'service_name',unit_price=(snapshots->0->>'unit_price')::numeric,
    quantity=(snapshots->0->>'quantity')::numeric,items_total=amount,revision=revision+1 where laundry_id=p_shop and id=p_order;
end $$;

create or replace function nuvora_private.change_invoice_draft(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  ord public.orders;
  condition text:=coalesce(payload->>'condition','cash');
  due date:=(payload->>'due')::date;
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command='draft' then
    perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
    perform pg_advisory_xact_lock_shared(hashtextextended('commercial_catalog:'||shop::text,0));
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

-- Billing takes the ledger, then pricing, then the shared catalog lock before locking the order and invoice.
create or replace function nuvora_private.issue_invoice(shop uuid,order_key uuid,iid uuid,p_review text)
returns text language plpgsql set search_path='' as $$
declare o public.orders; inv public.invoices; actor uuid; advances numeric; num text; quote jsonb;
begin
 perform nuvora_private.lock_billing_ledger(shop);
 perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
 perform pg_advisory_xact_lock_shared(hashtextextended('commercial_catalog:'||shop::text,0));
 select * into strict o from public.orders where id=order_key and laundry_id=shop for update;
 actor:=nuvora_private.billing_actor(shop,o.branch_id);
 select * into strict inv from public.invoices where id=iid and order_id=o.id for update;
 if inv.status='issued' then return inv.invoice_number; end if;
 if inv.status<>'draft' or o.status='cancelled' or o.paid_at is not null or o.revision<>inv.revision then raise exception 'El borrador necesita revisión'; end if;
 -- Freeze the authorizers' access until the invoice is committed.
 if exists(select 1 from public.invoice_catalog_discounts x where x.invoice_id=iid) then
   if p_review is null then raise exception 'Los importes cambiaron. Revisa la factura antes de emitir.'; end if;
   perform 1 from public.branches b where b.laundry_id=shop and b.id=inv.branch_id for share;
   perform 1 from auth.users u
   where u.id in (select x.authorized_by from public.invoice_catalog_discounts x where x.invoice_id=iid) order by u.id for share;
   perform 1 from public.memberships m
   where m.laundry_id=shop and m.user_id in (select x.authorized_by from public.invoice_catalog_discounts x where x.invoice_id=iid)
   order by m.user_id for share;
   perform 1 from public.membership_branches a
   where a.laundry_id=shop and a.branch_id=inv.branch_id
     and a.user_id in (select x.authorized_by from public.invoice_catalog_discounts x where x.invoice_id=iid)
   order by a.user_id for share;
 end if;
 perform nuvora_private.reprice_draft(iid);
 select * into strict inv from public.invoices where id=iid;
 if p_review is not null then
   quote:=nuvora_private.catalog_review_quote(iid);
   if p_review is distinct from md5(iid::text||quote::text) then
     raise exception 'Los importes cambiaron. Revisa la factura antes de emitir.';
   end if;
   if exists(select 1 from jsonb_array_elements(inv.configured_discounts) item where item->>'state'<>'applied') then
     raise exception 'Autoriza o quita los descuentos pendientes antes de emitir';
   end if;
 end if;
 select coalesce(sum(nuvora_private.net_payment(p)),0) into advances from public.payments p where order_id=o.id and status='confirmed';
 if advances>inv.total then raise exception 'Resuelve el excedente del anticipo antes de emitir'; end if;
 num:=nuvora_private.billing_number(shop,'internal_invoice','FAC');
 update public.invoices set status='issued',invoice_number=num,issued_by=actor,issued_at=now(),updated_at=now(),
 customer_name_snapshot=c.name,customer_tax_id_snapshot=c.document_no,customer_address_snapshot=c.address,
 issuer_snapshot=jsonb_build_object('name',l.name,'legal_name',s.legal_name,'logo',s.invoice_logo,'branch',b.name,'tax_id',s.tax_id,'address',coalesce(b.address,s.address),'phone',coalesce(b.phone,s.phone),'email',s.email)
 from public.customers c,public.branches b,public.laundries l left join public.store_settings s on s.laundry_id=l.id
 where invoices.id=iid and c.id=o.customer_id and b.id=o.branch_id and l.id=shop;
 insert into public.payment_allocations(payment_id,invoice_id,laundry_id,branch_id,customer_id,currency,amount,applied_by)
 select p.id,iid,shop,o.branch_id,o.customer_id,p.currency,nuvora_private.net_payment(p),actor from public.payments p where p.order_id=o.id and p.status='confirmed' and nuvora_private.net_payment(p)>0;
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,iid,'invoice_issued',actor);
 return num;
end $$;

create or replace function nuvora_private.issue_invoice(shop uuid,order_key uuid,iid uuid)
returns text language sql security definer set search_path='' as $$
  select nuvora_private.issue_invoice(shop,order_key,iid,null)
$$;
revoke all on function nuvora_private.issue_invoice(uuid,uuid,uuid,text),nuvora_private.issue_invoice(uuid,uuid,uuid) from public,anon,authenticated;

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
  selection uuid;
  available jsonb;
  selected_state text;
  commercial_action boolean:=command in ('draft_catalog_apply','draft_catalog_authorize','draft_catalog_remove');
begin
  perform nuvora_private.billing_scope(shop,branch);
  perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
  actor:=nuvora_private.billing_actor(shop,branch,command='draft_discount' or commercial_action);
  perform pg_advisory_xact_lock_shared(hashtextextended('commercial_catalog:'||shop::text,0));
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

  if commercial_action then
    selection:=(payload->>'discount')::uuid;
    perform nuvora_private.reprice_draft(inv.id);
    quote:=nuvora_private.catalog_review_quote(inv.id);
    if payload->>'review' is distinct from md5(inv.id::text||quote::text) then
      raise exception 'Los importes cambiaron. Revisa la factura antes de continuar.';
    end if;
    if command='draft_catalog_apply' then
      available:=nuvora_private.eligible_catalog_discounts(inv);
      if not exists(select 1 from jsonb_array_elements(available) a where a->>'id'=selection::text) then
        raise exception 'El descuento ya está aplicado o no es elegible para esta factura';
      end if;
      insert into public.invoice_catalog_discounts(invoice_id,laundry_id,order_id,discount_id,applied_by)
        values(inv.id,shop,ord.id,selection,actor);
    elsif command='draft_catalog_remove' then
      delete from public.invoice_catalog_discounts where invoice_id=inv.id and discount_id=selection;
      if not found then raise exception 'El descuento ya se quitó del borrador'; end if;
    else
      select item.value->>'state' into selected_state from jsonb_array_elements(quote->'configured') item
        where item.value->>'id'=selection::text;
      if selected_state is distinct from 'pending' then raise exception 'El descuento no tiene una autorización pendiente'; end if;
      update public.invoice_catalog_discounts set authorized_by=actor,authorized_at=clock_timestamp(),approval_signature=current_signature
        where invoice_id=inv.id and discount_id=selection;
      if not found then raise exception 'El descuento no está seleccionado'; end if;
    end if;
    insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor,context)
      values(shop,$2,inv.id,'draft_discount_changed',actor,jsonb_build_object('command',command,'discount',selection,'review',payload->>'review'));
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
      if exists(select 1 from public.invoice_catalog_discounts x join public.catalog_discounts d
        on (d.laundry_id,d.id)=(x.laundry_id,x.discount_id) where x.invoice_id=inv.id and not d.stackable) then
        raise exception 'Quita el descuento no acumulable antes de agregar uno manual';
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
  quote:=nuvora_private.catalog_review_quote(inv.id);
  review_token:=md5(inv.id::text||quote::text);
  if command='issue' then
    if payload->>'review' is distinct from review_token then raise exception 'Los importes cambiaron. Revisa la factura antes de emitir.'; end if;
    if exists(select 1 from jsonb_array_elements(quote->'configured') item where item.value->>'state'<>'applied') then
      raise exception 'Autoriza o quita los descuentos pendientes antes de emitir';
    end if;
    return to_jsonb(nuvora_private.issue_invoice(shop,ord.id,inv.id,payload->>'review'));
  end if;
  if public.my_role(shop) in ('owner','manager') then
    quote:=quote||jsonb_build_object('available_discounts',nuvora_private.eligible_catalog_discounts(inv));
  end if;
  return quote||jsonb_build_object('review',review_token);
end $$;

create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command in ('collect','collect_batch','apply_funds','draft','draft_discard','draft_review','draft_discount',
    'draft_update_terms','draft_catalog_apply','draft_catalog_authorize','draft_catalog_remove','issue','credit_line','credit_batch','refund_item','void_payment','tax_save','collection_status','collection_close') then
    perform nuvora_private.lock_billing_ledger(shop);
  end if;
  if command in ('collect','collect_batch') and exists(
    select from nuvora_private.closed_collection_attempts
    where laundry_id=shop and request_key=(payload->>'key')::uuid
  ) then raise exception 'Esta operación se cerró sin registrar un cobro' using errcode='NV003'; end if;
  return case
    when command in ('sales_metrics','sales_history','sales_due','sales_advance') then nuvora_private.sales_billing(shop,branch,command,payload)
    when command in ('collection_status','collection_close') then nuvora_private.recover_collection(shop,branch,command,payload)
    when command in ('collect_batch','apply_funds') then nuvora_private.allocate_billing_batch(shop,branch,command,payload)
    when command in ('batch_targets','funds') then nuvora_private.billing_batch_options(shop,branch,command,payload)
    when command='orders' then nuvora_private.billing_orders_with_status(shop,branch,payload)
    when command='collect' then nuvora_private.collect_reviewed_order(shop,branch,payload)
    when command in ('tax_access','tax_services','tax_save') then nuvora_private.configure_service_tax(shop,branch,command,payload)
    when command in ('draft','draft_discard') then nuvora_private.change_invoice_draft(shop,branch,command,payload)
    when command in ('draft_review','draft_discount','draft_update_terms','draft_catalog_apply','draft_catalog_authorize','draft_catalog_remove','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command='credit_batch' then to_jsonb(nuvora_private.issue_credit_batch(shop,branch,payload))
    when command in ('refund_item','void_payment') then nuvora_private.confirm_payment_correction(shop,branch,command,payload)
    when command in ('credit_notes','credit_document','refund_documents','refund_document')
      then nuvora_private.correction_documents(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end;
end $$;
