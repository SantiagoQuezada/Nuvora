create table public.credit_notes(
 id uuid primary key default gen_random_uuid(), invoice_id uuid not null references public.invoices,
 laundry_id uuid not null, branch_id uuid not null,customer_id uuid not null,currency text not null,
 document_number text not null, reason text not null check(length(trim(reason)) between 3 and 500),
 total numeric(16,2) not null check(total>0 and total<>'NaN'), tax_total numeric(16,2) not null check(tax_total between 0 and total),
 issued_by uuid not null,issued_at timestamptz not null default now(), request_key uuid not null, fingerprint text not null,
 unique(laundry_id,request_key),unique(laundry_id,document_number),unique(invoice_id,id),
 foreign key(invoice_id,laundry_id,branch_id,customer_id,currency) references public.invoices(id,laundry_id,branch_id,customer_id,currency)
);
create table public.credit_note_items(
 id uuid primary key default gen_random_uuid(),invoice_id uuid not null,credit_note_id uuid not null,invoice_item_id uuid not null,
 description_snapshot text not null,net_amount numeric(16,2) not null,tax_amount numeric(16,2) not null,total numeric(16,2) not null,
 check(net_amount>=0 and tax_amount>=0 and total=net_amount+tax_amount and total>0 and total<>'NaN'),
 unique(credit_note_id,invoice_item_id),foreign key(invoice_id,credit_note_id) references public.credit_notes(invoice_id,id),
 foreign key(invoice_id,invoice_item_id) references public.invoice_items(invoice_id,id)
);
alter table public.payment_items add unique(payment_id,id);
create table public.refunds(
 id uuid primary key default gen_random_uuid(),payment_id uuid not null,payment_item_id uuid not null,
 laundry_id uuid not null,branch_id uuid not null,customer_id uuid not null,currency text not null,
 amount numeric(16,2) not null check(amount>0 and amount<>'NaN'),reason text not null check(length(trim(reason)) between 3 and 500),
 reference text not null check(length(trim(reference)) between 1 and 60),refunded_by uuid not null,refunded_at timestamptz not null default now(),
 request_key uuid not null,fingerprint text not null,unique(laundry_id,request_key),
 foreign key(payment_id,payment_item_id) references public.payment_items(payment_id,id),
 foreign key(payment_id,laundry_id,branch_id,customer_id,currency) references public.payments(id,laundry_id,branch_id,customer_id,currency)
);
create index credit_lines_original on public.credit_note_items(invoice_item_id);
create index refunds_original on public.refunds(payment_id,payment_item_id);
alter table public.credit_notes enable row level security;
alter table public.credit_note_items enable row level security;
alter table public.refunds enable row level security;
revoke all on public.credit_notes,public.credit_note_items,public.refunds from public,anon,authenticated;

create function nuvora_private.net_allocation(a public.payment_allocations) returns numeric language sql stable set search_path='' as $$
 select a.amount-coalesce((select sum(amount) from public.payment_allocation_reversals where allocation_id=a.id),0)
$$;
create function nuvora_private.net_payment(p public.payments) returns numeric language sql stable set search_path='' as $$
 select case when p.status='confirmed' then p.amount-coalesce((select sum(amount) from public.refunds where payment_id=p.id),0) else 0 end
$$;
create function nuvora_private.invoice_credits(iid uuid) returns numeric language sql stable set search_path='' as $$
 select coalesce(sum(total),0) from public.credit_notes where invoice_id=iid
