-- Internal documents only. Direct API access stays closed pending the transactional RPCs.
create table public.document_types (
 id uuid primary key default gen_random_uuid(), code text not null unique, name text not null,
 country_code text not null default 'DO', is_fiscal boolean not null default false,
 active boolean not null default true, check (not is_fiscal or not active)
);
insert into public.document_types(code,name) values
 ('internal_invoice','Factura interna'),('internal_receipt','Recibo de pago'),('internal_credit','Nota de crédito interna');
create table public.document_sequences (
 id uuid primary key default gen_random_uuid(), laundry_id uuid not null references public.laundries,
 document_type_id uuid not null references public.document_types, prefix text not null,
 next_number bigint not null default 1 check(next_number>0), active boolean not null default true,
 unique(laundry_id,document_type_id)
);
create table public.payment_methods (
 id uuid primary key default gen_random_uuid(), code text not null unique, name text not null,
 requires_reference boolean not null default false, active boolean not null default true,
 created_at timestamptz not null default now()
);
insert into public.payment_methods(code,name,requires_reference,active) values
 ('cash','Efectivo',false,true),('debit','Tarjeta de débito',false,true),
 ('credit','Tarjeta de crédito',false,true),('transfer','Transferencia',true,true),
 ('card','Tarjeta histórica',false,false),('wallet','Billetera histórica',false,false);
alter table public.orders add unique(laundry_id,branch_id,customer_id,id);
create table public.invoices (
 id uuid primary key default gen_random_uuid(), laundry_id uuid not null, branch_id uuid not null,
 customer_id uuid not null, order_id uuid not null, document_type_id uuid not null references public.document_types,
 invoice_number text, status text not null default 'draft' check(status in ('draft','issued','voided')),
 currency text not null check(currency ~ '^[A-Z]{3}$'), issued_at timestamptz, due_at date,
 payment_condition text not null check(payment_condition in ('cash','credit')), issued_by uuid,
 customer_name_snapshot text, customer_tax_id_snapshot text, customer_address_snapshot text, issuer_snapshot jsonb,
 subtotal numeric(16,2) not null default 0, discount_total numeric(16,2) not null default 0,
 tax_total numeric(16,2) not null default 0,total numeric(16,2) not null default 0,
 notes text,revision bigint not null default 0,created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 foreign key(laundry_id,branch_id,customer_id,order_id) references public.orders(laundry_id,branch_id,customer_id,id),
 unique(laundry_id,document_type_id,invoice_number),unique(id,laundry_id,branch_id,customer_id,currency),
 unique(id,laundry_id,order_id),
 check(subtotal between 0 and 99999999999999.99 and discount_total between 0 and subtotal and tax_total between 0 and 99999999999999.99 and total=subtotal-discount_total+tax_total),
 check((status='draft' and invoice_number is null and issued_at is null) or
 (status<>'draft' and invoice_number is not null and issued_at is not null and issued_by is not null and issuer_snapshot is not null and customer_name_snapshot is not null))
);
create unique index invoices_one_current_order on public.invoices(order_id) where status in ('draft','issued');
create table public.invoice_items (
 id uuid primary key default gen_random_uuid(),invoice_id uuid not null,laundry_id uuid not null,order_id uuid not null,
 position integer not null check(position>0),order_position integer,service_id uuid,description_snapshot text not null,
 unit_snapshot text not null,quantity numeric(12,3) not null check(quantity>0 and quantity<>'NaN'),
 unit_price numeric(16,2) not null check(unit_price>=0 and unit_price<>'NaN'),gross_amount numeric(16,2) not null,
 discount_amount numeric(16,2) not null default 0,taxable_amount numeric(16,2) not null,tax_amount numeric(16,2) not null,total numeric(16,2) not null,
 unique(invoice_id,position),unique(invoice_id,id),
 foreign key(invoice_id,laundry_id,order_id) references public.invoices(id,laundry_id,order_id),
 foreign key(order_id,order_position) references public.order_items(order_id,position),
 foreign key(laundry_id,service_id) references public.services(laundry_id,id),
 check(gross_amount=round(quantity*unit_price,2) and discount_amount between 0 and gross_amount and taxable_amount between 0 and gross_amount and tax_amount>=0 and tax_amount<>'NaN' and total=gross_amount-discount_amount+tax_amount)
);
create table public.payments (
 id uuid primary key default gen_random_uuid(), laundry_id uuid not null, branch_id uuid not null,customer_id uuid not null,
 order_id uuid,payment_number text not null,amount numeric(16,2) not null check(amount>0 and amount<>'NaN'),
 currency text not null check(currency ~ '^[A-Z]{3}$'),status text not null check(status in ('confirmed','voided')),
 paid_at timestamptz not null, recorded_by uuid,recorded_by_name_snapshot text,
 idempotency_key uuid not null,request_fingerprint text not null,source text not null check(source in ('manual','legacy')),
 legacy_order_id uuid,notes text,created_at timestamptz not null default now(),
 foreign key(laundry_id,branch_id) references public.branches(laundry_id,id),
 foreign key(laundry_id,customer_id) references public.customers(laundry_id,id),
 foreign key(laundry_id,branch_id,customer_id,order_id) references public.orders(laundry_id,branch_id,customer_id,id),
 unique(laundry_id,idempotency_key),unique(laundry_id,payment_number),unique(legacy_order_id),
 unique(id,laundry_id,branch_id,customer_id,currency),
 check((source='manual' and recorded_by is not null and legacy_order_id is null) or
 (source='legacy' and legacy_order_id is not null and order_id is not null and legacy_order_id=order_id))
);
create table public.payment_items (
 id uuid primary key default gen_random_uuid(),payment_id uuid not null references public.payments,
 position integer not null check(position>0),payment_method_id uuid not null references public.payment_methods,
 method_name_snapshot text not null,amount numeric(16,2) not null check(amount>0 and amount<>'NaN'),
 reference text,created_at timestamptz not null default now(),unique(payment_id,position)
);
create table public.payment_allocations (
 id uuid primary key default gen_random_uuid(),payment_id uuid not null,invoice_id uuid not null,
 laundry_id uuid not null,branch_id uuid not null,customer_id uuid not null,currency text not null,
 amount numeric(16,2) not null check(amount>0 and amount<>'NaN'),applied_at timestamptz not null default now(),applied_by uuid not null,
 foreign key(payment_id,laundry_id,branch_id,customer_id,currency) references public.payments(id,laundry_id,branch_id,customer_id,currency),
 foreign key(invoice_id,laundry_id,branch_id,customer_id,currency) references public.invoices(id,laundry_id,branch_id,customer_id,currency)
);
create index allocations_invoice on public.payment_allocations(invoice_id);
create index allocations_payment on public.payment_allocations(payment_id);
create index payments_branch_day on public.payments(laundry_id,branch_id,paid_at desc,id);
do $$ declare relation text;
begin
 foreach relation in array array['document_types','document_sequences','payment_methods','invoices','invoice_items','payments','payment_items','payment_allocations'] loop
 execute format('alter table public.%I enable row level security',relation);
 execute format('revoke all on public.%I from public, anon, authenticated',relation);
 end loop;
end $$;
