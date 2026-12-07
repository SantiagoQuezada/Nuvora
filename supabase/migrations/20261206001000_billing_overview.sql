create function nuvora_private.billing_overview(shop uuid, branch uuid, first_day date, last_day date)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare zone constant text:='America/Santo_Domingo'; output jsonb;
begin
 if public.my_role(shop) is null or public.my_role(shop) not in ('owner','manager','cashier') then
  raise exception 'Sin permiso para consultar facturación' using errcode='42501';
 end if;
 if branch is not null then perform nuvora_private.billing_actor(shop,branch); end if;
 if not exists(select from nuvora_private.billing_enabled where laundry_id=shop) then
  return jsonb_build_object('enabled',false);
 end if;
 if (first_day is null)<>(last_day is null) or last_day<first_day or last_day-first_day>366 then
  raise exception 'Período inválido';
 end if;
 with scoped as (
  select b.id from public.branches b where b.laundry_id=shop and (branch is null or b.id=branch)
   and nuvora_private.branch_access(shop,b.id)
 ), grouped as (
  select case when first_day is not null then (m.occurred_at at time zone zone)::date end as day,m.currency,
   coalesce(sum(m.amount) filter(where m.kind='invoice'),0) billed,
   coalesce(sum(m.amount) filter(where m.kind='credit_note'),0) credited,
   coalesce(sum(m.amount) filter(where m.kind='payment'),0) received,
   coalesce(sum(m.amount) filter(where m.kind='payment_void'),0) voided,
   coalesce(sum(m.amount) filter(where m.kind='refund'),0) refunded,
   count(*) filter(where m.kind='payment') payments
  from nuvora_private.financial_movements m join scoped s on s.id=m.branch_id
  where m.laundry_id=shop and (first_day is null or
   (m.occurred_at>=first_day::timestamp at time zone zone and m.occurred_at<(last_day+1)::timestamp at time zone zone))
  group by 1,2
 )
 select jsonb_build_object('enabled',true,'rows',coalesce(jsonb_agg(to_jsonb(g) order by day,currency),'[]'))
 into output from grouped g;
 return output;
end $$;

create function public.billing_overview(shop uuid,branch uuid default null,first_day date default null,last_day date default null)
returns jsonb language sql stable security invoker set search_path='' as $$
 select nuvora_private.billing_overview(shop,branch,first_day,last_day)
$$;
revoke all on function nuvora_private.billing_overview(uuid,uuid,date,date),public.billing_overview(uuid,uuid,date,date)
 from public,anon,authenticated;
grant execute on function nuvora_private.billing_overview(uuid,uuid,date,date),public.billing_overview(uuid,uuid,date,date) to authenticated;
