create table nuvora_private.fund_applications (
  laundry_id uuid not null references public.laundries,
  request_key uuid not null,
  actor uuid not null,
  payment_id uuid not null references public.payments,
  fingerprint jsonb not null,
  result jsonb not null,
  primary key(laundry_id,request_key)
);
alter table nuvora_private.fund_applications enable row level security;
revoke all on nuvora_private.fund_applications from public,anon,authenticated;

-- The order advisory lock precedes rows in every mutating public billing command.
-- Corrections, single collections and batches therefore see a consistent ledger.
create function nuvora_private.lock_billing_ledger(shop uuid) returns void
language sql set search_path='' as $$
  select pg_advisory_xact_lock(hashtextextended('billing-ledger:'||shop::text,0))
$$;

create function nuvora_private.available_payment_funds(p public.payments) returns numeric
language sql stable set search_path='' as $$
  select nuvora_private.net_payment(p)-coalesce((
    select sum(nuvora_private.net_allocation(a)) from public.payment_allocations a where a.payment_id=p.id
  ),0)
$$;

create function nuvora_private.batch_billing_destinations(p_targets jsonb)
returns table(invoice uuid,expected numeric,amount numeric)
language plpgsql immutable set search_path='' as $$
begin
  if jsonb_typeof(p_targets) is distinct from 'array' then raise exception 'Selecciona las facturas'; end if;
  if jsonb_array_length(p_targets) not between 1 and 25 then raise exception 'Selecciona entre 1 y 25 facturas'; end if;
  if (select count(distinct entry->>'invoice') from jsonb_array_elements(p_targets) entry)<>jsonb_array_length(p_targets) then
    raise exception 'Cada factura se selecciona una sola vez';
  end if;
  return query select (entry->>'invoice')::uuid,nuvora_private.billing_money(entry->>'balance'),
    nuvora_private.billing_money(entry->>'amount') from jsonb_array_elements(p_targets) entry
    order by (entry->>'invoice')::uuid;
end $$;

create function nuvora_private.batch_billing_methods(p_methods jsonb)
returns table(ordinal integer,method_id uuid,name text,amount numeric,reference text)
language plpgsql stable set search_path='' as $$
begin
  if jsonb_typeof(p_methods) is distinct from 'array' then raise exception 'Selecciona los métodos de pago'; end if;
  if jsonb_array_length(p_methods) not between 1 and 12 then raise exception 'Selecciona entre 1 y 12 métodos'; end if;
  if exists(
    select from jsonb_array_elements(p_methods) line left join public.payment_methods m on m.code=line->>'method' and m.active
    where m.id is null or length(coalesce(trim(line->>'reference'),''))>60
      or (m.requires_reference and coalesce(trim(line->>'reference'),'')='')
      or coalesce(trim(line->>'reference'),'') ~ '^[0-9][0-9 -]{11,}[0-9]$'
  ) then raise exception 'Revisa los métodos de pago y sus referencias'; end if;
  return query select l.ordinal::integer,m.id,m.name,nuvora_private.billing_money(l.line->>'amount'),
    nullif(trim(l.line->>'reference'),'')
    from jsonb_array_elements(p_methods) with ordinality l(line,ordinal)
    join public.payment_methods m on m.code=l.line->>'method' and m.active;
end $$;

