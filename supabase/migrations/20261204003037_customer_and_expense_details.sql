alter table public.customers
  add column email text check (char_length(email) <= 254 and email ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'),
  add column address text check (char_length(address) <= 300),
  add column created_at timestamptz;
alter table public.customers alter column created_at set default now();
grant insert (email,address) on public.customers to authenticated;
alter table public.expenses add column notes text check (char_length(notes) <= 600);
grant insert (notes) on public.expenses to authenticated;
