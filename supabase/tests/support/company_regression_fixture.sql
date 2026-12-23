-- Legacy financial fixtures intentionally model multiple synthetic tenants.
-- Load this file only after company_architecture.sql in the disposable CI database.
begin;
do $$
begin
  if current_database() !~ '^nuvora_(test|company_local[0-9]+)$'
    or not exists(select from pg_namespace where nspname='nuvora_company_test')
    or exists(select from pg_roles where rolname='supabase_admin') then
    raise exception 'El adaptador solo puede ejecutarse en la base sintética de pruebas';
  end if;
end $$;
drop index public.laundry_one_installation;
create or replace function nuvora_private.create_laundry(p_name text,p_currency text) returns uuid
language plpgsql security definer set search_path='' as $$
declare shop uuid;
begin
  if not nuvora_private.account_ready(auth.uid()) then raise exception 'Sesión requerida'; end if;
  insert into public.laundries(name,currency) values(btrim(p_name),upper(p_currency)) returning id into shop;
  insert into public.memberships(laundry_id,user_id,role) values(shop,auth.uid(),'owner');
  return shop;
end $$;
grant execute on function public.create_laundry(text,text),nuvora_private.create_laundry(text,text) to authenticated;
commit;

-- Legacy financial fixtures represent already authenticated administrative sessions.
-- Explicit AAL1 and AAL2 regressions execute before this test-only database default.
do $$ begin
  execute format('alter database %I set "request.jwt.claims" = %L',current_database(),
    '{"aal":"aal2","amr":[{"method":"totp"}]}');
end $$;
