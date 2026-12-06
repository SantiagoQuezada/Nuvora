create view nuvora_private.collection_candidates with (security_invoker=true) as
select o.id,o.order_number,o.laundry_id,o.branch_id,o.customer_id,o.created_at,o.due_at,o.revision,o.status as order_status,
  o.total as provisional,c.name as customer,r.id as invoice,r.invoice_number,
  coalesce(r.currency,l.currency) as currency,r.total as invoice_total,
  coalesce(r.balance,o.total-coalesce(a.received,0)) as balance,
  coalesce(a.received,0) as received,r.applied
from public.orders o join public.laundries l on l.id=o.laundry_id join public.customers c on c.id=o.customer_id
left join nuvora_private.receivable_balances r on r.order_id=o.id
left join lateral (
  select sum(nuvora_private.available_payment_funds(p)) received from public.payments p
  where p.order_id=o.id and p.currency=l.currency and p.status='confirmed' and p.source='manual'
) a on r.id is null
where o.status<>'cancelled' and o.paid_at is null;

create function nuvora_private.sales_billing(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  term text:=left(trim(coalesce(payload->>'search','')),100);
  start_day date:=(payload->>'from')::date;
  end_day date:=(payload->>'to')::date;
  today date:=(now() at time zone 'America/Santo_Domingo')::date;
  filter_state text:=payload->>'state';
  method_code text:=payload->>'method';
  offset_page integer:=greatest(0,least(coalesce((payload->>'page')::integer,0),100000))*25;
  output jsonb;
begin
  perform nuvora_private.billing_scope(shop,branch);
  if end_day<start_day then raise exception 'La fecha inicial debe ser anterior o igual a la final'; end if;
  if command='sales_metrics' then
    return (with cash as (
      select m.currency,
        coalesce(sum(m.amount) filter(where kind='payment'),0) as gross,
        coalesce(sum(m.amount) filter(where kind='payment_void'),0) as voided,
        coalesce(sum(m.amount) filter(where kind='refund'),0) as refunded
      from nuvora_private.financial_movements m where m.laundry_id=shop and m.branch_id=$2
        and m.occurred_at>=today::timestamp at time zone 'America/Santo_Domingo'
        and m.occurred_at<(today+1)::timestamp at time zone 'America/Santo_Domingo'
      group by m.currency
    ), debt as (
      select c.currency,count(*) as pending,
        count(*) filter(where coalesce(c.applied,c.received)>0) as partial,
        coalesce(sum(c.balance) filter(where c.invoice is not null),0) as invoiced,
        coalesce(sum(c.balance) filter(where c.invoice is null),0) as provisional
      from nuvora_private.collection_candidates c where c.laundry_id=shop and c.branch_id=$2 and c.balance>0 group by c.currency
    ), currencies as (
      select currency from public.laundries where id=shop union select currency from debt union select currency from cash
    )
    select jsonb_build_object('date',today,'currencies',jsonb_agg(jsonb_build_object(
      'currency',c.currency,'net',coalesce(gross-voided-refunded,0),'gross',coalesce(gross,0),
      'voided',coalesce(voided,0),'refunded',coalesce(refunded,0),'pending',coalesce(pending,0),
      'partial',coalesce(partial,0),'invoiced',coalesce(invoiced,0),'provisional',coalesce(provisional,0)) order by c.currency))
    from currencies c left join debt using(currency) left join cash using(currency));
  end if;
  if command='sales_history' then
    return (select coalesce(jsonb_agg(to_jsonb(q) order by q.paid_at desc,q.id),'[]'::jsonb) from (
      select p.id,p.payment_number,p.paid_at,p.amount,p.currency,p.status,p.source,
        coalesce(r.snapshot->>'customer',c.name) as customer,p.recorded_by_name_snapshot as actor,
        nuvora_private.net_payment(p) as net, coalesce((select sum(f.amount) from public.refunds f where f.payment_id=p.id),0) as refunded,
        (select string_agg(i.method_name_snapshot,', ' order by i.position) from public.payment_items i where i.payment_id=p.id) as method_names,
        (select count(*) from public.payment_items i where i.payment_id=p.id) as methods
      from public.payments p join public.customers c on c.id=p.customer_id
      left join public.payment_receipts r on r.payment_id=p.id left join public.orders o on o.id=p.order_id
      where p.laundry_id=shop and p.branch_id=$2
        and (term='' or coalesce(r.snapshot->>'customer',c.name) ilike '%'||term||'%' or p.payment_number ilike '%'||term||'%'
          or o.order_number ilike '%'||term||'%' or r.snapshot->>'invoice' ilike '%'||term||'%'
          or exists(select from public.payment_allocations a join public.invoices i on i.id=a.invoice_id
            where a.payment_id=p.id and i.invoice_number ilike '%'||term||'%'))
        and (start_day is null or p.paid_at>=start_day::timestamp at time zone 'America/Santo_Domingo')
        and (end_day is null or p.paid_at<(end_day+1)::timestamp at time zone 'America/Santo_Domingo')
        and (nullif(method_code,'') is null or exists(select from public.payment_items i join public.payment_methods m on m.id=i.payment_method_id
          where i.payment_id=p.id and m.code=method_code))
        and (nullif(filter_state,'') is null or case filter_state when 'refunded' then exists(select from public.refunds f where f.payment_id=p.id)
          when 'confirmed' then p.status='confirmed' and not exists(select from public.refunds f where f.payment_id=p.id)
          else p.status=filter_state end)
      order by p.paid_at desc,p.id limit 26 offset offset_page
    ) q);
  end if;
  with page as (
    select c.* from nuvora_private.collection_candidates c
    where c.laundry_id=shop and c.branch_id=$2 and c.balance>0
      and ((command='sales_due' and c.invoice is not null) or (command='sales_advance' and c.invoice is null))
      and (term='' or c.customer ilike '%'||term||'%' or c.order_number ilike '%'||term||'%' or c.id::text ilike '%'||term||'%' or c.invoice_number ilike '%'||term||'%')
      and (start_day is null or c.created_at>=start_day::timestamp at time zone 'America/Santo_Domingo')
      and (end_day is null or c.created_at<(end_day+1)::timestamp at time zone 'America/Santo_Domingo')
      and (nullif(filter_state,'') is null
        or (filter_state='partial' and coalesce(c.applied,c.received)>0)
        or (filter_state='unpaid' and coalesce(c.applied,c.received)=0))
    order by c.created_at desc,c.id limit 26 offset offset_page
  ), financial as (
    select row from jsonb_array_elements(nuvora_private.order_financial_statuses(shop,branch,
      array(select id from page))->'rows') as x(row)
  )
  select coalesce(jsonb_agg(to_jsonb(p)||jsonb_build_object('financial',f.row,
    'status',case when p.invoice is not null then 'issued' end) order by p.created_at desc,p.id),'[]'::jsonb)
    into output from page p left join financial f on f.row->>'id'=p.id::text;
  return output;
end $$;
revoke all on function nuvora_private.sales_billing(uuid,uuid,text,jsonb) from public,anon,authenticated;


create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command in ('collect','collect_batch','apply_funds','draft','draft_discard','draft_review','draft_discount',
    'draft_update_terms','issue','credit_line','refund_item','void_payment','tax_save','collection_status','collection_close') then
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
    when command in ('correction_access','credit_options','payment_options','credit_line','refund_item','void_payment')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end;
end $$;


create or replace function nuvora_private.bill_operations(shop uuid,branch uuid,command text,payload jsonb)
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
 and (term='' or c.name ilike '%'||term||'%' or o.id::text ilike '%'||term||'%' or o.order_number ilike '%'||term||'%' or i.invoice_number ilike '%'||term||'%')
 order by o.created_at desc,o.id limit 26 offset page*25) q;
 return outcome;
 elsif command='history' then
 select coalesce(jsonb_agg(to_jsonb(q) order by q.paid_at desc,q.id),'[]') into outcome from (
 select p.id,p.payment_number,p.paid_at,p.amount,p.currency,p.status,c.name customer,p.recorded_by_name_snapshot actor,
 (select count(*) from public.payment_items pi where pi.payment_id=p.id) methods
 from public.payments p join public.customers c on c.id=p.customer_id where p.laundry_id=shop and p.branch_id=$2
 and (term='' or c.name ilike '%'||term||'%' or p.payment_number ilike '%'||term||'%' or p.order_id::text ilike '%'||term||'%')
 order by p.paid_at desc,p.id limit 26 offset page*25) q;
 return outcome;
 elsif command='receivables' then
 select coalesce(jsonb_agg(to_jsonb(q) order by q.due_at nulls last,q.id),'[]') into outcome from (
 select b.*,greatest(0,(now() at time zone 'America/Santo_Domingo')::date-due_at) overdue_days from nuvora_private.receivable_balances b
 where b.laundry_id=shop and b.branch_id=$2 and b.balance>0 and (term='' or b.customer_name_snapshot ilike '%'||term||'%' or b.invoice_number ilike '%'||term||'%')
 order by b.due_at nulls last,b.id limit 26 offset page*25) q;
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
 return to_jsonb(inv)||jsonb_build_object('order_number',ord.order_number,'lines',(select jsonb_agg(to_jsonb(i) order by position) from public.invoice_items i where invoice_id=iid));
 when 'collect' then
 return nuvora_private.collect_order(shop,ord.id,iid,payload->'methods',(payload->>'balance')::numeric,(payload->>'key')::uuid);
 else raise exception 'Operación desconocida';
 end case;
end $$;
