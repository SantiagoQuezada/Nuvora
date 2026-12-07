alter table public.store_settings
  add column legal_name text check (legal_name is null or char_length(trim(legal_name)) between 2 and 160),
  add column invoice_logo text check (invoice_logo is null or (
    octet_length(invoice_logo) between 32 and 98304
    and invoice_logo ~ '^data:image/jpeg;base64,/9j/[A-Za-z0-9+/]+={0,2}$'
  ));

-- Attach branding only when a receipt is created, keeping its later printouts stable.
create function nuvora_private.snapshot_receipt_branding() returns trigger
language plpgsql security definer set search_path='' as $$
declare settings public.store_settings;
begin
  select s.* into settings from public.payments p join public.store_settings s on s.laundry_id=p.laundry_id
    where p.id=new.payment_id and p.source='manual';
  if found then
    new.snapshot:=new.snapshot||jsonb_strip_nulls(jsonb_build_object('issuer_legal_name',settings.legal_name,
      'issuer_logo',settings.invoice_logo,'issuer_tax_id',settings.tax_id));
  end if;
  return new;
end $$;
revoke all on function nuvora_private.snapshot_receipt_branding() from public,anon,authenticated;
create trigger receipt_branding before insert on public.payment_receipts
  for each row execute function nuvora_private.snapshot_receipt_branding();


create or replace function nuvora_private.issue_invoice(shop uuid,order_key uuid,iid uuid)
returns text language plpgsql security definer set search_path='' as $$
declare o public.orders; inv public.invoices; actor uuid; advances numeric; num text;
begin
 select * into strict o from public.orders where id=order_key and laundry_id=shop for update;
 actor:=nuvora_private.billing_actor(shop,o.branch_id);
 select * into strict inv from public.invoices where id=iid and order_id=o.id for update;
 if inv.status='issued' then return inv.invoice_number; end if;
 if inv.status<>'draft' or o.status='cancelled' or o.paid_at is not null or o.revision<>inv.revision then raise exception 'El borrador necesita revisión'; end if;
 perform nuvora_private.reprice_draft(iid); select * into strict inv from public.invoices where id=iid; select coalesce(sum(nuvora_private.net_payment(p)),0) into advances from public.payments p where order_id=o.id and status='confirmed';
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

create or replace function nuvora_private.correction_documents(shop uuid,branch uuid,command text,payload jsonb)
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
        i.issuer_snapshot->>'branch' as branch_name,i.issuer_snapshot->>'legal_name' as legal_name,
        case when doc is not null then i.issuer_snapshot->>'logo' end as logo,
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
        r.snapshot->>'branch' as branch_name,r.snapshot->>'issuer_legal_name' as legal_name,
        case when doc is not null then r.snapshot->>'issuer_logo' end as logo,i.method_name_snapshot as method,right(f.reference,4) as reference_suffix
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

