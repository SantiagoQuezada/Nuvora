alter table public.audit_log add column billing_event_id bigint unique references public.billing_events;
alter table public.audit_log drop constraint audit_log_action_check;
alter table public.audit_log add constraint audit_log_action_check check (action in (
  'order_created','order_edited','order_status','order_cancelled','payment_recorded',
  'delivery_scheduled','delivery_updated','delivery_completed','expense_created','expense_removed',
  'branch_created','branch_edited','branch_enabled','branch_disabled','branch_deleted',
  'staff_created','staff_edited','staff_enabled','staff_disabled',
  'access_granted','access_removed','recovery_requested','initial_password_changed',
  'invoice_drafted','invoice_draft_discarded','draft_discount_changed','draft_terms_changed','invoice_issued',
  'payment_confirmed','payment_funds_applied','payment_voided','payment_refunded','credit_issued','service_tax_changed'
));
create function nuvora_private.project_billing_activity() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  insert into public.audit_log(laundry_id,branch_id,actor_id,action,entity_id,occurred_at,billing_event_id)
    values(new.laundry_id,new.branch_id,new.actor,new.action,new.entity_id,new.occurred_at,new.id);
  return null;
end $$;
revoke all on function nuvora_private.project_billing_activity() from public,anon,authenticated;
create trigger project_finance_activity after insert on public.billing_events
  for each row execute function nuvora_private.project_billing_activity();

insert into public.audit_log(laundry_id,branch_id,actor_id,action,entity_id,occurred_at,billing_event_id)
select laundry_id,branch_id,actor,action,entity_id,occurred_at,id from public.billing_events
on conflict(billing_event_id) do nothing;

create function public.staff_financial_activity_totals(shop uuid,member uuid,branch uuid)
returns table(orders_handled bigint,deliveries_completed bigint,payments_recorded bigint)
language sql stable security invoker set search_path='' as $$
  select count(distinct entity_id) filter(where action in ('order_created','order_edited','order_status','order_cancelled')),
    count(distinct entity_id) filter(where action='delivery_completed'),
    count(distinct entity_id) filter(where action in ('payment_confirmed','payment_recorded'))
  from public.audit_log where laundry_id=shop and actor_id=member and (branch is null or branch_id=branch)
$$;
revoke all on function public.staff_financial_activity_totals(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.staff_financial_activity_totals(uuid,uuid,uuid) to authenticated;

create function nuvora_private.customer_available_balances(shop uuid,branch uuid,customer uuid)
returns table(currency text,free numeric,reserved numeric)
language plpgsql stable security definer set search_path='' as $$
begin
  if public.my_role(shop) is null or public.my_role(shop) not in ('owner','manager','cashier','operator')
    or (branch is not null and not coalesce(nuvora_private.branch_access(shop,branch),false)) then
    raise insufficient_privilege using message='Sin permiso para consultar este cliente';
  end if;
  if not exists(select from nuvora_private.billing_enabled where laundry_id=shop) then return; end if;
  return query with eligible as (
    select p.currency,nuvora_private.available_payment_funds(p) as amount,
      p.order_id is not null and not exists(select from public.invoices i where i.order_id=p.order_id and i.status='issued') as is_reserved
    from public.payments p where p.laundry_id=shop and p.customer_id=customer and p.source='manual'
      and p.status='confirmed' and (branch is null or p.branch_id=branch) and nuvora_private.branch_access(shop,p.branch_id)
  )
  select e.currency,coalesce(sum(amount) filter(where not is_reserved),0),coalesce(sum(amount) filter(where is_reserved),0)
  from eligible e where amount>0 group by e.currency order by e.currency;
end $$;
create function public.customer_available_balances(shop uuid,branch uuid,customer uuid)
returns table(currency text,free numeric,reserved numeric)
language sql stable security invoker set search_path='' as $$
  select * from nuvora_private.customer_available_balances(shop,branch,customer)
$$;
revoke all on function public.customer_available_balances(uuid,uuid,uuid),nuvora_private.customer_available_balances(uuid,uuid,uuid)
  from public,anon,authenticated;
grant execute on function public.customer_available_balances(uuid,uuid,uuid),nuvora_private.customer_available_balances(uuid,uuid,uuid)
  to authenticated;
