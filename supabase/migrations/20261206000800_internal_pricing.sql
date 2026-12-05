create table public.taxes(
 id uuid primary key default gen_random_uuid(),laundry_id uuid not null references public.laundries,
 code text not null,name text not null,rate numeric(7,4) not null check(rate between 0 and 100),
 effective_from date not null,effective_to date,active boolean not null default true,
 check(effective_to is null or effective_to>=effective_from),unique(laundry_id,id),unique(laundry_id,code,effective_from)
);
create table public.service_tax_rules(
 laundry_id uuid not null,service_id uuid not null,tax_id uuid,classification text not null check(classification in ('taxable','exempt','not_subject')),
 included boolean not null default false,primary key(laundry_id,service_id),
 foreign key(laundry_id,service_id) references public.services(laundry_id,id),foreign key(laundry_id,tax_id) references public.taxes(laundry_id,id),
 check((classification='taxable')=(tax_id is not null)),check(not included or classification='taxable')
);
create table public.invoice_item_taxes(
 invoice_item_id uuid primary key references public.invoice_items,tax_id uuid references public.taxes,
 classification text not null,tax_code_snapshot text,tax_name_snapshot text,tax_rate_snapshot numeric(7,4),
 included boolean not null,taxable_amount numeric(16,2) not null,tax_amount numeric(16,2) not null
);
create table public.invoice_discounts(
 id uuid primary key default gen_random_uuid(),invoice_id uuid not null references public.invoices,invoice_item_id uuid,
 kind text not null check(kind in ('fixed','percent')),value numeric(16,2) not null check(value>0 and value<>'NaN'),
 applied_amount numeric(16,2) not null check(applied_amount>=0),reason text not null check(length(trim(reason)) between 3 and 500),
 authorized_by uuid not null,created_at timestamptz not null default now(),
 foreign key(invoice_id,invoice_item_id) references public.invoice_items(invoice_id,id),
 unique nulls not distinct(invoice_id,invoice_item_id)
);
alter table public.taxes enable row level security;
alter table public.service_tax_rules enable row level security;
alter table public.invoice_item_taxes enable row level security;
alter table public.invoice_discounts enable row level security;
revoke all on public.taxes,public.service_tax_rules,public.invoice_item_taxes,public.invoice_discounts from public,anon,authenticated;
-- The quote price may include tax. Keep the original line gross; subtract embedded tax exactly once.
alter table public.invoice_items add column embedded_tax numeric(16,2) not null default 0 check(embedded_tax>=0 and embedded_tax<=tax_amount);
do $$ declare c text;
begin
 select conname into strict c from pg_constraint where conrelid='public.invoice_items'::regclass and contype='c'
 and pg_get_constraintdef(oid) like '%gross_amount%unit_price%';
 execute format('alter table public.invoice_items drop constraint %I',c);
end $$;
alter table public.invoice_items add check(gross_amount=round(quantity*unit_price,2) and discount_amount between 0 and gross_amount
 and taxable_amount between 0 and gross_amount and tax_amount>=0 and tax_amount<>'NaN' and total=gross_amount-discount_amount-embedded_tax+tax_amount);
