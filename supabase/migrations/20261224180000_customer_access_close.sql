-- Shared company contacts retain the row policy. Documents travel only through role-checked projections.
revoke select,insert,update,delete,truncate,references,trigger on public.customers from public,anon,authenticated;
revoke select (id,laundry_id,name,phone,email,address,created_at,document_no,district,archived,document_type,location_hint,service_notes,contact_phone,record_revision),
  insert (id,laundry_id,name,phone,email,address,created_at,document_no,district,archived,document_type,location_hint,service_notes,contact_phone,record_revision),
  update (id,laundry_id,name,phone,email,address,created_at,document_no,district,archived,document_type,location_hint,service_notes,contact_phone,record_revision)
  on public.customers from public,anon,authenticated;
grant select(id,laundry_id,name,phone,email,address,created_at,district,archived,location_hint,service_notes,contact_phone,record_revision)
  on public.customers to authenticated;

-- Invoker RPCs must continue to execute the original RLS checks on customers and orders.
create function nuvora_private.customer_identity(shop uuid,person uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('number',c.document_no,'type',c.document_type)
  from public.customers c where c.laundry_id=shop and c.id=person
    and public.my_role(shop) in ('owner','manager','cashier')
$$;
revoke all on function nuvora_private.customer_identity(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function nuvora_private.customer_identity(uuid,uuid) to authenticated;

-- Preserve the existing staff projections for historical sales and catalog references.
create view public.customer_contacts with (security_invoker=true) as
  select c.id,c.laundry_id,c.name,c.phone,c.archived,
    nuvora_private.customer_identity(c.laundry_id,c.id)->>'number' as document_no
  from public.customers c;
revoke all on public.customer_contacts from public,anon,authenticated,service_role;
grant select on public.customer_contacts to authenticated;

CREATE OR REPLACE FUNCTION public.branch_client_directory(p_shop uuid, p_branch uuid)
 RETURNS TABLE(id uuid, name text, phone text, email text, address text, document_no text, document_type text, district text, created_at timestamp with time zone, orders_count bigint, spent numeric, last_order timestamp with time zone)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
select c.id,c.name,c.phone,c.email,c.address,(nuvora_private.customer_identity(c.laundry_id,c.id)->>'number'),(nuvora_private.customer_identity(c.laundry_id,c.id)->>'type'),c.district,c.created_at,
  count(o.id),coalesce(sum(o.total) filter(where o.paid_at is not null),0),max(o.created_at)
from public.customers c left join public.orders o on o.laundry_id=c.laundry_id and o.customer_id=c.id and o.branch_id=p_branch
where c.laundry_id=p_shop and not c.archived group by c.id
$function$;

CREATE OR REPLACE FUNCTION public.client_directory(p_shop uuid)
 RETURNS TABLE(id uuid, name text, phone text, email text, address text, document_no text, document_type text, district text, created_at timestamp with time zone, orders_count bigint, spent numeric, last_order timestamp with time zone)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
select c.id,c.name,c.phone,c.email,c.address,(nuvora_private.customer_identity(c.laundry_id,c.id)->>'number'),(nuvora_private.customer_identity(c.laundry_id,c.id)->>'type'),c.district,c.created_at,
  count(o.id),coalesce(sum(o.total) filter(where o.paid_at is not null),0),max(o.created_at)
from public.customers c left join public.orders o on o.laundry_id=c.laundry_id and o.customer_id=c.id
where c.laundry_id=p_shop and not c.archived group by c.id
$function$;

CREATE OR REPLACE FUNCTION nuvora_private.customer_account_directory(shop uuid, branch uuid, include_archived boolean, page_start integer)
 RETURNS TABLE(id uuid, name text, phone text, email text, address text, document_no text, document_type text, district text, created_at timestamp with time zone, orders_count bigint, spent numeric, last_order timestamp with time zone, archived boolean, amounts jsonb)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare enabled boolean;
begin
  if public.my_role(shop) is null or public.my_role(shop) not in ('owner','manager','cashier','operator')
    or (branch is not null and not coalesce(nuvora_private.branch_access(shop,branch),false)) then
    raise insufficient_privilege using message='Sin permiso para consultar clientes';
  end if;
  if page_start is null or page_start<0 then raise exception 'Página de clientes inválida'; end if;
  enabled:=exists(select from nuvora_private.billing_enabled where laundry_id=shop);
  return query with visible_branches as (
    select b.id from public.branches b where b.laundry_id=shop and (branch is null or b.id=branch)
      and nuvora_private.branch_access(shop,b.id)
  ), contacts as (
    select c.* from public.customers c where c.laundry_id=shop and (include_archived or not c.archived)
      order by c.id limit 250 offset page_start
  ), orders as (
    select o.customer_id,count(*) as cnt,max(o.created_at) last,
      coalesce(sum(o.total) filter(where o.paid_at is not null),0) as legacy_amount
    from public.orders o join visible_branches b on b.id=o.branch_id join contacts c on c.id=o.customer_id
    where o.laundry_id=shop group by o.customer_id
  ), money_by_currency as (
    select m.customer_id,m.currency,sum(case m.kind when 'payment' then m.amount else -m.amount end) as net
    from nuvora_private.financial_movements m join visible_branches b on b.id=m.branch_id join contacts c on c.id=m.customer_id
    where enabled and m.laundry_id=shop and m.kind in ('payment','payment_void','refund')
    group by m.customer_id,m.currency
  ), totals as (
    select m.customer_id,coalesce(sum(m.net) filter(where m.currency=l.currency),0) as local_total,
      jsonb_agg(jsonb_build_object('currency',m.currency,'net',m.net) order by m.currency) as by_currency
    from money_by_currency m join public.laundries l on l.id=shop group by m.customer_id
  )
  select c.id,c.name,c.phone,c.email,c.address,(case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end),(case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_type end),c.district,c.created_at,
    coalesce(o.cnt,0),case when enabled then coalesce(t.local_total,0) else coalesce(o.legacy_amount,0) end,
    o.last,c.archived,case when enabled then coalesce(t.by_currency,'[]'::jsonb) else null end
  from contacts c left join orders o on o.customer_id=c.id left join totals t on t.customer_id=c.id order by c.id;
end $function$;

CREATE OR REPLACE FUNCTION nuvora_private.customer_change(shop uuid, branch uuid, person uuid, expected bigint, operation text, fields jsonb, confirmed boolean)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  staff text:=public.my_role(shop)::text;
  previous public.customers%rowtype;
  match_key bigint;
  label text:=regexp_replace(btrim(fields->>'name'),'[[:space:]]+',' ','g');
  primary_phone text:=nullif(regexp_replace(fields->>'phone','[^0-9]','','g'),'');
  extra text:=nullif(regexp_replace(fields->>'contact_phone','[^0-9]','','g'),'');
  mail text:=nullif(lower(btrim(fields->>'email')),'');
  kind text:=fields->>'document_type';
  document text:=nullif(upper(regexp_replace(fields->>'document_no','[ -]','','g')),'');
  street text:=nullif(btrim(fields->>'address'),'');
  sector text:=nullif(btrim(fields->>'district'),'');
  hint text:=nullif(btrim(fields->>'location_hint'),'');
  notes text:=nullif(btrim(fields->>'service_notes'),'');
begin
  if coalesce(staff,'') not in ('owner','manager','cashier')
    or not exists(select from public.branches b where b.laundry_id=shop and (branch is null or b.id=branch)
      and nuvora_private.branch_access(shop,b.id)) then raise insufficient_privilege; end if;
  if operation is null or operation not in ('create','edit','archive','restore')
    or (operation='create')<>(person is null) then raise invalid_parameter_value; end if;
  if operation in ('archive','restore') and staff not in ('owner','manager') then raise insufficient_privilege; end if;
  if person is not null then
    select * into previous from public.customers c where c.id=person and c.laundry_id=shop for update;
    if not found or previous.record_revision is distinct from expected or previous.archived<>(operation='restore') then
      raise exception 'Ficha desactualizada' using errcode='P4090';
    end if;
    if operation in ('archive','restore') then
      update public.customers set archived=(operation='archive') where id=person and laundry_id=shop;
      return person;
    end if;
  end if;
  if label is null or length(label) not between 2 and 120 or label !~ '[A-Za-zÁÉÍÓÚÑáéíóúñüÜ]'
    or length(street)>300 or length(sector)>100 or length(hint)>240 or length(notes)>500
    or length(mail)>254 or mail !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
    or kind is null or kind not in ('cedula','passport')
    or (document is not null and (document is distinct from previous.document_no or kind<>previous.document_type)
      and case when kind='cedula' then document !~ '^[0-9]{11}$' else document !~ '^[A-Z0-9]{5,24}$' end)
    or (extra is not null and primary_phone is null) or extra=primary_phone
    or exists(select from unnest(array[fields->>'phone',fields->>'contact_phone']) v
      where btrim(v)<>'' and (v !~ '^[+0-9 ().-]+$' or length(regexp_replace(v,'[^0-9]','','g')) not between 7 and 15))
    then raise invalid_parameter_value using message='Comprueba los datos del cliente'; end if;
  -- Serialize only writes with shared normalized contacts. The subsequent
  -- statement takes a fresh READ COMMITTED snapshot after a competing commit.
  for match_key in
    select distinct pg_catalog.hashtextextended(shop::text||':'||token,0)
    from unnest(array['name:'||lower(label),'mail:'||mail,'tel:'||primary_phone,'tel:'||extra]) token
    where token is not null order by 1
  loop
    perform pg_catalog.pg_advisory_xact_lock(match_key);
  end loop;
  if not coalesce(confirmed,false) and exists(select from public.customers c where c.laundry_id=shop
    and c.id is distinct from person and (lower(c.name)=lower(label)
      or (mail is not null and lower(c.email)=mail)
      or regexp_replace(c.phone,'[^0-9]','','g') in (primary_phone,extra)
      or regexp_replace(c.contact_phone,'[^0-9]','','g') in (primary_phone,extra))) then
    raise exception 'Posible coincidencia de cliente' using errcode='P4091';
  end if;
  if person is null then
    insert into public.customers(laundry_id,name,phone,contact_phone,email,address,district,location_hint,service_notes,document_type,document_no)
      values(shop,label,primary_phone,extra,mail,street,sector,hint,notes,kind,document) returning id into person;
  else
    update public.customers set name=label,phone=primary_phone,contact_phone=extra,email=mail,address=street,district=sector,
      location_hint=hint,service_notes=notes,document_type=kind,document_no=document where laundry_id=shop and id=person;
  end if;
  return person;
end $function$;

CREATE OR REPLACE FUNCTION nuvora_private.customer_page(shop uuid, branch uuid, search text, page_start integer, state_filter text, sort_by text, with_stats boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare response jsonb; term text:=translate(lower(btrim(coalesce(search,''))),'áéíóúüñ','aeiouun');
  digits text:=regexp_replace(term,'[^0-9]','','g');
  doc text:=regexp_replace(term,'[ -]','','g');
  permitted uuid[];
begin
  if coalesce(public.my_role(shop)::text,'') not in ('owner','manager','cashier','operator') then
    raise insufficient_privilege;
  end if;
  select array_agg(b.id) into permitted from public.branches b where b.laundry_id=shop
    and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id);
  if permitted is null then raise insufficient_privilege; end if;
  if page_start is null or page_start<0 or length(search)>120 or state_filter is null
    or state_filter not in ('active','archived','all') or sort_by is null or sort_by not in ('name','recent','last','orders') then
    raise exception 'Filtros de clientes inválidos';
  end if;
  with activity as materialized (
    select o.customer_id,count(*) as cnt,max(o.created_at) as last_order
    from public.orders o where o.laundry_id=shop and o.branch_id=any(permitted)
      and (with_stats or sort_by in ('last','orders')) group by o.customer_id
  ), matching as materialized (
    select c.id,c.name,c.created_at,a.last_order,a.cnt
    from public.customers c left join activity a on a.customer_id=c.id
    where c.laundry_id=shop and (state_filter='all' or c.archived=(state_filter='archived'))
    and (term='' or strpos(translate(lower(c.name),'áéíóúüñ','aeiouun'),term)>0
      or strpos(lower(c.email),term)>0 or (doc<>'' and strpos(lower((case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end)),doc)>0)
      or (digits<>'' and term ~ '^[0-9+ ().-]+$' and
        (strpos(regexp_replace(c.phone,'[^0-9]','','g'),digits)>0 or strpos(c.contact_phone,digits)>0)))
  ), page as (
    select id,row_number() over w as pos from matching
    window w as (order by case when sort_by='recent' then created_at end desc,
      case when sort_by='last' then last_order end desc nulls last,
      case when sort_by='orders' then coalesce(cnt,0) end desc,name,id)
    order by pos limit 25 offset page_start
  )
  select jsonb_build_object('total',(select count(*) from matching),
    'stats',case when with_stats then (select jsonb_build_object(
      'customers',count(*),'archived',count(*) filter(where c.archived),
      'orders',coalesce(sum(a.cnt),0),'active',count(*) filter(where a.last_order>=
      date_trunc('month',now() at time zone 'America/Santo_Domingo') at time zone 'America/Santo_Domingo'))
      from public.customers c left join activity a on a.customer_id=c.id where c.laundry_id=shop) end,
    'rows',coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'phone',c.phone,
      'email',c.email,'district',c.district,'created_at',c.created_at,'archived',c.archived,'record_revision',c.record_revision,
      'orders_count',coalesce(a.cnt,0),'last_order',a.last_order) order by p.pos),'[]'::jsonb)) into response
  from page p join public.customers c on c.id=p.id
  left join lateral (select count(*) cnt,max(o.created_at) last_order from public.orders o
    where o.laundry_id=shop and o.branch_id=any(permitted) and o.customer_id=c.id) a on true;
  return response;
