insert into public.document_types(code,name) values('internal_refund','Comprobante de devolución');
alter table public.refunds add column receipt_number text, add unique(laundry_id,receipt_number);
alter table public.payment_voids add column request_key uuid unique;

create function nuvora_private.issue_credit_batch(shop uuid,branch uuid,payload jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  inv public.invoices; actor uuid:=nuvora_private.billing_actor(shop,branch,true);
  invoice_key uuid:=(payload->>'invoice')::uuid; attempt_key uuid:=(payload->>'key')::uuid;
  reason text:=trim(payload->>'reason'); lines jsonb:=payload->'lines'; item public.invoice_items;
  existing public.credit_notes; fingerprint text; canonical jsonb; calculated jsonb:='[]';
  entry record; prior numeric; prior_tax numeric; share_tax numeric; gross numeric:=0; tax numeric:=0;
  credit_key uuid:=gen_random_uuid(); allocation public.payment_allocations; excess numeric; released numeric;
begin
  if attempt_key is null or coalesce(length(reason),0) not between 3 and 500 then raise exception 'Escribe el motivo de la nota de crédito'; end if;
  if jsonb_typeof(lines) is distinct from 'array' then raise exception 'Selecciona los conceptos'; end if;
  if jsonb_array_length(lines) not between 1 and 30
    or (select count(distinct x->>'line') from jsonb_array_elements(lines) x)<>jsonb_array_length(lines) then
    raise exception 'Selecciona entre 1 y 30 conceptos distintos';
  end if;
  select jsonb_agg(jsonb_build_object('line',(x->>'line')::uuid,'amount',nuvora_private.billing_money(x->>'amount')) order by (x->>'line')::uuid)
    into canonical from jsonb_array_elements(lines) x;
  fingerprint:=jsonb_build_array(invoice_key,canonical,reason,actor)::text;
  select i.* into inv from public.invoices i
    where i.id=invoice_key and i.laundry_id=shop and i.branch_id=$2 and i.status='issued';
  if not found then raise exception 'Factura no disponible'; end if;
  perform 1 from public.orders where id=inv.order_id for update;
  perform 1 from public.invoices where id=inv.id for update;
  select * into existing from public.credit_notes c where c.laundry_id=shop and c.request_key=attempt_key;
  if found then
    if existing.fingerprint<>fingerprint then raise exception 'Clave de operación reutilizada' using errcode='NV003'; end if;
    return existing.id;
  end if;
  for entry in select * from jsonb_to_recordset(canonical) as r(line uuid,amount numeric) loop
    select * into item from public.invoice_items where id=entry.line and invoice_id=invoice_key;
    if not found then raise exception 'Un concepto no pertenece a la factura'; end if;
    select coalesce(sum(total),0),coalesce(sum(tax_amount),0) into prior,prior_tax
      from public.credit_note_items where invoice_item_id=item.id;
    if prior+entry.amount>item.total then raise exception 'Un crédito supera el importe disponible del concepto'; end if;
    share_tax:=round(item.tax_amount*(prior+entry.amount)/item.total,2)-prior_tax;
    gross:=gross+entry.amount;
    tax:=tax+share_tax;
    calculated:=calculated||jsonb_build_array(jsonb_build_object(
      'line',item.id,'description',item.description_snapshot,'amount',entry.amount,'tax',share_tax));
  end loop;
  insert into public.credit_notes(id,invoice_id,laundry_id,branch_id,customer_id,currency,document_number,reason,
    total,tax_total,issued_by,request_key,fingerprint)
  values(credit_key,inv.id,shop,$2,inv.customer_id,inv.currency,
    nuvora_private.billing_number(shop,'internal_credit','NC'),reason,gross,tax,actor,attempt_key,fingerprint);
  insert into public.credit_note_items(invoice_id,credit_note_id,invoice_item_id,description_snapshot,net_amount,tax_amount,total)
    select inv.id,credit_key,r.line,r.description,r.amount-r.tax,r.tax,r.amount
    from jsonb_to_recordset(calculated) r(line uuid,description text,amount numeric,tax numeric);
  excess:=nuvora_private.billing_applied(inv.id)+nuvora_private.invoice_credits(inv.id)-inv.total;
  for allocation in select a.* from public.payment_allocations a join public.payments p on p.id=a.payment_id
    where a.invoice_id=inv.id and p.status='confirmed' order by a.applied_at desc,a.id desc for update of a loop
    exit when excess<=0;
    released:=least(nuvora_private.net_allocation(allocation),excess);
    if released>0 then
      insert into public.payment_allocation_reversals(allocation_id,amount,actor,reason)
        values(allocation.id,released,actor,'Nota de crédito '||credit_key);
      excess:=excess-released;
    end if;
  end loop;
  if excess>0 then raise exception 'No se pudo liberar el saldo a favor'; end if;
  insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor,context)
    values(shop,$2,credit_key,'credit_issued',actor,jsonb_build_object('invoice',invoice_key,'total',gross,'tax',tax));
  return credit_key;
end $$;

