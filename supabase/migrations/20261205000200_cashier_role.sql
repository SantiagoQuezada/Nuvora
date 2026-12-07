-- Commit the enum value before the policies refer to it.
alter type public.staff_role add value if not exists 'cashier';
