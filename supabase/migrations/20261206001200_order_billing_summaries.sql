create function nuvora_private.order_billing_summaries(shop uuid,customer uuid,orders uuid[])
returns table(order_id uuid,received numeric,balance numeric,invoice_number text,issued boolean)
language plpgsql stable security definer set search_path='' as $$
begin
 if public.my_role(shop) is null or public.my_role(shop) not in ('owner','manager','cashier','operator') then
  raise exception 'Sin permiso para consultar órdenes' using errcode='42501';
 end if;
 if orders is null or cardinality(orders)>25 then raise exception 'Página de órdenes inválida'; end if;
 if not exists(select from nuvora_private.billing_enabled where laundry_id=shop) then return; end if;
 return query
 select o.id,coalesce(p.received,0),case when o.status='cancelled' then null when o.paid_at is not null then 0
  else coalesce(b.balance,o.total-coalesce(p.received,0)) end,b.invoice_number,b.id is not null
 from public.orders o join public.laundries l on l.id=o.laundry_id
 left join nuvora_private.receivable_balances b on b.order_id=o.id
 left join lateral(select sum(nuvora_private.net_payment(p)) received
  from public.payments p where p.order_id=o.id and p.currency=coalesce(b.currency,l.currency)) p on true
 where o.laundry_id=shop and o.customer_id=customer and o.id=any(orders)
  and nuvora_private.branch_access(shop,o.branch_id);
end $$;
create function public.order_billing_summaries(shop uuid,customer uuid,orders uuid[])
returns table(order_id uuid,received numeric,balance numeric,invoice_number text,issued boolean)
language sql stable security invoker set search_path='' as $$
 select * from nuvora_private.order_billing_summaries(shop,customer,orders)
$$;
revoke all on function nuvora_private.order_billing_summaries(uuid,uuid,uuid[]),public.order_billing_summaries(uuid,uuid,uuid[]) from public,anon,authenticated;
grant execute on function nuvora_private.order_billing_summaries(uuid,uuid,uuid[]),public.order_billing_summaries(uuid,uuid,uuid[]) to authenticated;
