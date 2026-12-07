-- The existing UUID remains the order identity and the new number is immutable.
create table nuvora_private.order_sequences (
  laundry_id uuid primary key references public.laundries,
  last_value bigint not null check(last_value>0)
);
revoke all on nuvora_private.order_sequences from public,anon,authenticated;
alter table public.orders add column order_number text;

create function nuvora_private.order_number_text(value bigint) returns text
language sql immutable set search_path='' as $$
  select 'ORD-'||lpad(value::text,greatest(6,length(value::text)),'0')
$$;
revoke all on function nuvora_private.order_number_text(bigint) from public,anon,authenticated;

-- The ALTER TABLE lock keeps concurrent sessions out throughout the backfill.
-- This data change writes only order_number and has no authenticated actor.
alter table public.orders disable trigger zz_order_branch_guard;
alter table public.orders disable trigger protect_billed_order;
with numbered as (
  select id,row_number() over(partition by laundry_id order by created_at,id) as sequence from public.orders
)
update public.orders o set order_number=nuvora_private.order_number_text(n.sequence)
from numbered n where n.id=o.id;
alter table public.orders enable trigger protect_billed_order;
alter table public.orders enable trigger zz_order_branch_guard;

insert into nuvora_private.order_sequences(laundry_id,last_value)
select laundry_id,count(*) from public.orders group by laundry_id;
alter table public.orders alter column order_number set not null,
  add constraint orders_commercial_number unique(laundry_id,order_number);

create function nuvora_private.assign_order_number() returns trigger
language plpgsql security definer set search_path='' as $$
declare value bigint;
begin
  if tg_op='UPDATE' then
    if new.order_number is distinct from old.order_number then raise exception 'El número de orden es inmutable'; end if;
    return new;
  end if;
  insert into nuvora_private.order_sequences(laundry_id,last_value) values(new.laundry_id,1)
  on conflict(laundry_id) do update set last_value=nuvora_private.order_sequences.last_value+1
  returning last_value into value;
  new.order_number:=nuvora_private.order_number_text(value);
  return new;
end $$;
revoke all on function nuvora_private.assign_order_number() from public,anon,authenticated;
create trigger order_number before insert or update of order_number on public.orders
  for each row execute function nuvora_private.assign_order_number();

create function nuvora_private.order_financial_statuses(shop uuid,branch uuid,ids uuid[])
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
      and nuvora_private.branch_access(shop,o.branch_id)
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

create function public.order_financial_statuses(shop uuid,branch uuid,ids uuid[])
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.order_financial_statuses(shop,branch,ids)
$$;
revoke all on function public.order_financial_statuses(uuid,uuid,uuid[]),nuvora_private.order_financial_statuses(uuid,uuid,uuid[])
  from public,anon,authenticated;
grant execute on function public.order_financial_statuses(uuid,uuid,uuid[]),nuvora_private.order_financial_statuses(uuid,uuid,uuid[])
  to authenticated;


