-- Bounded reads for the operational screens. The existing RLS policies and
-- financial status calculation remain the authority for every returned row.
create function nuvora_private.workspace_indicators(shop uuid, branch uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  with actor as (select public.my_role(shop) role), visible as materialized (
    select b.id from public.branches b where b.laundry_id=shop and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id)
  )
  select jsonb_build_object('received',count(*) filter(where o.status='received'),
    'washing',count(*) filter(where o.status='washing'), 'ready',count(*) filter(where o.status='ready'),
    'paid',count(*) filter(where o.paid_at is not null), 'inTransit',(
      select count(*) from public.deliveries d join visible b on b.id=d.branch_id cross join actor a
      where d.laundry_id=shop and d.status='in_transit' and (a.role in ('owner','manager') or (a.role='courier' and d.courier_id=auth.uid()))))
  from public.orders o join visible b on b.id=o.branch_id cross join actor a where o.laundry_id=shop and a.role in ('owner','manager','cashier','operator')
$$;
create function public.workspace_indicators(shop uuid, branch uuid default null)
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.workspace_indicators(shop,branch)
$$;

create function nuvora_private.workspace_customer_search(shop uuid, search text, max_rows integer)
returns table(id uuid,name text,phone text,document_no text,archived boolean)
language sql stable security definer set search_path='' as $$
  select c.id,c.name,c.phone,c.document_no,c.archived from public.customers c
  where c.laundry_id=shop and public.my_role(shop) in ('owner','manager','cashier','operator') and not c.archived and length(trim(search)) between 1 and 120 and (
    strpos(translate(lower(c.name),'áéíóúüñ','aeiouun'),translate(lower(trim(search)),'áéíóúüñ','aeiouun'))>0
    or (regexp_replace(lower(trim(search)),'[^a-z0-9]','','g')<>'' and (
      strpos(regexp_replace(lower(coalesce(c.phone,'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0 or
      strpos(regexp_replace(lower(coalesce(c.document_no,'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0)))
  order by c.name,c.id limit greatest(1,least(coalesce(max_rows,20),50))
$$;
create function public.workspace_customer_search(shop uuid, search text, max_rows integer default 20)
returns table(id uuid,name text,phone text,document_no text,archived boolean)
language sql stable security invoker set search_path='' as $$
  select * from nuvora_private.workspace_customer_search(shop,search,max_rows)
$$;

create function nuvora_private.workspace_order_page(shop uuid, branch uuid, search text, order_state text,
  first_day date,last_day date,financial_state text,document_state text,page_start integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare finance_enabled boolean; ids uuid[]; permitted uuid[]; matched_total bigint; result jsonb;
begin
  if page_start is null or page_start<0 or length(coalesce(search,''))>120 or
     (first_day is not null and last_day is not null and first_day>last_day) then
    raise exception 'Filtros de órdenes inválidos';
  end if;
  -- This existing RPC also validates the caller's role and selected branch.
  finance_enabled:=(public.order_financial_statuses(shop,branch,array[]::uuid[])->>'enabled')::boolean;
  select coalesce(array_agg(b.id),array[]::uuid[]) into permitted from public.branches b
  where b.laundry_id=shop and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id);
  with candidates as materialized (
    select o.id,o.created_at from public.orders o
    where o.laundry_id=shop and o.branch_id=any(permitted)
      and (coalesce(order_state,'')='' or o.status::text=order_state)
      and (first_day is null or o.created_at>=first_day::timestamp at time zone 'America/Santo_Domingo')
      and (last_day is null or o.created_at<(last_day+1)::timestamp at time zone 'America/Santo_Domingo')
      and (coalesce(trim(search),'')='' or strpos(lower(o.order_number),lower(trim(search)))>0 or strpos(o.id::text,lower(trim(search)))>0
        or exists(select from public.customers c where c.id=o.customer_id and c.laundry_id=o.laundry_id and (
          strpos(translate(lower(c.name),'áéíóúüñ','aeiouun'),translate(lower(trim(search)),'áéíóúüñ','aeiouun'))>0 or
          (regexp_replace(lower(trim(search)),'[^a-z0-9]','','g')<>'' and (strpos(regexp_replace(lower(coalesce(c.phone,'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0 or
          strpos(regexp_replace(lower(coalesce(c.document_no,'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0)))))
  ), numbered as (
    select id,(row_number() over(order by created_at desc,id)-1)/250 batch from candidates
    where finance_enabled and (coalesce(financial_state,'')<>'' or coalesce(document_state,'')<>'')
  ), finance_batches as (
    select array_agg(id) ids from numbered group by batch
  ), matching_finance as (
    select (f->>'id')::uuid id from finance_batches b cross join lateral jsonb_array_elements(public.order_financial_statuses(shop,branch,b.ids)->'rows') f
    where (coalesce(financial_state,'')='' or f->>'financial_status'=financial_state)
      and (coalesce(document_state,'')='' or coalesce(f->>'document_status','none')=document_state)
  ), matched as materialized (
    select c.* from candidates c where (coalesce(financial_state,'')='' and coalesce(document_state,'')='') or exists(select from matching_finance f where f.id=c.id)
  ), page as (
    select id,created_at from matched order by created_at desc,id limit 25 offset page_start
  )
  select coalesce((select array_agg(id order by created_at desc,id) from page),array[]::uuid[]),(select count(*) from matched) into ids,matched_total;
  select jsonb_build_object('total',matched_total,'counts',coalesce((select jsonb_object_agg(t.state,t.amount) from (
      select o.status::text state,count(*) amount from public.orders o where o.laundry_id=shop and o.branch_id=any(permitted) group by o.status) t),'{}'::jsonb),
    'orders',coalesce(jsonb_agg(to_jsonb(o)||jsonb_build_object('order_items',coalesce((select jsonb_agg(to_jsonb(i) order by i.position) from public.order_items i where i.order_id=o.id and i.laundry_id=shop),'[]'::jsonb)) order by o.created_at desc,o.id),'[]'::jsonb),
    'customers',coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'phone',c.phone,'document_no',c.document_no,'archived',c.archived)) from public.customers c where c.laundry_id=shop and exists(select from public.orders p where p.id=any(ids) and p.customer_id=c.id)),'[]'::jsonb),
    'services',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'price',s.price,'unit',s.unit,'active',s.active)) from public.services s where s.laundry_id=shop and exists(select from public.orders p where p.id=any(ids) and p.service_id=s.id)),'[]'::jsonb),
    'finance',public.order_financial_statuses(shop,branch,ids)) into result
  from public.orders o where o.laundry_id=shop and o.branch_id=any(permitted) and o.id=any(ids);
  return result;
end $$;
create function public.workspace_order_page(shop uuid, branch uuid, search text, order_state text,
  first_day date,last_day date,financial_state text,document_state text,page_start integer)
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.workspace_order_page(shop,branch,search,order_state,first_day,last_day,financial_state,document_state,page_start)
$$;

revoke all on function public.workspace_indicators(uuid,uuid),nuvora_private.workspace_indicators(uuid,uuid),public.workspace_customer_search(uuid,text,integer),nuvora_private.workspace_customer_search(uuid,text,integer),
  nuvora_private.workspace_order_page(uuid,uuid,text,text,date,date,text,text,integer),
  public.workspace_order_page(uuid,uuid,text,text,date,date,text,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.workspace_indicators(uuid,uuid),nuvora_private.workspace_indicators(uuid,uuid),public.workspace_customer_search(uuid,text,integer),nuvora_private.workspace_customer_search(uuid,text,integer),
  nuvora_private.workspace_order_page(uuid,uuid,text,text,date,date,text,text,integer),
  public.workspace_order_page(uuid,uuid,text,text,date,date,text,text,integer) to authenticated;

create function nuvora_private.workspace_customer_directory(shop uuid,branch uuid,include_archived boolean,
  search text,page_start integer,selected uuid default null,include_stats boolean default true)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare enabled boolean; response jsonb;
begin
  if public.my_role(shop) is null or public.my_role(shop) not in ('owner','manager','cashier','operator')
    or (branch is not null and not coalesce(nuvora_private.branch_access(shop,branch),false)) then
    raise insufficient_privilege using message='Sin permiso para consultar clientes';
  end if;
  if page_start is null or page_start<0 or length(coalesce(search,''))>120 then raise exception 'Página de clientes inválida'; end if;
  enabled:=exists(select from nuvora_private.billing_enabled where laundry_id=shop);
  with visible_branches as materialized (
    select b.id from public.branches b where b.laundry_id=shop and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id)
  ), contacts as materialized (
    select c.id from public.customers c where c.laundry_id=shop and (include_archived or not c.archived)
  ), matching as materialized (
    select c.* from public.customers c join contacts a on a.id=c.id where (selected is null or c.id=selected) and (coalesce(trim(search),'')='' or exists(
      select from unnest(array[c.name,c.phone,c.document_no,c.email]) term where strpos(translate(lower(term),'áéíóúüñ','aeiouun'),translate(lower(trim(search)),'áéíóúüñ','aeiouun'))>0)
      or (regexp_replace(lower(trim(search)),'[^a-z0-9]','','g')<>'' and (strpos(regexp_replace(lower(coalesce(c.phone,'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0 or
      strpos(regexp_replace(lower(coalesce(c.document_no,'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0)))
  ), page as materialized (
    select * from matching order by name,id limit 25 offset page_start
  ), page_orders as (
    select o.customer_id,count(*) cnt,max(o.created_at) last,coalesce(sum(o.total) filter(where o.paid_at is not null),0) legacy_amount
    from public.orders o join visible_branches b on b.id=o.branch_id join page c on c.id=o.customer_id where o.laundry_id=shop group by o.customer_id
  ), money_by_currency as (
    select m.customer_id,m.currency,sum(case m.kind when 'payment' then m.amount else -m.amount end) net
    from nuvora_private.financial_movements m join visible_branches b on b.id=m.branch_id join page c on c.id=m.customer_id
    where enabled and m.laundry_id=shop and m.kind in ('payment','payment_void','refund') group by m.customer_id,m.currency
  ), totals as (
    select m.customer_id,coalesce(sum(m.net) filter(where m.currency=l.currency),0) local_total,
      jsonb_agg(jsonb_build_object('currency',m.currency,'net',m.net) order by m.currency) by_currency
    from money_by_currency m join public.laundries l on l.id=shop group by m.customer_id
  ), stats_by_customer as (
    select count(*) number,max(o.created_at) last_order,coalesce(sum(o.total) filter(where o.paid_at is not null),0) legacy_amount
    from public.orders o join visible_branches b on b.id=o.branch_id join contacts c on c.id=o.customer_id where include_stats and o.laundry_id=shop
    group by o.customer_id
  ), stats_orders as (
    select coalesce(sum(number),0) number,count(*) filter(where date_trunc('month',last_order at time zone 'America/Santo_Domingo')=
      date_trunc('month',now() at time zone 'America/Santo_Domingo')) active,coalesce(sum(legacy_amount),0) legacy_amount from stats_by_customer
  ), stats_money as (
    select coalesce(sum(case m.kind when 'payment' then m.amount else -m.amount end),0) net
    from nuvora_private.financial_movements m join visible_branches b on b.id=m.branch_id join contacts c on c.id=m.customer_id join public.laundries l on l.id=shop and l.currency=m.currency
    where include_stats and enabled and m.laundry_id=shop and m.kind in ('payment','payment_void','refund')
  )
  select jsonb_build_object('total',(select count(*) from matching),'stats',case when include_stats then
    (select jsonb_build_object('customers',(select count(*) from contacts),'active',s.active,'orders',s.number,'spent',case when enabled then money.net else s.legacy_amount end) from stats_orders s cross join stats_money money) end,
    'rows',coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'phone',c.phone,'email',c.email,'address',c.address,'document_no',c.document_no,
      'document_type',c.document_type,'district',c.district,'created_at',c.created_at,'orders_count',coalesce(o.cnt,0),'spent',case when enabled then coalesce(t.local_total,0) else coalesce(o.legacy_amount,0) end,
      'last_order',o.last,'archived',c.archived,'amounts',case when enabled then coalesce(t.by_currency,'[]'::jsonb) else null end) order by c.name,c.id),'[]'::jsonb)) into response
  from page c left join page_orders o on o.customer_id=c.id left join totals t on t.customer_id=c.id;
  return response;
end $$;
create function public.workspace_customer_directory(shop uuid,branch uuid,include_archived boolean,
  search text,page_start integer,selected uuid default null,include_stats boolean default true)
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.workspace_customer_directory(shop,branch,include_archived,search,page_start,selected,include_stats)
$$;
revoke all on function public.workspace_customer_directory(uuid,uuid,boolean,text,integer,uuid,boolean),
  nuvora_private.workspace_customer_directory(uuid,uuid,boolean,text,integer,uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function public.workspace_customer_directory(uuid,uuid,boolean,text,integer,uuid,boolean),
  nuvora_private.workspace_customer_directory(uuid,uuid,boolean,text,integer,uuid,boolean) to authenticated;

create function public.workspace_history_ids(shop uuid,branch uuid,customer uuid,search text,first_day date,last_day date,page_start integer)
returns table(id uuid) language sql stable security invoker set search_path='' as $$
  select o.id from public.orders o where o.laundry_id=shop and o.customer_id=customer and (branch is null or o.branch_id=branch)
    and (first_day is null or o.created_at>=first_day::timestamp at time zone 'America/Santo_Domingo')
    and (last_day is null or o.created_at<(last_day+1)::timestamp at time zone 'America/Santo_Domingo')
    and length(coalesce(search,''))<=120 and (coalesce(trim(search),'')='' or strpos(lower(o.id::text),lower(trim(search)))>0 or strpos(lower(o.order_number),lower(trim(search)))>0)
    and page_start>=0
  order by o.created_at desc,o.id limit 21 offset greatest(page_start,0)
$$;
revoke all on function public.workspace_history_ids(uuid,uuid,uuid,text,date,date,integer) from public,anon,authenticated,service_role;
grant execute on function public.workspace_history_ids(uuid,uuid,uuid,text,date,date,integer) to authenticated;

create function public.workspace_delivery_order_search(shop uuid,branch uuid,search text,page_start integer)
returns table(id uuid,branch_id uuid,customer_id uuid,order_number text,customer_name text,phone text)
language sql stable security invoker set search_path='' as $$
  select o.id,o.branch_id,o.customer_id,o.order_number,c.name,c.phone
  from public.orders o join public.customers c on c.id=o.customer_id and c.laundry_id=o.laundry_id
  where o.laundry_id=shop and (branch is null or o.branch_id=branch) and o.status<>'cancelled' and page_start>=0 and length(coalesce(search,''))<=120
    and (coalesce(trim(search),'')='' or exists(select from unnest(array[o.id::text,o.order_number,c.name,c.phone,c.document_no]) term
      where strpos(translate(lower(term),'áéíóúüñ','aeiouun'),translate(lower(trim(search)),'áéíóúüñ','aeiouun'))>0))
  order by o.created_at desc,o.id limit 26 offset greatest(page_start,0)
$$;
revoke all on function public.workspace_delivery_order_search(uuid,uuid,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.workspace_delivery_order_search(uuid,uuid,text,integer) to authenticated;

create function nuvora_private.workspace_delivery_page(shop uuid,branch uuid,states text[],page_start integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare staff public.staff_role:=public.my_role(shop); permitted uuid[]; response jsonb;
begin
  if staff is null or staff not in ('owner','manager','courier') or (branch is not null and not coalesce(nuvora_private.branch_access(shop,branch),false)) then
    raise insufficient_privilege using message='Sin permiso para consultar entregas';
  end if;
  if page_start is null or page_start<0 or states is null or cardinality(states)>4 or exists(select from unnest(states) state where state not in ('scheduled','in_transit','delivered','failed')) then
    raise exception 'Página de delivery inválida';
  end if;
  select coalesce(array_agg(b.id),array[]::uuid[]) into permitted from public.branches b where b.laundry_id=shop and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id);
  with matched as materialized (
    select d.id,d.scheduled_at from public.deliveries d where d.laundry_id=shop and d.branch_id=any(permitted)
      and (staff<>'courier' or d.courier_id=auth.uid()) and (cardinality(states)=0 or d.status::text=any(states))
  ), page as (select id from matched order by scheduled_at desc,id limit 20 offset page_start)
  select jsonb_build_object('total',(select count(*) from matched),'rows',coalesce(jsonb_agg(jsonb_build_object('id',d.id,'branch_id',d.branch_id,'order_id',d.order_id,
    'courier_id',d.courier_id,'direction',d.direction,'contact_name',d.contact_name,'phone',d.phone,'address',d.address,'scheduled_at',d.scheduled_at,'status',d.status) order by d.scheduled_at desc,d.id),'[]'::jsonb)) into response
  from public.deliveries d join page p on p.id=d.id where d.laundry_id=shop and d.branch_id=any(permitted);
  return response;
end $$;
create function public.workspace_delivery_page(shop uuid,branch uuid,states text[],page_start integer)
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.workspace_delivery_page(shop,branch,states,page_start)
$$;
revoke all on function public.workspace_delivery_page(uuid,uuid,text[],integer),nuvora_private.workspace_delivery_page(uuid,uuid,text[],integer) from public,anon,authenticated,service_role;
grant execute on function public.workspace_delivery_page(uuid,uuid,text[],integer),nuvora_private.workspace_delivery_page(uuid,uuid,text[],integer) to authenticated;
