-- Internal ledger. The cutover migration will grant access after legacy reconciliation.
create table public.payment_receipts(
 payment_id uuid primary key references public.payments, snapshot jsonb not null check(jsonb_typeof(snapshot)='object')
);
create table public.payment_voids(
 payment_id uuid primary key references public.payments, voided_by uuid not null,
 voided_at timestamptz not null default now(), reason text not null check(length(trim(reason)) between 3 and 500)
);
create table public.payment_allocation_reversals(
 id uuid primary key default gen_random_uuid(),allocation_id uuid not null references public.payment_allocations,
 amount numeric(16,2) not null check(amount>0 and amount<>'NaN'), actor uuid not null,
 reason text not null, created_at timestamptz not null default now()
);
create table public.billing_events(
 id bigint generated always as identity primary key,laundry_id uuid not null,branch_id uuid not null,
 entity_id uuid not null,action text not null,actor uuid not null,occurred_at timestamptz not null default now(),
 foreign key(laundry_id,branch_id) references public.branches(laundry_id,id)
);
do $$ declare t text;begin
 foreach t in array array['payment_receipts','payment_voids','payment_allocation_reversals','billing_events'] loop
 execute format('alter table public.%I enable row level security',t);
 execute format('revoke all on public.%I from public,anon,authenticated',t);
 end loop;
end $$;
create function nuvora_private.billing_actor(shop uuid,branch uuid,correction boolean default false)
returns uuid language plpgsql stable security definer set search_path='' as $$
declare role public.staff_role:=public.my_role(shop);
begin
 if auth.uid() is null or role is null or role not in ('owner','manager','cashier') or
 (correction and role='cashier') or not coalesce(nuvora_private.branch_access(shop,branch),false) then
 raise exception 'Sin permiso para esta operación' using errcode='42501'; end if;
 return auth.uid();
end $$;
create function nuvora_private.billing_number(shop uuid,code text,prefix text)
returns text language plpgsql set search_path='' as $$
declare assigned bigint; label text;
begin
 insert into public.document_sequences(laundry_id,document_type_id,prefix,next_number)
 select shop,d.id,$3,2 from public.document_types d where d.code=$2 and d.active and not d.is_fiscal
 on conflict(laundry_id,document_type_id) do update set next_number=public.document_sequences.next_number+1
 where public.document_sequences.active
 returning next_number-1,public.document_sequences.prefix into strict assigned,label;
 return label||'-'||lpad(assigned::text,greatest(6,length(assigned::text)), '0');
end $$;
create function nuvora_private.billing_applied(invoice uuid)
returns numeric language sql stable set search_path='' as $$
 select coalesce(sum(a.amount-coalesce((select sum(r.amount) from public.payment_allocation_reversals r where r.allocation_id=a.id),0)),0)
 from public.payment_allocations a join public.payments p on p.id=a.payment_id where a.invoice_id=invoice and p.status='confirmed'
$$;
create function nuvora_private.billing_money(value text) returns numeric language plpgsql immutable set search_path='' as $$
begin
 if value is null or value !~ '^[0-9]{1,14}([.][0-9]{1,2})?$' or value::numeric<=0 then
 raise exception 'Importe inválido'; end if;
 return value::numeric;
end $$;
create function nuvora_private.collect_order(shop uuid,order_key uuid,target uuid,methods jsonb,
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
 select o.total-coalesce(sum(p.amount),0) into available from public.payments p where p.order_id=o.id and p.status='confirmed';
 else
 select * into strict inv from public.invoices where id=target and order_id=o.id and status='issued' for update;
 available:=inv.total-nuvora_private.billing_applied(inv.id);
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
 'accumulated',coalesce(inv.total,o.total)-available+amount,'methods',(select jsonb_agg(jsonb_build_object('name',i.method_name_snapshot,
 'amount',i.amount,'reference_suffix',right(i.reference,4)) order by i.position) from public.payment_items i where i.payment_id=pid));
 insert into public.payment_receipts values(pid,receipt);
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,pid,'payment_confirmed',actor);
 return receipt;
end $$;
revoke all on function nuvora_private.billing_actor(uuid,uuid,boolean),nuvora_private.billing_number(uuid,text,text),
 nuvora_private.billing_money(text),nuvora_private.billing_applied(uuid),
 nuvora_private.collect_order(uuid,uuid,uuid,jsonb,numeric,uuid) from public,anon,authenticated;
