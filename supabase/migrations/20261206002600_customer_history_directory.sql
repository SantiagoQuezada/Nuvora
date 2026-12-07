create function nuvora_private.customer_account_directory(shop uuid,branch uuid,include_archived boolean,page_start integer)
returns table(id uuid,name text,phone text,email text,address text,document_no text,document_type text,district text,
  created_at timestamptz,orders_count bigint,spent numeric,last_order timestamptz,archived boolean,amounts jsonb)
language plpgsql stable security definer set search_path='' as $$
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
  select c.id,c.name,c.phone,c.email,c.address,c.document_no,c.document_type,c.district,c.created_at,
    coalesce(o.cnt,0),case when enabled then coalesce(t.local_total,0) else coalesce(o.legacy_amount,0) end,
    o.last,c.archived,case when enabled then coalesce(t.by_currency,'[]'::jsonb) else null end
  from contacts c left join orders o on o.customer_id=c.id left join totals t on t.customer_id=c.id order by c.id;
end $$;
create function public.customer_account_directory(shop uuid,branch uuid,include_archived boolean,page_start integer)
returns table(id uuid,name text,phone text,email text,address text,document_no text,document_type text,district text,
  created_at timestamptz,orders_count bigint,spent numeric,last_order timestamptz,archived boolean,amounts jsonb)
language sql stable security invoker set search_path='' as $$
  select * from nuvora_private.customer_account_directory(shop,branch,include_archived,page_start)
$$;
revoke all on function public.customer_account_directory(uuid,uuid,boolean,integer),
  nuvora_private.customer_account_directory(uuid,uuid,boolean,integer) from public,anon,authenticated;
grant execute on function public.customer_account_directory(uuid,uuid,boolean,integer),
  nuvora_private.customer_account_directory(uuid,uuid,boolean,integer) to authenticated;
