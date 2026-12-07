-- Run transactionally in a maintenance window before enabling multiple branches.
do $$ begin
  if exists(select 1 from public.branches where not is_main) then
    raise exception 'Export and reconcile secondary branches before rolling back';
  end if;
end $$;
drop trigger order_no_new_wallet on public.orders;
drop trigger order_default_branch on public.orders;
drop trigger delivery_default_branch on public.deliveries;
drop trigger expense_default_branch on public.expenses;
drop trigger membership_main_branch on public.memberships;
drop trigger laundry_main_branch on public.laundries;
drop function nuvora_private.prevent_new_wallet_payment();
drop function nuvora_private.default_operation_branch();
drop function nuvora_private.assign_main_branch();
drop function nuvora_private.add_main_branch();
alter table public.deliveries drop column branch_id;
alter table public.orders drop column branch_id;
alter table public.expenses drop column branch_id;
drop table public.membership_branches;
drop table public.branches;
update public.laundries l set currency=b.currency
from nuvora_private.branch_model_currency_backup b where l.id=b.laundry_id;
drop table nuvora_private.branch_model_currency_backup;
