create function nuvora_private.sales_search_key(value text)
returns text language sql immutable strict set search_path='' as $$
  select lower(translate(normalize(value,NFD),U&'\0300\0301\0302\0303\0304\0308\0327',''))
$$;
revoke all on function nuvora_private.sales_search_key(text) from public,anon,authenticated;

create or replace function nuvora_private.sales_billing(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  term text:=nuvora_private.sales_search_key(left(trim(coalesce(payload->>'search','')),100));
  start_day date:=(payload->>'from')::date;
  end_day date:=(payload->>'to')::date;
  today date:=(now() at time zone 'America/Santo_Domingo')::date;
  filter_state text:=payload->>'state';
  operational_state text:=payload->>'operation';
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
        and (term='' or strpos(nuvora_private.sales_search_key(coalesce(r.snapshot->>'customer',c.name)),term)>0
          or strpos(lower(p.payment_number),term)>0 or strpos(lower(o.order_number),term)>0
          or strpos(lower(r.snapshot->>'invoice'),term)>0
          or exists(select from public.payment_allocations a join public.invoices i on i.id=a.invoice_id
            where a.payment_id=p.id and strpos(lower(i.invoice_number),term)>0))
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
      and (term='' or strpos(nuvora_private.sales_search_key(c.customer),term)>0 or strpos(lower(c.order_number),term)>0
        or strpos(c.id::text,term)>0 or strpos(lower(c.invoice_number),term)>0)
      and (nullif(operational_state,'') is null or c.order_status::text=operational_state)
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