create function nuvora_private.allocate_billing_batch(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid; attempt_key uuid:=(payload->>'key')::uuid; customer_key uuid:=(payload->>'customer')::uuid;
  currency_key text:=payload->>'currency'; source_key uuid:=(payload->>'payment')::uuid;
  targets jsonb; methods jsonb; fingerprint jsonb; previous nuvora_private.fund_applications;
  payment public.payments; invoice public.invoices; payment_key uuid;
  target record; result jsonb; balance numeric; total numeric; available numeric;
  distribution jsonb:='[]'; owner_name text; branch_name text; customer_name text; actor_name text; receipt_number text;
begin
  perform nuvora_private.billing_scope(shop,branch);
  actor:=nuvora_private.billing_actor(shop,branch,command='apply_funds');
  if attempt_key is null or customer_key is null or currency_key is null or currency_key !~ '^[A-Z]{3}$' then
    raise exception 'Selecciona un cliente y una moneda válidos';
  end if;
  if command='apply_funds' and source_key is null then raise exception 'Selecciona el cobro de origen'; end if;
  select jsonb_agg(to_jsonb(t) order by t.invoice),sum(t.amount) into targets,total
    from nuvora_private.batch_billing_destinations(payload->'targets') t;
  if total>999999999999.99 then raise exception 'El total del lote supera el límite admitido'; end if;
  if command='collect_batch' then methods:=payload->'methods'; end if;
  fingerprint:=jsonb_build_array(command,branch,customer_key,currency_key,source_key,targets,methods,payload->'available');
  perform pg_advisory_xact_lock(hashtextextended(shop::text||attempt_key::text,0));

  if command='collect_batch' then
    select * into payment from public.payments where laundry_id=shop and idempotency_key=attempt_key;
    if found then
      if payment.recorded_by<>actor or payment.request_fingerprint<>fingerprint::text then
        raise exception 'Clave de operación reutilizada' using errcode='NV003';
      end if;
      return (select snapshot from public.payment_receipts where payment_id=payment.id);
    end if;
    if (select sum(m.amount) from nuvora_private.batch_billing_methods(methods) m) is distinct from total then
      raise exception 'Los métodos deben sumar lo mismo que las aplicaciones';
    end if;
  else
    select * into previous from nuvora_private.fund_applications f
      where f.laundry_id=shop and f.request_key=attempt_key;
    if found then
      if previous.actor<>actor or previous.fingerprint<>fingerprint then
        raise exception 'Clave de operación reutilizada' using errcode='NV003';
      end if;
      return previous.result;
    end if;
  end if;

  select l.name,b.name,c.name,coalesce(nullif(trim(m.staff_name),''),u.email) into owner_name,branch_name,customer_name,actor_name
    from public.laundries l join public.branches b on b.laundry_id=l.id
    join public.customers c on c.laundry_id=l.id
    join public.memberships m on m.laundry_id=l.id join auth.users u on u.id=m.user_id
    where l.id=shop and b.id=$2 and b.active and c.id=customer_key and m.user_id=actor;
  if not found then raise exception 'Cliente o sucursal no disponible'; end if;

  -- Lock eligible order rows in a deterministic order in addition to the ledger lock.
  perform o.id from public.orders o join public.invoices i on i.order_id=o.id
    where i.laundry_id=shop and i.branch_id=$2 and i.id in (
      select d.invoice from jsonb_to_recordset(targets) d(invoice uuid,expected numeric,amount numeric)
    ) order by o.id for update of o;

  for target in select * from jsonb_to_recordset(targets) d(invoice uuid,expected numeric,amount numeric) order by d.invoice loop
    select i.* into invoice from public.invoices i join public.orders o on o.id=i.order_id
      where i.id=target.invoice and i.laundry_id=shop and i.branch_id=$2 and i.customer_id=customer_key
        and i.currency=currency_key and i.status='issued' and o.status<>'cancelled' for update of i;
    if not found then raise exception 'Una factura no pertenece al cliente, la moneda o la sucursal del cobro'; end if;
    balance:=invoice.total-nuvora_private.invoice_credits(invoice.id)-nuvora_private.billing_applied(invoice.id);
    if balance is distinct from target.expected then raise exception 'El saldo de una factura cambió' using errcode='NV002'; end if;
    if target.amount>balance then raise exception 'Una aplicación supera el saldo de su factura'; end if;
    distribution:=distribution||jsonb_build_array(jsonb_build_object(
      'invoice',invoice.id,'number',invoice.invoice_number,'order',invoice.order_id,
      'amount',target.amount,'balance_after',balance-target.amount));
  end loop;

  if command='collect_batch' then
    payment_key:=gen_random_uuid();
    receipt_number:=nuvora_private.billing_number(shop,'internal_receipt','REC');
    insert into public.payments(id,laundry_id,branch_id,customer_id,payment_number,amount,currency,status,
      paid_at,recorded_by,recorded_by_name_snapshot,idempotency_key,request_fingerprint,source)
    values(payment_key,shop,$2,customer_key,receipt_number,total,currency_key,'confirmed',
      now(),actor,actor_name,attempt_key,fingerprint::text,'manual');
    insert into public.payment_items(payment_id,position,payment_method_id,method_name_snapshot,amount,reference)
      select payment_key,m.ordinal,m.method_id,m.name,m.amount,m.reference from nuvora_private.batch_billing_methods(methods) m;
    if (select sum(i.amount) from public.payment_items i where i.payment_id=payment_key) is distinct from total then
      raise exception 'Desglose inconsistente';
    end if;
    result:=jsonb_build_object('id',payment_key,'number',receipt_number,'paid_at',now(),
      'order',null,'issuer',owner_name,'branch',branch_name,'customer',customer_name,'actor',actor_name,
      'currency',currency_key,'amount',total,'applied',total,'status','confirmed','source','manual','allocations',distribution,
      'methods',(select jsonb_agg(jsonb_build_object('name',i.method_name_snapshot,'amount',i.amount,
        'reference_suffix',right(i.reference,4)) order by i.position) from public.payment_items i where i.payment_id=payment_key));
    insert into public.payment_receipts values(payment_key,result) returning snapshot into result;
  else
    select * into payment from public.payments p where p.id=source_key and p.laundry_id=shop and p.branch_id=$2
      and p.customer_id=customer_key and p.currency=currency_key and p.source='manual' and p.status='confirmed' for update;
    if not found or (payment.order_id is not null and not exists(
      select from public.invoices i where i.order_id=payment.order_id and i.status='issued'
    )) then raise exception 'El origen no tiene fondos libres o corresponde a un anticipo reservado'; end if;
    available:=nuvora_private.available_payment_funds(payment);
    if available is distinct from (payload->>'available')::numeric then
      raise exception 'Los fondos disponibles cambiaron' using errcode='NV002';
    end if;
    if total>available then raise exception 'La aplicación supera los fondos disponibles'; end if;
    payment_key:=payment.id;
    result:=jsonb_build_object('payment',source_key,'applied',total,'remaining',available-total,'allocations',distribution);
    insert into nuvora_private.fund_applications values(shop,attempt_key,actor,payment_key,fingerprint,result);
  end if;

  insert into public.payment_allocations(payment_id,invoice_id,laundry_id,branch_id,customer_id,currency,amount,applied_by)
    select payment_key,d.invoice,shop,$2,customer_key,currency_key,d.amount,actor
    from jsonb_to_recordset(targets) d(invoice uuid,expected numeric,amount numeric);
  insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor,context)
    values(shop,$2,payment_key,case when command='collect_batch' then 'payment_confirmed' else 'payment_funds_applied' end,
      actor,jsonb_build_object('allocations',distribution,'amount',total));
  return result;