create function nuvora_private.reprice_draft(iid uuid) returns void language plpgsql set search_path='' as $$
declare inv public.invoices; g public.invoice_discounts;base numeric;general numeric;asof date:=(now() at time zone 'America/Santo_Domingo')::date;
begin
 select * into strict inv from public.invoices where id=iid and status='draft' for update;
 update public.invoice_discounts d set applied_amount=case when kind='fixed' then value else round(i.gross_amount*value/100,2) end
 from public.invoice_items i where d.invoice_id=iid and d.invoice_item_id=i.id;
 if exists(select from public.invoice_discounts d join public.invoice_items i on i.id=d.invoice_item_id
 where d.invoice_id=iid and (d.applied_amount>i.gross_amount or (d.kind='percent' and d.value>100))) then raise exception 'Descuento de línea excesivo'; end if;
 select sum(i.gross_amount-coalesce(d.applied_amount,0)) into base from public.invoice_items i left join public.invoice_discounts d on d.invoice_item_id=i.id where i.invoice_id=iid;
 select * into g from public.invoice_discounts where invoice_id=iid and invoice_item_id is null;
 general:=case when g.id is null then 0 when g.kind='fixed' then g.value else round(base*g.value/100,2) end;
 if general>base or (g.kind='percent' and g.value>100) then raise exception 'Descuento general excesivo'; end if;
 update public.invoice_discounts set applied_amount=general where id=g.id;
 if exists(select from public.invoice_items i join public.service_tax_rules r using(laundry_id,service_id) join public.taxes t on t.id=r.tax_id
 where i.invoice_id=iid and (not t.active or asof<t.effective_from or asof>t.effective_to)) then raise exception 'Impuesto fuera de vigencia'; end if;
 delete from public.invoice_item_taxes t using public.invoice_items i where t.invoice_item_id=i.id and i.invoice_id=iid;
 with amounts as (
 select i.*,coalesce(d.applied_amount,0) ld,i.gross_amount-coalesce(d.applied_amount,0) remaining
 from public.invoice_items i left join public.invoice_discounts d on d.invoice_item_id=i.id where i.invoice_id=iid),
 cumulative as (select a.*,sum(remaining) over(order by position) running from amounts a),
 split as (select c.*,ld+coalesce(round(general*running/nullif(base,0),2)-round(general*(running-remaining)/nullif(base,0),2),0) discount from cumulative c),
 calc as (select s.*,coalesce(r.included,false) included,r.classification,t.rate,s.gross_amount-s.discount price
 from split s left join public.service_tax_rules r using(laundry_id,service_id) left join public.taxes t on t.id=r.tax_id),
 taxed as (select c.*,case when rate is null then 0 when included then price-round(price/(1+rate/100),2) else round(price*rate/100,2) end tax from calc c)
 update public.invoice_items i set discount_amount=t.discount,tax_amount=t.tax,embedded_tax=case when t.included then t.tax else 0 end,
 taxable_amount=case when t.rate is null then 0 when t.included then t.price-t.tax else t.price end,
 total=t.price+case when t.included then 0 else t.tax end from taxed t where i.id=t.id;
 insert into public.invoice_item_taxes select i.id,t.id,coalesce(r.classification,'unconfigured'),t.code,t.name,t.rate,
 coalesce(r.included,false),i.taxable_amount,i.tax_amount from public.invoice_items i left join public.service_tax_rules r using(laundry_id,service_id)
 left join public.taxes t on t.id=r.tax_id where i.invoice_id=iid;
 update public.invoices set subtotal=s.subtotal,discount_total=s.discount,tax_total=s.tax,total=s.total,updated_at=now()
 from (select sum(gross_amount-embedded_tax) subtotal,sum(discount_amount) discount,sum(tax_amount) tax,sum(total) total from public.invoice_items where invoice_id=iid) s
 where id=iid;
end $$;
revoke all on function nuvora_private.reprice_draft(uuid) from public,anon,authenticated;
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
 issuer_snapshot=jsonb_build_object('name',l.name,'branch',b.name,'tax_id',s.tax_id,'address',coalesce(b.address,s.address),'phone',coalesce(b.phone,s.phone),'email',s.email)
 from public.customers c,public.branches b,public.laundries l left join public.store_settings s on s.laundry_id=l.id
 where invoices.id=iid and c.id=o.customer_id and b.id=o.branch_id and l.id=shop;
 insert into public.payment_allocations(payment_id,invoice_id,laundry_id,branch_id,customer_id,currency,amount,applied_by)
 select p.id,iid,shop,o.branch_id,o.customer_id,p.currency,nuvora_private.net_payment(p),actor from public.payments p where p.order_id=o.id and p.status='confirmed' and nuvora_private.net_payment(p)>0;
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,iid,'invoice_issued',actor);
 return num;
end $$;
