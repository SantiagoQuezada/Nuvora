create function nuvora_private.customer_billing_totals(shop uuid,branch uuid,customers uuid[])
returns table(customer_id uuid,spent numeric)
language plpgsql stable security definer set search_path='' as $$
begin
 if public.my_role(shop) is null or public.my_role(shop) not in ('owner','manager','cashier','operator') then
  raise exception 'Sin permiso para consultar clientes' using errcode='42501';
 end if;
 if branch is not null and not nuvora_private.branch_access(shop,branch) then
  raise exception 'Sin permiso para consultar esta sucursal' using errcode='42501';
 end if;
 if not exists(select from nuvora_private.billing_enabled where laundry_id=shop) then return; end if;
 if customers is null or cardinality(customers)>250 then raise exception 'Página de clientes inválida'; end if;
 return query
 select c.id,coalesce(sum(case m.kind when 'payment' then m.amount else -m.amount end),0)
 from public.customers c join public.laundries l on l.id=c.laundry_id
 left join nuvora_private.financial_movements m on m.laundry_id=c.laundry_id and m.customer_id=c.id
   and m.kind in ('payment','payment_void','refund') and m.currency=l.currency
   and (branch is null or m.branch_id=branch) and nuvora_private.branch_access(shop,m.branch_id)
 where c.laundry_id=shop and not c.archived and c.id=any(customers)
 group by c.id;
end $$;
create function public.customer_billing_totals(shop uuid,branch uuid,customers uuid[])
returns table(customer_id uuid,spent numeric) language sql stable security invoker set search_path='' as $$
 select * from nuvora_private.customer_billing_totals(shop,branch,customers)
$$;
revoke all on function nuvora_private.customer_billing_totals(uuid,uuid,uuid[]),public.customer_billing_totals(uuid,uuid,uuid[]) from public,anon,authenticated;
grant execute on function nuvora_private.customer_billing_totals(uuid,uuid,uuid[]),public.customer_billing_totals(uuid,uuid,uuid[]) to authenticated;
