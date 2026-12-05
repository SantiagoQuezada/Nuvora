-- Aggregate separate event streams; a payment split between methods contributes once.
create view nuvora_private.receivable_balances with (security_invoker=true) as
select i.id,i.laundry_id,i.branch_id,i.customer_id,i.order_id,i.currency,i.invoice_number,
 i.customer_name_snapshot,i.issued_at,i.due_at,i.total,
 nuvora_private.invoice_credits(i.id) as credited,nuvora_private.billing_applied(i.id) as applied,
 i.total-nuvora_private.invoice_credits(i.id)-nuvora_private.billing_applied(i.id) as balance
from public.invoices i where i.status='issued';

create view nuvora_private.financial_movements with (security_invoker=true) as
select laundry_id,branch_id,customer_id,currency,issued_at as occurred_at,'invoice'::text as kind,total as amount,id
 from public.invoices where status='issued'
union all select laundry_id,branch_id,customer_id,currency,issued_at,'credit_note',total,id from public.credit_notes
union all select laundry_id,branch_id,customer_id,currency,paid_at,'payment',amount,id from public.payments
union all select p.laundry_id,p.branch_id,p.customer_id,p.currency,v.voided_at,'payment_void',p.amount,p.id
 from public.payment_voids v join public.payments p on p.id=v.payment_id
union all select laundry_id,branch_id,customer_id,currency,refunded_at,'refund',amount,id from public.refunds;

create function nuvora_private.billing_daily(shop uuid,branch uuid,first_day date,last_day date,zone text default 'America/Santo_Domingo')
returns table(day date,currency text,billed numeric,credited numeric,net_billed numeric,received numeric,
 voided numeric,refunded numeric,net_received numeric,payment_count bigint)
language plpgsql stable security definer set search_path='' as $$
begin
 perform nuvora_private.billing_actor(shop,branch,false);
 if first_day is null or last_day is null or last_day<first_day or last_day-first_day>366 then raise exception 'Período inválido'; end if;
 return query with totals as (
 select (m.occurred_at at time zone zone)::date d,m.currency c,
 coalesce(sum(m.amount) filter(where kind='invoice'),0) b,coalesce(sum(m.amount) filter(where kind='credit_note'),0) cr,
 coalesce(sum(m.amount) filter(where kind='payment'),0) p,coalesce(sum(m.amount) filter(where kind='payment_void'),0) v,
 coalesce(sum(m.amount) filter(where kind='refund'),0) r,count(*) filter(where kind='payment') n
 from nuvora_private.financial_movements m where m.laundry_id=shop and m.branch_id=branch
 and m.occurred_at>=first_day::timestamp at time zone zone and m.occurred_at<(last_day+1)::timestamp at time zone zone
 group by 1,2)
 select d,c,b,cr,b-cr,p,v,r,p-v-r,n from totals order by d,c;
end $$;
revoke all on function nuvora_private.billing_daily(uuid,uuid,date,date,text) from public,anon,authenticated;

-- Caller must reconcile currency provenance before invoking in a cutover.
create function nuvora_private.import_legacy_payments(shop uuid,verified_currency text)
returns integer language plpgsql security definer set search_path='' as $$
declare o public.orders; method public.payment_methods; pid uuid; num text; total_count integer:=0;
begin
 if not exists(select from public.laundries where id=shop and currency=verified_currency) then raise exception 'Moneda sin verificar'; end if;
 for o in select * from public.orders where laundry_id=shop and paid_at is not null order by paid_at,id for update loop
 if exists(select from public.payments where legacy_order_id=o.id) then
 if not exists(select from public.payments p join public.payment_items i on i.payment_id=p.id join public.payment_methods m on m.id=i.payment_method_id
 where p.legacy_order_id=o.id and p.amount=o.total and p.currency=verified_currency and p.paid_at=o.paid_at and p.branch_id=o.branch_id
 and m.code=o.payment_method and i.amount=o.total) then raise exception 'El registro histórico difiere del pago importado'; end if;
 continue; end if;
 if o.total<=0 or o.branch_id is null then raise exception 'Orden histórica con datos incompletos: %',o.id; end if;
 select * into strict method from public.payment_methods where code=o.payment_method;
 pid:=gen_random_uuid();num:=nuvora_private.billing_number(shop,'internal_receipt','REC');
 insert into public.payments(id,laundry_id,branch_id,customer_id,order_id,payment_number,amount,currency,status,paid_at,idempotency_key,
 request_fingerprint,source,legacy_order_id)
 values(pid,shop,o.branch_id,o.customer_id,o.id,num,o.total,verified_currency,'confirmed',o.paid_at,o.id,'legacy:'||o.id,'legacy',o.id);
 insert into public.payment_items(payment_id,position,payment_method_id,method_name_snapshot,amount)
 values(pid,1,method.id,method.name,o.total);
 insert into public.payment_receipts(payment_id,snapshot) values(pid,jsonb_build_object('id',pid,'number',num,
 'source','legacy','historical_document',false,'order',o.id,'paid_at',o.paid_at,'currency',verified_currency,'amount',o.total,
 'methods',jsonb_build_array(jsonb_build_object('name',method.name,'amount',o.total))));
 total_count:=total_count+1;
 end loop;
 return total_count;
end $$;
revoke all on function nuvora_private.import_legacy_payments(uuid,text) from public,anon,authenticated;