end $$;

create function nuvora_private.billing_batch_options(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare customer_key uuid:=(payload->>'customer')::uuid; currency_key text:=payload->>'currency';
  term text:=left(trim(coalesce(payload->>'search','')),100);
  page integer:=greatest(0,least(coalesce((payload->>'page')::integer,0),100000));
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command='batch_targets' then
    return (select coalesce(jsonb_agg(to_jsonb(q) order by q.due_at nulls last,q.issued_at,q.id),'[]'::jsonb) from (
      select b.id,b.order_id,b.invoice_number,b.due_at,b.issued_at,b.balance,b.total-b.credited as net_total,o.order_number
      from nuvora_private.receivable_balances b join public.orders o on o.id=b.order_id
      where b.laundry_id=shop and b.branch_id=$2 and b.customer_id=customer_key and b.currency=currency_key
        and b.balance>0 and o.status<>'cancelled'
      order by b.due_at nulls last,b.issued_at,b.id limit 26 offset page*25
    ) q);
  end if;
  return (select coalesce(jsonb_agg(to_jsonb(q) order by q.paid_at desc,q.id),'[]'::jsonb) from (
    select p.id,p.customer_id,c.name as customer,p.payment_number,p.paid_at,p.amount,p.currency,
      p.amount-nuvora_private.net_payment(p) as refunded,f.available,
      (p.order_id is not null and not exists(select from public.invoices i where i.order_id=p.order_id and i.status='issued')) as reserved
    from public.payments p join public.customers c on c.id=p.customer_id
    cross join lateral (select nuvora_private.available_payment_funds(p) as available) f
    where p.laundry_id=shop and p.branch_id=$2 and p.status='confirmed' and p.source='manual' and f.available>0
      and (term='' or c.name ilike '%'||term||'%' or p.payment_number ilike '%'||term||'%')
    order by p.paid_at desc,p.id limit 26 offset page*25
  ) q);
end $$;

revoke all on function nuvora_private.lock_billing_ledger(uuid),nuvora_private.available_payment_funds(public.payments),
  nuvora_private.batch_billing_destinations(jsonb),nuvora_private.batch_billing_methods(jsonb),
  nuvora_private.allocate_billing_batch(uuid,uuid,text,jsonb),nuvora_private.billing_batch_options(uuid,uuid,text,jsonb)
  from public,anon,authenticated;

create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command in ('collect','collect_batch','apply_funds','draft','draft_discard','draft_review','draft_discount',
    'draft_update_terms','issue','credit_line','refund_item','void_payment','tax_save') then
    perform nuvora_private.lock_billing_ledger(shop);
  end if;
  return case
    when command in ('collect_batch','apply_funds') then nuvora_private.allocate_billing_batch(shop,branch,command,payload)
    when command in ('batch_targets','funds') then nuvora_private.billing_batch_options(shop,branch,command,payload)
    when command='orders' then nuvora_private.billing_orders_with_status(shop,branch,payload)
    when command='collect' then nuvora_private.collect_reviewed_order(shop,branch,payload)
    when command in ('tax_access','tax_services','tax_save') then nuvora_private.configure_service_tax(shop,branch,command,payload)
    when command in ('draft','draft_discard') then nuvora_private.change_invoice_draft(shop,branch,command,payload)
    when command in ('draft_review','draft_discount','draft_update_terms','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line','refund_item','void_payment')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end;
end $$;
