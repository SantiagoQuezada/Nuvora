create function nuvora_private.billing_workspace(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  term text:=nuvora_private.sales_search_key(left(trim(coalesce(payload->>'search','')),100));
  stage text:=payload->>'stage';
  condition text:=nullif(payload->>'condition','');
  from_day date:=(payload->>'from')::date;
  to_day date:=(payload->>'to')::date;
  today date:=(now() at time zone 'America/Santo_Domingo')::date;
  start_today timestamptz:=today::timestamp at time zone 'America/Santo_Domingo';
  end_today timestamptz:=(today+1)::timestamp at time zone 'America/Santo_Domingo';
  page_index integer:=least(100000,greatest(0,coalesce((payload->>'page')::integer,0)));
  offset_rows integer:=page_index*25;
  order_key uuid:=(payload->>'order')::uuid;
begin
  perform nuvora_private.billing_scope(shop,branch);
  if from_day>to_day then raise exception 'El rango de fechas es inválido'; end if;
  if command='contract' then return '1'::jsonb; end if;
  if command='invoice_queue' then
    if stage is null or stage not in ('unbilled','draft','issued') then raise exception 'Selecciona un estado de facturación válido'; end if;
    return (with page as (
      select o.id,o.order_number,o.customer_id,c.name customer,o.created_at,o.revision,o.total provisional,
        i.id invoice,i.invoice_number,i.status,i.total invoice_total,i.payment_condition,i.due_at,i.issued_at,
        coalesce(i.issued_at,o.created_at) movement_date
      from public.orders o join public.customers c on c.id=o.customer_id
      left join public.invoices i on i.order_id=o.id and i.status in ('draft','issued')
      where o.laundry_id=shop and o.branch_id=$2 and o.status<>'cancelled'
        and (i.id is not null or o.paid_at is null)
        and coalesce(i.status,'unbilled')=stage
        and (condition is null or i.payment_condition=condition)
        and (term='' or strpos(nuvora_private.sales_search_key(c.name),term)>0 or strpos(lower(o.order_number),term)>0
          or strpos(o.id::text,term)>0 or strpos(lower(i.invoice_number),term)>0)
        and (from_day is null or coalesce(i.issued_at,o.created_at)>=from_day::timestamp at time zone 'America/Santo_Domingo')
        and (to_day is null or coalesce(i.issued_at,o.created_at)<(to_day+1)::timestamp at time zone 'America/Santo_Domingo')
      order by movement_date desc,o.id limit 26 offset offset_rows
    ), states as (
      select value from jsonb_array_elements(nuvora_private.order_financial_statuses(shop,branch,array(select id from page))->'rows')
    )
    select coalesce(jsonb_agg(to_jsonb(p)||jsonb_build_object('financial',s.value,'currency',s.value->'currency',
      'balance',s.value->'balance','received',s.value->'received',
      'services',(select string_agg(x.service_name,' · ' order by x.position) from (select position,service_name
        from public.order_items where order_id=p.id order by position limit 3) x))
      order by p.movement_date desc,p.id),'[]'::jsonb) from page p left join states s on s.value->>'id'=p.id::text);
  elsif command='invoice_notes' then
    return (select coalesce(jsonb_agg(to_jsonb(row) order by row.issued_at desc,row.id),'[]'::jsonb)
      from (select n.id,n.document_number number,'credit' kind,n.currency,n.total,n.issued_at,n.reason,
        i.invoice_number original,i.customer_name_snapshot customer
      from public.credit_notes n join public.invoices i on i.id=n.invoice_id
      where n.laundry_id=shop and n.branch_id=$2
        and (term='' or strpos(nuvora_private.sales_search_key(i.customer_name_snapshot),term)>0
          or strpos(lower(n.document_number),term)>0 or strpos(lower(i.invoice_number),term)>0)
        and (from_day is null or n.issued_at>=from_day::timestamp at time zone 'America/Santo_Domingo')
        and (to_day is null or n.issued_at<(to_day+1)::timestamp at time zone 'America/Santo_Domingo')
      order by n.issued_at desc,n.id limit 26 offset offset_rows) row);
  elsif command='invoice_metrics' then
    return (with money as (
      select currency,sum(amount) filter(where kind='invoice') billed,count(*) filter(where kind='invoice') issued,
        count(*) filter(where kind='credit_note') credits
      from nuvora_private.financial_movements where laundry_id=shop and branch_id=$2 and occurred_at>=start_today
        and occurred_at<end_today and kind in ('invoice','credit_note') group by currency
    ), pending as (
      select count(*) filter(where i.id is null) unbilled,count(*) filter(where i.status='draft') drafts
      from public.orders o left join public.invoices i on i.order_id=o.id and i.status in ('draft','issued')
      where o.laundry_id=shop and o.branch_id=$2 and o.status<>'cancelled' and o.paid_at is null
    ) select jsonb_build_object('date',today,'unbilled',p.unbilled,'drafts',p.drafts,'currencies',
      coalesce((select jsonb_agg(to_jsonb(m) order by m.currency) from money m),'[]'::jsonb)) from pending p);
  elsif command='sales_indicators' then
    return (with main as (select nuvora_private.sales_billing(shop,branch,'sales_metrics','{}') info),
      amounts as (select p.currency,count(*) filter(where p.paid_at>=start_today and p.paid_at<end_today) recorded,
        coalesce(sum(nuvora_private.available_payment_funds(p)) filter(where p.status='confirmed' and p.source='manual'
          and p.order_id is not null and not exists(select from public.invoices i where i.order_id=p.order_id and i.status='issued')),0) advances
        from public.payments p where p.laundry_id=shop and p.branch_id=$2 group by p.currency)
      select jsonb_build_object('date',today,'currencies',coalesce(jsonb_agg(row.value||jsonb_build_object(
        'recorded',coalesce(a.recorded,0),'reserved',coalesce(a.advances,0)) order by row.value->>'currency'),'[]'::jsonb))
      from main cross join lateral jsonb_array_elements(main.info->'currencies') row
      left join amounts a on a.currency=row.value->>'currency');
  elsif command='collection_context' then
    return (select jsonb_build_object('branch',b.name,'order_number',o.order_number,'lines',coalesce(
      (select jsonb_agg(jsonb_build_object('name',x.service_name,'article',x.article,'quantity',x.quantity,'unit',x.unit,'price',x.unit_price)
        order by x.position) from public.order_items x where x.order_id=o.id),'[]'::jsonb),'history',coalesce(
      (select jsonb_agg(to_jsonb(x) order by x.paid_at desc,x.number) from (
        select p.paid_at,p.payment_number number,p.currency,
          case when p.order_id=o.id then nuvora_private.net_payment(p) else (select coalesce(sum(nuvora_private.net_allocation(a)),0)
            from public.payment_allocations a join public.invoices i on i.id=a.invoice_id where a.payment_id=p.id and i.order_id=o.id) end amount,p.status,
          (select string_agg(method_name_snapshot,', ' order by position) from public.payment_items where payment_id=p.id) methods
        from public.payments p where p.laundry_id=shop and p.branch_id=$2 and (p.order_id=o.id or exists(
          select from public.payment_allocations a join public.invoices i on i.id=a.invoice_id where a.payment_id=p.id and i.order_id=o.id))
        order by p.paid_at desc,p.id limit 6 offset page_index*5) x),'[]'::jsonb))
      from public.orders o join public.branches b on b.id=o.branch_id where o.id=order_key and o.laundry_id=shop and o.branch_id=$2);
  end if;
  raise exception 'Consulta de facturación desconocida';
end $$;

create function public.billing_workspace(shop uuid,branch uuid,command text,payload jsonb default '{}')
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.billing_workspace(shop,branch,command,payload)
$$;
revoke all on function nuvora_private.billing_workspace(uuid,uuid,text,jsonb),public.billing_workspace(uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function nuvora_private.billing_workspace(uuid,uuid,text,jsonb),public.billing_workspace(uuid,uuid,text,jsonb) to authenticated;