end $function$;

CREATE OR REPLACE FUNCTION nuvora_private.customer_profile(shop uuid, branch uuid, person uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare staff text:=public.my_role(shop)::text; info jsonb; ledger jsonb; permitted uuid[];
begin
  if coalesce(staff,'') not in ('owner','manager','cashier','operator') then raise insufficient_privilege; end if;
  select array_agg(b.id) into permitted from public.branches b where b.laundry_id=shop
    and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id);
  if permitted is null then raise insufficient_privilege; end if;
  select jsonb_build_object('id',c.id,'name',c.name,'phone',c.phone,'contact_phone',c.contact_phone,
    'email',c.email,'address',c.address,'location_hint',c.location_hint,'district',c.district,'service_notes',c.service_notes,
    'document_type',case when staff<>'operator' then c.document_type end,'document_no',case when staff<>'operator' then c.document_no end,
    'record_revision',c.record_revision,'archived',c.archived,'created_at',c.created_at)
  into info from public.customers c where c.id=person and c.laundry_id=shop;
  if info is null then raise insufficient_privilege; end if;
  if staff in ('owner','manager','cashier') and exists(select from nuvora_private.billing_enabled where laundry_id=shop) then
    with movements as (
      select currency,
        sum(case kind when 'invoice' then amount when 'credit_note' then -amount else 0 end) billed,
        sum(case kind when 'payment' then amount when 'payment_void' then -amount when 'refund' then -amount else 0 end) collected
      from nuvora_private.financial_movements where laundry_id=shop and customer_id=person and branch_id=any(permitted) group by currency
    ), debts as (
      select currency,sum(balance) pending from nuvora_private.receivable_balances
      where laundry_id=shop and customer_id=person and branch_id=any(permitted) group by currency
    ), funds as (
      select * from public.customer_available_balances(shop,branch,person)
    )
    select coalesce(jsonb_agg(jsonb_build_object('currency',currency,'billed',coalesce(billed,0),
      'collected',coalesce(collected,0),'pending',coalesce(pending,0),'free',coalesce(free,0),
      'reserved',coalesce(reserved,0)) order by currency),'[]'::jsonb)
    into ledger from movements full join debts using(currency) full join funds using(currency);
  end if;
  select info||jsonb_build_object('finance',ledger,'orders_count',count(*),'last_order',max(o.created_at)) into info
    from public.orders o where o.laundry_id=shop and o.customer_id=person and o.branch_id=any(permitted);
  return info;