$$;
-- A correction addresses one original line. Multiple corrections may refer to the same line.
create function nuvora_private.credit_line(shop uuid,iid uuid,line_key uuid,value text,why text,request_key uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare inv public.invoices; item public.invoice_items; actor uuid; amount numeric:=nuvora_private.billing_money(value);
 prior numeric;prior_tax numeric;component numeric;excess numeric;entry public.payment_allocations;
 release numeric;cid uuid:=gen_random_uuid();finger text;previous public.credit_notes;
begin
 select * into strict inv from public.invoices where laundry_id=shop and id=iid;
 actor:=nuvora_private.billing_actor(shop,inv.branch_id,true);
 perform 1 from public.orders where id=inv.order_id for update;
 select * into strict inv from public.invoices where id=iid and status='issued' for update;
 finger:=jsonb_build_array(iid,line_key,amount,trim(why),actor)::text;
 perform pg_advisory_xact_lock(hashtextextended(shop::text||request_key::text,0));
 select * into previous from public.credit_notes c where c.laundry_id=shop and c.request_key=$6;
 if found then
 if previous.fingerprint<>finger then raise exception 'Clave de operación reutilizada'; end if;
 return previous.id; end if;
 select * into strict item from public.invoice_items where invoice_id=iid and id=line_key;
 select coalesce(sum(total),0),coalesce(sum(tax_amount),0) into prior,prior_tax from public.credit_note_items where invoice_item_id=line_key;
 if prior+amount>item.total then raise exception 'El crédito supera el importe de la línea'; end if;
 component:=round(item.tax_amount*(prior+amount)/item.total,2)-prior_tax;
 insert into public.credit_notes(id,invoice_id,laundry_id,branch_id,customer_id,currency,document_number,reason,total,tax_total,issued_by,request_key,fingerprint)
 values(cid,iid,shop,inv.branch_id,inv.customer_id,inv.currency,nuvora_private.billing_number(shop,'internal_credit','NC'),trim(why),amount,component,actor,request_key,finger);
 insert into public.credit_note_items(invoice_id,credit_note_id,invoice_item_id,description_snapshot,net_amount,tax_amount,total)
 values(iid,cid,line_key,item.description_snapshot,amount-component,component,amount);
 excess:=nuvora_private.billing_applied(iid)+nuvora_private.invoice_credits(iid)-inv.total;
 for entry in select a.* from public.payment_allocations a join public.payments p on p.id=a.payment_id
 where a.invoice_id=iid and p.status='confirmed' order by a.applied_at desc,a.id desc for update of a loop
 exit when excess<=0;
 release:=least(nuvora_private.net_allocation(entry),excess);
 if release>0 then
 insert into public.payment_allocation_reversals(allocation_id,amount,actor,reason) values(entry.id,release,actor,'Nota de crédito '||cid);
 excess:=excess-release; end if;
 end loop;
 if excess>0 then raise exception 'No se pudo liberar el saldo a favor'; end if;
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,inv.branch_id,cid,'credit_issued',actor);
 return cid;
end $$;

create function nuvora_private.refund_item(shop uuid,pid uuid,item_key uuid,value text,why text,evidence text,request_key uuid)
returns uuid language plpgsql security definer set search_path='' as $$
declare p public.payments; item public.payment_items;actor uuid; amount numeric:=nuvora_private.billing_money(value);
 finger text;previous public.refunds;available numeric;rid uuid:=gen_random_uuid();
begin
 select * into strict p from public.payments where id=pid and laundry_id=shop;
 actor:=nuvora_private.billing_actor(shop,p.branch_id,true);
 perform 1 from public.orders where id=p.order_id for update;
 select * into strict p from public.payments where id=pid for update;
 finger:=jsonb_build_array(pid,item_key,amount,trim(why),trim(evidence),actor)::text;
 perform pg_advisory_xact_lock(hashtextextended(shop::text||request_key::text,0));
 select * into previous from public.refunds r where r.laundry_id=shop and r.request_key=$7;
 if found then
 if previous.fingerprint<>finger then raise exception 'Clave de operación reutilizada'; end if;
 return previous.id; end if;
 if p.status<>'confirmed' or p.source='legacy' then raise exception 'Cobro no elegible'; end if;
 select * into strict item from public.payment_items where payment_id=pid and id=item_key;
 select nuvora_private.net_payment(p)-coalesce(sum(nuvora_private.net_allocation(a)),0) into available from public.payment_allocations a where a.payment_id=pid;
 if amount>available or amount>item.amount-(select coalesce(sum(r.amount),0) from public.refunds r where r.payment_item_id=item_key)
 then raise exception 'La devolución supera los fondos disponibles'; end if;
 insert into public.refunds(id,payment_id,payment_item_id,laundry_id,branch_id,customer_id,currency,amount,reason,reference,refunded_by,request_key,fingerprint)
 values(rid,pid,item_key,shop,p.branch_id,p.customer_id,p.currency,amount,trim(why),trim(evidence),actor,request_key,finger);
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,p.branch_id,rid,'payment_refunded',actor);
 return rid;
