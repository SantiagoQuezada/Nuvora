grant delete on public.expenses to authenticated;
create policy expenses_delete on public.expenses for delete to authenticated
  using (public.my_role(laundry_id) in ('owner','manager'));