end $function$;

CREATE OR REPLACE FUNCTION nuvora_private.workspace_customer_directory(shop uuid, branch uuid, include_archived boolean, search text, page_start integer, selected uuid DEFAULT NULL::uuid, include_stats boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
      select from unnest(array[c.name,c.phone,(case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end),c.email]) term where strpos(translate(lower(term),'áéíóúüñ','aeiouun'),translate(lower(trim(search)),'áéíóúüñ','aeiouun'))>0)
      or (regexp_replace(lower(trim(search)),'[^a-z0-9]','','g')<>'' and (strpos(regexp_replace(lower(coalesce(c.phone,'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0 or
      strpos(regexp_replace(lower(coalesce((case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end),'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0)))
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
    'rows',coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'phone',c.phone,'email',c.email,'address',c.address,'document_no',(case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end),
      'document_type',(case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_type end),'district',c.district,'created_at',c.created_at,'orders_count',coalesce(o.cnt,0),'spent',case when enabled then coalesce(t.local_total,0) else coalesce(o.legacy_amount,0) end,
      'last_order',o.last,'archived',c.archived,'amounts',case when enabled then coalesce(t.by_currency,'[]'::jsonb) else null end) order by c.name,c.id),'[]'::jsonb)) into response
  from page c left join page_orders o on o.customer_id=c.id left join totals t on t.customer_id=c.id;
  return response;
end $function$;

CREATE OR REPLACE FUNCTION nuvora_private.workspace_customer_search(shop uuid, search text, max_rows integer)
 RETURNS TABLE(id uuid, name text, phone text, document_no text, archived boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select c.id,c.name,c.phone,(case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end),c.archived from public.customers c
  where c.laundry_id=shop and public.my_role(shop) in ('owner','manager','cashier','operator') and not c.archived and length(trim(search)) between 1 and 120 and (
    strpos(translate(lower(c.name),'áéíóúüñ','aeiouun'),translate(lower(trim(search)),'áéíóúüñ','aeiouun'))>0
    or (regexp_replace(lower(trim(search)),'[^a-z0-9]','','g')<>'' and (
      strpos(regexp_replace(lower(coalesce(c.phone,'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0 or
      strpos(regexp_replace(lower(coalesce((case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end),'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0)))
  order by c.name,c.id limit greatest(1,least(coalesce(max_rows,20),50))
$function$;

CREATE OR REPLACE FUNCTION public.workspace_delivery_order_search(shop uuid, branch uuid, search text, page_start integer)
 RETURNS TABLE(id uuid, branch_id uuid, customer_id uuid, order_number text, customer_name text, phone text)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select o.id,o.branch_id,o.customer_id,o.order_number,c.name,c.phone
  from public.orders o join public.customers c on c.id=o.customer_id and c.laundry_id=o.laundry_id
  where o.laundry_id=shop and (branch is null or o.branch_id=branch) and o.status<>'cancelled' and page_start>=0 and length(coalesce(search,''))<=120
    and (coalesce(trim(search),'')='' or exists(select from unnest(array[o.id::text,o.order_number,c.name,c.phone,(nuvora_private.customer_identity(c.laundry_id,c.id)->>'number')]) term
      where strpos(translate(lower(term),'áéíóúüñ','aeiouun'),translate(lower(trim(search)),'áéíóúüñ','aeiouun'))>0))
  order by o.created_at desc,o.id limit 26 offset greatest(page_start,0)
$function$;

CREATE OR REPLACE FUNCTION nuvora_private.workspace_order_page(shop uuid, branch uuid, search text, order_state text, first_day date, last_day date, financial_state text, document_state text, page_start integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
          strpos(regexp_replace(lower(coalesce((case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end),'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0)))))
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
    'customers',coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'phone',c.phone,'document_no',(case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end),'archived',c.archived)) from public.customers c where c.laundry_id=shop and exists(select from public.orders p where p.id=any(ids) and p.customer_id=c.id)),'[]'::jsonb),
    'services',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'price',s.price,'unit',s.unit,'active',s.active)) from public.services s where s.laundry_id=shop and exists(select from public.orders p where p.id=any(ids) and p.service_id=s.id)),'[]'::jsonb),
    'finance',public.order_financial_statuses(shop,branch,ids)) into result
  from public.orders o where o.laundry_id=shop and o.branch_id=any(permitted) and o.id=any(ids);
  return result;
end $function$;
