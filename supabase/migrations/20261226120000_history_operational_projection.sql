-- Read-only projection. Never grant callers direct access to document or ledger tables.
create or replace function nuvora_private.customer_timeline(shop uuid, branch uuid, person uuid, criteria jsonb, page_start integer)
returns jsonb language plpgsql stable security definer set search_path='' set plan_cache_mode='force_custom_plan' set jit=off as $$
declare
  profile jsonb:=nuvora_private.customer_profile(shop,branch,person);
  commercial boolean:=profile->'finance' <> 'null'::jsonb;
  permitted uuid[];
  first_at timestamptz:=(criteria->>'from')::date::timestamp at time zone 'America/Santo_Domingo';
  until_at timestamptz:=((criteria->>'to')::date+1)::timestamp at time zone 'America/Santo_Domingo';
  needle text:=trim(leading '#' from trim(criteria->>'order'));
  service_filter text:=trim(criteria->>'service');
  state_filter text:=criteria->>'state';
  finance_filter text:=criteria->>'financial';
  document_filter text:=criteria->>'document';
  oldest boolean:=criteria->>'sort'='oldest';
  output jsonb;
begin
  if page_start is null or page_start<0 or first_at>=until_at or length(needle)>120 or length(service_filter)>120
    then raise invalid_parameter_value; end if;
  if not commercial and (coalesce(finance_filter,'')<>'' or coalesce(document_filter,'')<>'') then raise insufficient_privilege; end if;
  select array_agg(b.id) into permitted from public.branches b where b.laundry_id=shop
    and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id);

  with candidates as materialized (
    select o.id,o.created_at,o.branch_id from public.orders o
    where o.customer_id=person and o.laundry_id=shop and o.branch_id=any(permitted)
      and (not (coalesce(document_filter,'') in ('draft','issued') or coalesce(finance_filter,'') in ('partial','settled','unpaid','compensated')) or exists (
        select from public.invoices i where i.order_id=o.id and i.laundry_id=shop and i.branch_id=o.branch_id))
      and (first_at is null or o.created_at>=first_at) and (until_at is null or o.created_at<until_at)
      and (coalesce(needle,'')='' or strpos(lower(o.order_number),lower(needle))>0 or strpos(o.id::text,lower(needle))>0)
      and (coalesce(state_filter,'')='' or o.status::text=state_filter)
      and (coalesce(service_filter,'')='' or strpos(lower(o.service_name),lower(service_filter))>0
        or exists(select from public.order_items l where l.order_id=o.id and strpos(lower(l.service_name),lower(service_filter))>0))
  ), batches as (
    select id,(row_number() over(order by id)-1)/250 batch from candidates
    where commercial and (coalesce(finance_filter,'')<>'' or coalesce(document_filter,'')<>'')
  ), statuses as materialized (
    select (r->>'id')::uuid id,r from (select array_agg(id) ids from batches group by batch) g
    cross join lateral jsonb_array_elements(public.order_financial_statuses(shop,branch,g.ids)->'rows') r
  ), matches as materialized (
    select c.* from candidates c left join statuses s using(id)
    where (coalesce(finance_filter,'')='' or s.r->>'financial_status'=finance_filter)
      and (coalesce(document_filter,'')='' or coalesce(s.r->>'document_status','none')=document_filter)
  ), page as materialized (
    select * from matches order by case when oldest then created_at end asc,created_at desc,id offset page_start limit 20
  ), summaries as (
    select r from jsonb_array_elements(case when commercial then public.order_financial_statuses(shop,branch,array(select id from page))->'rows' else '[]'::jsonb end) r
  ), docs as materialized (
    select i.id,i.order_id,i.currency,i.total,i.issued_at,i.invoice_number from public.invoices i join matches m on m.id=i.order_id
    where commercial and i.customer_id=person and i.laundry_id=shop and i.branch_id=m.branch_id and i.status='issued'
  ), linked as materialized (
    select p.id,p.order_id from public.payments p join matches m on m.id=p.order_id
      where commercial and p.customer_id=person and p.laundry_id=shop and p.branch_id=m.branch_id
    union
    select a.payment_id,d.order_id from public.payment_allocations a join docs d on d.id=a.invoice_id
    where a.laundry_id=shop and a.customer_id=person and a.branch_id=any(permitted)
  ), events as materialized (
    select d.order_id,d.issued_at at_time,'invoice' kind,d.id,d.invoice_number label,d.total amount,d.currency,null::text actor from docs d
    union all select d.order_id,c.issued_at,'credit_note',c.id,c.document_number,c.total,c.currency,null from public.credit_notes c join docs d on d.id=c.invoice_id
    union all select l.order_id,p.paid_at,'payment',p.id,p.payment_number,p.amount,p.currency,p.recorded_by_name_snapshot
      from linked l join public.payments p on p.id=l.id and p.laundry_id=shop and p.customer_id=person and p.branch_id=any(permitted)
    union all select l.order_id,v.voided_at,'payment_void',v.payment_id,null,p.amount,p.currency,null from linked l join public.payment_voids v on v.payment_id=l.id join public.payments p on p.id=l.id
    union all select l.order_id,r.refunded_at,'refund',r.id,r.receipt_number,r.amount,r.currency,null from public.refunds r join linked l on l.id=r.payment_id
  ), totals as (
    select currency,sum(case kind when 'invoice' then amount when 'credit_note' then -amount else 0 end) billed,
      sum(case kind when 'payment' then amount when 'payment_void' then -amount when 'refund' then -amount else 0 end) collected
    from (select distinct kind,id,currency,amount from events) e group by currency
  ), debt as (
    select r.currency,sum(r.balance) pending from nuvora_private.receivable_balances r join docs d on d.id=r.id group by r.currency
  ), entries as (
    select o.created_at,o.id,jsonb_build_object('id',o.id,'order_number',o.order_number,'created_at',o.created_at,
      'branch_id',o.branch_id,'branch_name',b.name,'status',o.status,'quantity',o.quantity,'unit_price',case when commercial then o.unit_price end,'total',case when commercial then o.total end,
      'service_name',o.service_name,'notes',o.notes,'priority',o.priority,'due_at',o.due_at,
      'order_items',coalesce((select jsonb_agg(jsonb_build_object('service_name',i.service_name,'article',i.article,'quantity',i.quantity,
        'unit',i.unit,'unit_price',case when commercial then i.unit_price end,'position',i.position) order by i.position) from public.order_items i where i.order_id=o.id),'[]'),
      'deliveries',coalesce((select jsonb_agg(jsonb_build_object('id',d.id,'direction',d.direction,'scheduled_at',d.scheduled_at,'status',d.status,
        'completed_at',d.completed_at,'completed_by_name',d.completed_by_name,'address',d.address) order by d.scheduled_at,d.id)
        from public.deliveries d where d.order_id=o.id and d.branch_id=o.branch_id),'[]'),
      'financial',(select r from summaries where r->>'id'=o.id::text),
      'events',(select jsonb_agg(to_jsonb(e)-'order_id' order by at_time,id) from events e where e.order_id=o.id)) entry
    from page p join public.orders o on p.id=o.id join public.branches b on b.id=o.branch_id
  )
  select jsonb_build_object('profile',profile,'count',(select count(*) from matches),
    'totals',case when commercial then (select jsonb_agg(jsonb_build_object('currency',currency,'billed',coalesce(billed,0),
      'collected',coalesce(collected,0),'pending',coalesce(pending,0))) from totals full join debt using(currency)) end,
    'rows',coalesce((select jsonb_agg(entry order by case when oldest then created_at end asc,created_at desc,id) from entries),'[]')) into output;
  return output;
end $$;

create or replace function public.customer_timeline(shop uuid,branch uuid,person uuid,criteria jsonb,page_start integer)
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.customer_timeline(shop,branch,person,criteria,page_start)
$$;
revoke all on function public.customer_timeline(uuid,uuid,uuid,jsonb,integer),nuvora_private.customer_timeline(uuid,uuid,uuid,jsonb,integer) from public,anon,service_role,authenticated;
grant execute on function public.customer_timeline(uuid,uuid,uuid,jsonb,integer),nuvora_private.customer_timeline(uuid,uuid,uuid,jsonb,integer) to authenticated;