create function nuvora_private.confirm_payment_correction(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=nuvora_private.billing_actor(shop,branch,true);
  pid uuid:=(payload->>'payment')::uuid; attempt_key uuid:=(payload->>'key')::uuid;
  reason text:=trim(payload->>'reason'); reference text:=trim(payload->>'reference');
  prior public.payment_voids; rid uuid;
begin
  if attempt_key is null or coalesce(length(reason),0) not between 3 and 500 then raise exception 'Falta la clave o el motivo de la corrección'; end if;
  if not exists(select from public.payments where id=pid and laundry_id=shop and branch_id=$2 and source='manual') then
    raise exception 'Cobro no disponible para corregir';
  end if;
  if command='void_payment' then
    select * into prior from public.payment_voids where payment_id=pid;
    if found then
      if prior.request_key=attempt_key and prior.voided_by=actor and prior.reason=reason then return 'true'::jsonb; end if;
      raise exception 'El cobro ya fue anulado';
    end if;
    if exists(select from public.payment_voids where request_key=attempt_key) then
      raise exception 'Clave de operación reutilizada' using errcode='NV003';
    end if;
    perform nuvora_private.void_collection(shop,pid,reason);
    update public.payment_voids set request_key=attempt_key where payment_id=pid;
    return 'true'::jsonb;
  end if;
  if coalesce(length(reference),0) not between 1 and 60 or reference ~ '^[0-9][0-9 -]{11,}[0-9]$' then
    raise exception 'Escribe una referencia de devolución sin números completos de tarjetas o cuentas';
  end if;
  rid:=nuvora_private.refund_item(shop,pid,(payload->>'line')::uuid,payload->>'amount',reason,reference,attempt_key);
  if exists(select from public.refunds where id=rid and receipt_number is null) then
    update public.refunds set receipt_number=nuvora_private.billing_number(shop,'internal_refund','DEV') where id=rid;
  end if;
  return to_jsonb(rid);
end $$;

create function nuvora_private.correction_documents(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare doc uuid:=(payload->>'id')::uuid; p uuid:=(payload->>'payment')::uuid; result jsonb;
  term text:=left(trim(coalesce(payload->>'search','')),100);
  offset_page integer:=greatest(0,least(coalesce((payload->>'page')::integer,0),100000))*25;
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command in ('credit_notes','credit_document') then
    select coalesce(jsonb_agg(to_jsonb(q) order by q.issued_at desc,q.id),'[]'::jsonb) into result from (
      select n.id,n.document_number as number,'credit' as kind,n.currency,n.total,n.tax_total,n.reason,n.issued_at,
        i.invoice_number as original,i.customer_name_snapshot as customer,i.issuer_snapshot->>'name' as issuer,
        i.issuer_snapshot->>'branch' as branch_name,
        case when doc is not null then (select jsonb_agg(jsonb_build_object('name',l.description_snapshot,'amount',l.total,'tax',l.tax_amount)
          order by l.invoice_item_id) from public.credit_note_items l where l.credit_note_id=n.id) end as lines
      from public.credit_notes n join public.invoices i on i.id=n.invoice_id where n.laundry_id=shop and n.branch_id=$2
        and (doc is null or n.id=doc)
        and (term='' or n.document_number ilike '%'||term||'%' or i.customer_name_snapshot ilike '%'||term||'%')
      order by n.issued_at desc,n.id limit 26 offset offset_page
    ) q;
  else
    select coalesce(jsonb_agg(to_jsonb(q) order by q.issued_at desc,q.id),'[]'::jsonb) into result from (
      select f.id,f.receipt_number as number,'refund' as kind,f.currency,f.amount as total,f.reason,f.refunded_at as issued_at,
        r.snapshot->>'number' as original,r.snapshot->>'customer' as customer,r.snapshot->>'issuer' as issuer,
        r.snapshot->>'branch' as branch_name,i.method_name_snapshot as method,right(f.reference,4) as reference_suffix
      from public.refunds f join public.payment_receipts r on r.payment_id=f.payment_id
      join public.payment_items i on i.id=f.payment_item_id
      where f.laundry_id=shop and f.branch_id=$2 and (p is null or f.payment_id=p) and (doc is null or f.id=doc)
        and (term='' or f.receipt_number ilike '%'||term||'%' or r.snapshot->>'customer' ilike '%'||term||'%' or r.snapshot->>'number' ilike '%'||term||'%')
      order by f.refunded_at desc,f.id limit 26 offset offset_page
    ) q;
  end if;
  if command in ('credit_document','refund_document') then
    if doc is null or jsonb_array_length(result)=0 then raise exception 'Documento no disponible'; end if;
    return result->0;
  end if;
  return result;
end $$;
revoke all on function nuvora_private.issue_credit_batch(uuid,uuid,jsonb),
  nuvora_private.confirm_payment_correction(uuid,uuid,text,jsonb),nuvora_private.correction_documents(uuid,uuid,text,jsonb)
  from public,anon,authenticated;


create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command in ('collect','collect_batch','apply_funds','draft','draft_discard','draft_review','draft_discount',
    'draft_update_terms','issue','credit_line','credit_batch','refund_item','void_payment','tax_save','collection_status','collection_close') then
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
    when command in ('draft_review','draft_discount','draft_update_terms','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command='credit_batch' then to_jsonb(nuvora_private.issue_credit_batch(shop,branch,payload))
    when command in ('refund_item','void_payment') then nuvora_private.confirm_payment_correction(shop,branch,command,payload)
    when command in ('credit_notes','credit_document','refund_documents','refund_document')
      then nuvora_private.correction_documents(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end;
end $$;
