-- Enable only in an isolated tenant after reconciling its legacy payments.
create table nuvora_private.billing_enabled(laundry_id uuid primary key references public.laundries);
revoke all on nuvora_private.billing_enabled from public,anon,authenticated;
create function nuvora_private.billing_scope(shop uuid,branch uuid) returns void language plpgsql stable set search_path='' as $$
begin
 if not exists(select from nuvora_private.billing_enabled where laundry_id=shop) then raise exception 'Facturación pendiente de habilitación'; end if;
 perform nuvora_private.billing_actor(shop,branch,false);
end $$;

create function nuvora_private.bill_operations(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ord public.orders;inv public.invoices;pid uuid;key uuid;report jsonb;iid uuid;outcome jsonb;actor uuid;term text;page integer;
begin
 perform nuvora_private.billing_scope(shop,branch);
 actor:=auth.uid();
 term:=left(trim(coalesce(payload->>'search','')),100);
 page:=greatest(0,least(coalesce((payload->>'page')::integer,0),100000));
 if command='orders' then
 select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc,q.id),'[]') into outcome from (
 select o.id,o.created_at,o.revision,o.total provisional,c.name customer,i.id invoice,i.invoice_number,i.status,
 i.total invoice_total,i.due_at,coalesce(b.balance,o.total-coalesce(adv.paid,0)) balance,coalesce(adv.paid,0) received
 from public.orders o join public.customers c on c.id=o.customer_id
 left join public.invoices i on i.order_id=o.id and i.status in ('draft','issued')
 left join nuvora_private.receivable_balances b on b.id=i.id
 left join lateral (select sum(nuvora_private.net_payment(p)) paid from public.payments p where p.order_id=o.id) adv on true
 where o.laundry_id=shop and o.branch_id=$2 and o.status<>'cancelled' and o.paid_at is null
 and (term='' or c.name ilike '%'||term||'%' or o.id::text ilike '%'||term||'%' or i.invoice_number ilike '%'||term||'%')
 order by o.created_at desc,o.id limit 25 offset page*25) q;
 return outcome;
 elsif command='history' then
 select coalesce(jsonb_agg(to_jsonb(q) order by q.paid_at desc,q.id),'[]') into outcome from (
 select p.id,p.payment_number,p.paid_at,p.amount,p.currency,p.status,c.name customer,p.recorded_by_name_snapshot actor,
 (select count(*) from public.payment_items pi where pi.payment_id=p.id) methods
 from public.payments p join public.customers c on c.id=p.customer_id where p.laundry_id=shop and p.branch_id=$2
 and (term='' or c.name ilike '%'||term||'%' or p.payment_number ilike '%'||term||'%' or p.order_id::text ilike '%'||term||'%')
 order by p.paid_at desc,p.id limit 25 offset page*25) q;
 return outcome;
 elsif command='receivables' then
 select coalesce(jsonb_agg(to_jsonb(q) order by q.due_at nulls last,q.id),'[]') into outcome from (
 select b.*,greatest(0,(now() at time zone 'America/Santo_Domingo')::date-due_at) overdue_days from nuvora_private.receivable_balances b
 where b.laundry_id=shop and b.branch_id=$2 and b.balance>0 and (term='' or b.customer_name_snapshot ilike '%'||term||'%' or b.invoice_number ilike '%'||term||'%')
 order by b.due_at nulls last,b.id limit 25 offset page*25) q;
 return outcome;
 elsif command='receipt' then
 select r.snapshot||jsonb_build_object('status',p.status,'voided_at',v.voided_at,'void_reason',v.reason) into strict outcome
 from public.payment_receipts r join public.payments p on p.id=r.payment_id left join public.payment_voids v on v.payment_id=p.id
 where p.laundry_id=shop and p.branch_id=$2 and p.id=(payload->>'payment')::uuid;
 return outcome;
 end if;
 select * into strict ord from public.orders where id=(payload->>'order')::uuid and laundry_id=shop and branch_id=$2;
 iid:=(payload->>'invoice')::uuid;
 if iid is not null then select * into strict inv from public.invoices where id=iid and order_id=ord.id; end if;
 case command
 when 'draft' then
 iid:=nuvora_private.prepare_invoice(shop,ord.id,(payload->>'revision')::int,payload->>'condition',(payload->>'due')::date);
 perform nuvora_private.reprice_draft(iid);
 return to_jsonb(iid);
 when 'issue' then
 return to_jsonb(nuvora_private.issue_invoice(shop,ord.id,iid));
 when 'invoice' then
 if iid is null then raise exception 'Selecciona la factura'; end if;
 return to_jsonb(inv)||jsonb_build_object('lines',(select jsonb_agg(to_jsonb(i) order by position) from public.invoice_items i where invoice_id=iid));
 when 'collect' then
 return nuvora_private.collect_order(shop,ord.id,iid,payload->'methods',(payload->>'balance')::numeric,(payload->>'key')::uuid);
 else raise exception 'Operación desconocida';
 end case;
end $$;
create function public.internal_billing(shop uuid,branch uuid,command text,payload jsonb default '{}') returns jsonb
language sql security invoker set search_path='' as $$select nuvora_private.bill_operations(shop,branch,command,payload)$$;
revoke all on function nuvora_private.billing_scope(uuid,uuid),nuvora_private.bill_operations(uuid,uuid,text,jsonb),public.internal_billing(uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function nuvora_private.bill_operations(uuid,uuid,text,jsonb),public.internal_billing(uuid,uuid,text,jsonb) to authenticated;
-- Refuse the legacy single-payment write as soon as a tenant enters the new ledger.
create function nuvora_private.reject_legacy_settlement() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select from nuvora_private.billing_enabled where laundry_id=new.laundry_id) and
 (new.paid_at is not null or new.payment_method is not null) then
 if tg_op='INSERT' then raise exception 'Utiliza Facturación para registrar el cobro'; end if;
 if (old.paid_at,old.payment_method) is distinct from (new.paid_at,new.payment_method) then
 raise exception 'Utiliza Facturación para registrar el cobro'; end if;
 end if;
 return new;
end $$;
revoke all on function nuvora_private.reject_legacy_settlement() from public,anon,authenticated;
create trigger reject_legacy_settlement before insert or update of paid_at,payment_method on public.orders
for each row execute function nuvora_private.reject_legacy_settlement();