create or replace function nuvora_private.bill_operations(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare ord public.orders;inv public.invoices;pid uuid;key uuid;report jsonb;iid uuid;outcome jsonb;actor uuid;term text;page integer;
begin
 perform nuvora_private.billing_scope(shop,branch);
 actor:=auth.uid();
 term:=left(trim(coalesce(payload->>'search','')),100);
 page:=greatest(0,least(coalesce((payload->>'page')::integer,0),100000));
 if command='orders' then
 select coalesce(jsonb_agg(to_jsonb(q) order by q.created_at desc,q.id),'[]') into outcome from (
 select o.id,o.created_at,o.revision,o.total provisional,c.name customer,i.id invoice,i.invoice_number,i.status,
 i.total invoice_total,i.due_at,coalesce(b.balance,o.total-coalesce(adv.paid,0)) balance,coalesce(adv.paid,0) received
 from public.orders o join public.customers c on c.id=o.customer_id
 left join public.invoices i on i.order_id=o.id and i.status in ('draft','issued')
 left join nuvora_private.receivable_balances b on b.id=i.id
 left join lateral (select sum(nuvora_private.net_payment(p)) paid from public.payments p where p.order_id=o.id) adv on true
 where o.laundry_id=shop and o.branch_id=$2 and o.status<>'cancelled' and o.paid_at is null
 and (term='' or c.name ilike '%'||term||'%' or o.id::text ilike '%'||term||'%' or o.order_number ilike '%'||term||'%' or i.invoice_number ilike '%'||term||'%')
 order by o.created_at desc,o.id limit 25 offset page*25) q;
 return outcome;
 elsif command='history' then
 select coalesce(jsonb_agg(to_jsonb(q) order by q.paid_at desc,q.id),'[]') into outcome from (
 select p.id,p.payment_number,p.paid_at,p.amount,p.currency,p.status,c.name customer,p.recorded_by_name_snapshot actor,
 (select count(*) from public.payment_items pi where pi.payment_id=p.id) methods
 from public.payments p join public.customers c on c.id=p.customer_id where p.laundry_id=shop and p.branch_id=$2
 and (term='' or c.name ilike '%'||term||'%' or p.payment_number ilike '%'||term||'%' or p.order_id::text ilike '%'||term||'%')
 order by p.paid_at desc,p.id limit 25 offset page*25) q;
 return outcome;
 elsif command='receivables' then
 select coalesce(jsonb_agg(to_jsonb(q) order by q.due_at nulls last,q.id),'[]') into outcome from (
 select b.*,greatest(0,(now() at time zone 'America/Santo_Domingo')::date-due_at) overdue_days from nuvora_private.receivable_balances b
 where b.laundry_id=shop and b.branch_id=$2 and b.balance>0 and (term='' or b.customer_name_snapshot ilike '%'||term||'%' or b.invoice_number ilike '%'||term||'%')
 order by b.due_at nulls last,b.id limit 25 offset page*25) q;
 return outcome;
 elsif command='receipt' then
 select r.snapshot||jsonb_build_object('status',p.status,'voided_at',v.voided_at,'void_reason',v.reason) into strict outcome
 from public.payment_receipts r join public.payments p on p.id=r.payment_id left join public.payment_voids v on v.payment_id=p.id
 where p.laundry_id=shop and p.branch_id=$2 and p.id=(payload->>'payment')::uuid;
 return outcome;
 end if;
 select * into strict ord from public.orders where id=(payload->>'order')::uuid and laundry_id=shop and branch_id=$2;
 iid:=(payload->>'invoice')::uuid;
 if iid is not null then select * into strict inv from public.invoices where id=iid and order_id=ord.id; end if;
 case command
 when 'draft' then
 iid:=nuvora_private.prepare_invoice(shop,ord.id,(payload->>'revision')::int,payload->>'condition',(payload->>'due')::date);
 perform nuvora_private.reprice_draft(iid);
 return to_jsonb(iid);
 when 'issue' then
 return to_jsonb(nuvora_private.issue_invoice(shop,ord.id,iid));
 when 'invoice' then
 if iid is null then raise exception 'Selecciona la factura'; end if;
 return to_jsonb(inv)||jsonb_build_object('order_number',ord.order_number,'lines',(select jsonb_agg(to_jsonb(i) order by position) from public.invoice_items i where invoice_id=iid));
 when 'collect' then
 return nuvora_private.collect_order(shop,ord.id,iid,payload->'methods',(payload->>'balance')::numeric,(payload->>'key')::uuid);
 else raise exception 'Operación desconocida';
 end case;
end $$;

create function nuvora_private.billing_orders_with_status(shop uuid,branch uuid,payload jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare orders jsonb; statuses jsonb; ids uuid[];
begin
  orders:=nuvora_private.bill_operations(shop,branch,'orders',payload);
  select coalesce(array_agg((row->>'id')::uuid),'{}'::uuid[]) into ids from jsonb_array_elements(orders) row;
  statuses:=nuvora_private.order_financial_statuses(shop,branch,ids)->'rows';
  return (select coalesce(jsonb_agg(o.row||jsonb_build_object('financial',s.row,'balance',s.row->'balance') order by o.position),'[]'::jsonb)
    from jsonb_array_elements(orders) with ordinality as o(row,position)
    left join jsonb_array_elements(statuses) as s(row) on s.row->>'id'=o.row->>'id');
end $$;
revoke all on function nuvora_private.billing_orders_with_status(uuid,uuid,jsonb) from public,anon,authenticated;

create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language sql security definer set search_path='' as $$
  select case
    when command='orders' then nuvora_private.billing_orders_with_status(shop,branch,payload)
    when command='collect' then nuvora_private.collect_reviewed_order(shop,branch,payload)
    when command in ('tax_access','tax_services','tax_save') then nuvora_private.configure_service_tax(shop,branch,command,payload)
    when command in ('draft','draft_discard') then nuvora_private.change_invoice_draft(shop,branch,command,payload)
    when command in ('draft_review','draft_discount','draft_update_terms','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line','refund_item','void_payment')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end
$$;
