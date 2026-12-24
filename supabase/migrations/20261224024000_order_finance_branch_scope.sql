create or replace function nuvora_private.order_financial_statuses(shop uuid,branch uuid,ids uuid[])
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare staff public.staff_role:=public.my_role(shop); result jsonb;
begin
  if staff is null or staff not in ('owner','manager','cashier','operator')
    or (branch is not null and not coalesce(nuvora_private.branch_access(shop,branch),false)) then
    raise insufficient_privilege using message='Sin permiso para consultar estas órdenes';
  end if;
  if ids is null or cardinality(ids)>250 then raise exception 'Página de órdenes inválida'; end if;
  if not exists(select from nuvora_private.billing_enabled where laundry_id=shop) then
    return jsonb_build_object('enabled',false,'rows','[]'::jsonb);
  end if;
  with scoped as (
    select o.id,o.order_number,o.revision,o.total as provisional,o.status,o.paid_at,coalesce(i.currency,l.currency) as currency,
      i.id as invoice_id,i.invoice_number,i.status as document_status,i.total as invoice_total,
      coalesce(i.discount_total,0) as discount,coalesce(i.tax_total,0) as tax,
      coalesce(debt.credited,0) as credits,coalesce(debt.applied,0) as applied,
      coalesce(p.received,0) as received,coalesce(p.available,0) as available,coalesce(p.has_confirmed,false) as has_confirmed,
      case when o.status='cancelled' then null when debt.id is not null then debt.balance
        when o.paid_at is not null then 0 else o.total-coalesce(p.available,0) end as balance
    from public.orders o join public.laundries l on l.id=o.laundry_id
    left join public.invoices i on i.order_id=o.id and i.status in ('draft','issued')
    left join nuvora_private.receivable_balances debt on debt.id=i.id
    left join lateral (
      select sum(nuvora_private.net_payment(p)) as received,
        sum(nuvora_private.net_payment(p)-coalesce((
          select sum(nuvora_private.net_allocation(a)) from public.payment_allocations a where a.payment_id=p.id
        ),0)) filter(where p.source='manual') as available,
        bool_or(p.status='confirmed') as has_confirmed
      from public.payments p where p.order_id=o.id and p.currency=coalesce(i.currency,l.currency)
    ) p on true
    where o.laundry_id=shop and o.id=any(ids) and (branch is null or o.branch_id=branch)
      -- A requested branch was authorized above. For a consolidated
      -- view, resolve the permitted branch IDs independently of order rows.
      and (branch is not null or o.branch_id in (
        select b.id from public.branches b where b.laundry_id=shop
          and nuvora_private.branch_access(shop,b.id)
      ))
  ), summarized as (
    select scoped.*,
      case when status='cancelled' then 'cancelled'
        when paid_at is not null then 'historical'
        when balance<0 then 'inconsistent'
        when document_status='issued' then case
          when balance=0 and credits=invoice_total and credits>0 then 'compensated'
          when balance=0 and applied>0 then 'settled'
          when balance=0 then 'no_charge'
          when applied>0 then 'partial'
          else 'unpaid' end
        when balance=0 and available>0 then 'advance_covered'
        when balance=0 then 'no_charge'
        when available>0 then 'advance_partial'
        else 'no_advance' end as financial_status,
      case when status in ('cancelled','completed') then 'La orden está cerrada.'
        when paid_at is not null then 'La orden tiene un cobro histórico.'
        when document_status='issued' then 'La orden tiene una factura emitida.'
        when has_confirmed then 'La orden tiene movimientos financieros.'
        when staff='operator' then 'Tu rol permite avanzar el estado de la orden.' end as lock_reason
    from scoped
  )
  select coalesce(jsonb_agg(to_jsonb(s)-'status'-'paid_at'-'has_confirmed'
      ||jsonb_build_object('can_edit',lock_reason is null,'can_cancel',lock_reason is null and staff in ('owner','manager')) order by id),'[]'::jsonb)
  into result from summarized s;
  return jsonb_build_object('enabled',true,'rows',result);
end $$;