end $$;
revoke all on function nuvora_private.net_allocation(public.payment_allocations),nuvora_private.net_payment(public.payments),
 nuvora_private.invoice_credits(uuid),nuvora_private.credit_line(uuid,uuid,uuid,text,text,uuid),
 nuvora_private.refund_item(uuid,uuid,uuid,text,text,text,uuid) from public,anon,authenticated;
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
 if old.request_fingerprint<>fingerprint or old.recorded_by<>actor then raise exception 'Clave de operación reutilizada'; end if;
 return (select snapshot from public.payment_receipts where payment_id=old.id);
 end if;
 if o.status='cancelled' or o.paid_at is not null then raise exception 'Orden no disponible para cobro'; end if;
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
 if available is distinct from expected_balance then raise exception 'El saldo cambió. Actualiza el cobro.'; end if;
 if jsonb_typeof(methods) is distinct from 'array' or jsonb_array_length(methods) not between 1 and 12 then raise exception 'Selecciona los métodos de pago'; end if;
 for line in select value from jsonb_array_elements(methods) loop
 select * into strict method from public.payment_methods where code=line->>'method' and active;
 if length(coalesce(line->>'reference',''))>60 or (method.requires_reference and nullif(trim(line->>'reference'),'') is null)
 then raise exception 'Referencia inválida'; end if;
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
 insert into public.payment_receipts values(pid,receipt);
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,pid,'payment_confirmed',actor);
 return receipt;
end $$;

create or replace function nuvora_private.issue_invoice(shop uuid,order_key uuid,iid uuid)
returns text language plpgsql security definer set search_path='' as $$
declare o public.orders; inv public.invoices; actor uuid; advances numeric; num text;
begin
 select * into strict o from public.orders where id=order_key and laundry_id=shop for update;
 actor:=nuvora_private.billing_actor(shop,o.branch_id);
 select * into strict inv from public.invoices where id=iid and order_id=o.id for update;
 if inv.status='issued' then return inv.invoice_number; end if;
 if inv.status<>'draft' or o.status='cancelled' or o.paid_at is not null or o.revision<>inv.revision then raise exception 'El borrador necesita revisión'; end if;
 select coalesce(sum(nuvora_private.net_payment(p)),0) into advances from public.payments p where order_id=o.id and status='confirmed';
 if advances>inv.total then raise exception 'Resuelve el excedente del anticipo antes de emitir'; end if;
 num:=nuvora_private.billing_number(shop,'internal_invoice','FAC');
 update public.invoices set status='issued',invoice_number=num,issued_by=actor,issued_at=now(),updated_at=now(),
 customer_name_snapshot=c.name,customer_tax_id_snapshot=c.document_no,customer_address_snapshot=c.address,
 issuer_snapshot=jsonb_build_object('name',l.name,'branch',b.name,'tax_id',s.tax_id,'address',coalesce(b.address,s.address),'phone',coalesce(b.phone,s.phone),'email',s.email)
 from public.customers c,public.branches b,public.laundries l left join public.store_settings s on s.laundry_id=l.id
 where invoices.id=iid and c.id=o.customer_id and b.id=o.branch_id and l.id=shop;
 insert into public.payment_allocations(payment_id,invoice_id,laundry_id,branch_id,customer_id,currency,amount,applied_by)
 select p.id,iid,shop,o.branch_id,o.customer_id,p.currency,nuvora_private.net_payment(p),actor from public.payments p where p.order_id=o.id and p.status='confirmed' and nuvora_private.net_payment(p)>0;
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,iid,'invoice_issued',actor);
 return num;
end $$;

create or replace function nuvora_private.void_collection(shop uuid,pid uuid,reason text) returns void
language plpgsql security definer set search_path='' as $$
declare p public.payments;actor uuid;
begin
 select * into strict p from public.payments where id=pid and laundry_id=shop;
 actor:=nuvora_private.billing_actor(shop,p.branch_id,true);
 perform 1 from public.orders where id=p.order_id for update;
 select * into strict p from public.payments where id=pid for update;
 if p.status<>'confirmed' or p.source='legacy' or exists(select from public.refunds where payment_id=pid) then raise exception 'Cobro no anulable'; end if;
 insert into public.payment_voids(payment_id,voided_by,reason) values(pid,actor,trim(reason));
 insert into public.payment_allocation_reversals(allocation_id,amount,actor,reason)
 select a.id,nuvora_private.net_allocation(a),actor,trim(reason) from public.payment_allocations a where a.payment_id=pid and nuvora_private.net_allocation(a)>0;
 update public.payments set status='voided' where id=pid;
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,p.branch_id,pid,'payment_voided',actor);
end $$;