create or replace function nuvora_private.collect_order(shop uuid,order_key uuid,target uuid,methods jsonb,
 expected_balance numeric,request_key uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare o public.orders; inv public.invoices; old public.payments; actor uuid; fingerprint text;
 available numeric; amount numeric:=0; line jsonb; method public.payment_methods; pid uuid:=gen_random_uuid();
 num text; receipt jsonb; seq integer:=0; customer_name text; owner_name text; branch_name text; actor_name text; curr text;
begin
 select * into strict o from public.orders where id=order_key and laundry_id=shop for update;
 actor:=nuvora_private.billing_actor(shop,o.branch_id);
 if request_key is null then raise exception 'Falta la clave de operación'; end if;
 fingerprint:=jsonb_build_array(order_key,target,methods,expected_balance)::text;
 perform pg_advisory_xact_lock(hashtextextended(shop::text||request_key::text,0));
 select * into old from public.payments where laundry_id=shop and idempotency_key=request_key;
 if found then
 if old.request_fingerprint<>fingerprint or old.recorded_by<>actor then raise exception 'Clave de operación reutilizada' using errcode='NV003'; end if;
 return (select snapshot from public.payment_receipts where payment_id=old.id);
 end if;
 if o.status='cancelled' or o.paid_at is not null then raise exception 'Orden no disponible para cobro' using errcode='NV001'; end if;
 select l.name,l.currency,b.name,c.name into strict owner_name,curr,branch_name,customer_name
 from public.laundries l join public.branches b on b.laundry_id=l.id join public.customers c on c.laundry_id=l.id
 where l.id=shop and b.id=o.branch_id and c.id=o.customer_id;
 select coalesce(nullif(trim(m.staff_name),''),u.email) into strict actor_name from public.memberships m
 join auth.users u on u.id=m.user_id where m.laundry_id=shop and m.user_id=actor;
 if target is null then
 if exists(select from public.invoices where order_id=o.id and status='issued') then raise exception 'Selecciona la factura emitida'; end if;
 select o.total-coalesce(sum(nuvora_private.net_payment(p)),0) into available from public.payments p where p.order_id=o.id and p.status='confirmed';
 else
 select * into strict inv from public.invoices where id=target and order_id=o.id and status='issued' for update;
 available:=inv.total-nuvora_private.invoice_credits(inv.id)-nuvora_private.billing_applied(inv.id);
 end if;
 if available is distinct from expected_balance then raise exception 'El saldo cambió. Actualiza el cobro.' using errcode='NV002'; end if;
 if jsonb_typeof(methods) is distinct from 'array' or jsonb_array_length(methods) not between 1 and 12 then raise exception 'Selecciona los métodos de pago'; end if;
 for line in select value from jsonb_array_elements(methods) loop
 select * into method from public.payment_methods where code=line->>'method' and active;
 if not found then raise exception 'Método de pago no disponible'; end if;
 if length(coalesce(line->>'reference',''))>60 or (method.requires_reference and nullif(trim(line->>'reference'),'') is null)
 then raise exception 'Referencia inválida'; end if;
 if coalesce(line->>'reference','') ~ '^[0-9][0-9 -]{11,}[0-9]$'
 then raise exception 'Usa una referencia de operación sin números completos de cuentas o tarjetas'; end if;
 amount:=amount+nuvora_private.billing_money(line->>'amount');
 end loop;
 if amount>available then raise exception 'El importe supera el saldo'; end if;
 num:=nuvora_private.billing_number(shop,'internal_receipt','REC');
 insert into public.payments(id,laundry_id,branch_id,customer_id,order_id,payment_number,amount,currency,status,paid_at,recorded_by,
 recorded_by_name_snapshot,idempotency_key,request_fingerprint,source)
 values(pid,shop,o.branch_id,o.customer_id,o.id,num,amount,curr,'confirmed',now(),actor,actor_name,request_key,fingerprint,'manual');
 for line in select value from jsonb_array_elements(methods) loop
 seq:=seq+1;
 insert into public.payment_items(payment_id,position,payment_method_id,method_name_snapshot,amount,reference)
 select pid,seq,m.id,m.name,nuvora_private.billing_money(line->>'amount'),nullif(trim(line->>'reference'),'')
 from public.payment_methods m where m.code=line->>'method' and m.active;
 end loop;
 if (select sum(i.amount) from public.payment_items i where i.payment_id=pid) is distinct from amount then raise exception 'Desglose inconsistente'; end if;
 if target is not null then
 insert into public.payment_allocations(payment_id,invoice_id,laundry_id,branch_id,customer_id,currency,amount,applied_by)
 values(pid,target,shop,o.branch_id,o.customer_id,curr,amount,actor); end if;
 receipt:=jsonb_build_object('id',pid,'number',num,'paid_at',now(),'order',o.id,'invoice',inv.invoice_number,'advance',target is null,
 'issuer',owner_name,'branch',branch_name,'customer',customer_name,'actor',actor_name,'currency',curr,'amount',amount,
 'applied',case when target is null then 0 else amount end,'balance_after',available-amount,
 'accumulated',coalesce(inv.total,o.total)-nuvora_private.invoice_credits(inv.id)-available+amount,'methods',(select jsonb_agg(jsonb_build_object('name',i.method_name_snapshot,
 'amount',i.amount,'reference_suffix',right(i.reference,4)) order by i.position) from public.payment_items i where i.payment_id=pid));
 insert into public.payment_receipts values(pid,receipt) returning snapshot into receipt;
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,pid,'payment_confirmed',actor);
 return receipt;
end $$;
