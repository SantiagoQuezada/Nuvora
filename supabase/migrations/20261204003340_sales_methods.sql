alter table public.orders drop constraint orders_payment_method_check,
  add constraint orders_payment_method_check check
    (payment_method in ('cash','card','transfer','wallet','debit','credit'));
