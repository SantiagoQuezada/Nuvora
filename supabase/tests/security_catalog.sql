begin;

-- Exercise the migration owner's defaults on freshly created application objects.
create table public.security_default_probe(id int);
alter table public.security_default_probe enable row level security;
create sequence public.security_sequence_probe;
create function public.security_function_probe() returns integer
language sql set search_path='' as $$ select 1 $$;

do $$
declare
  object record;
  api_role text;
  allowed_service_routines regprocedure[]:=array[
    'public.initialize_company(text,uuid)'::regprocedure,
    'public.check_initial_password(uuid,text)'::regprocedure,
    'public.stage_staff(uuid,uuid,text,jsonb,public.staff_role,boolean)'::regprocedure,
    'public.discard_staff_intake(uuid)'::regprocedure,
    'public.record_logo_scan(uuid,uuid,text)'::regprocedure
  ];
  financial_relations regclass[]:=array[
    'public.cash_movements'::regclass,'nuvora_private.cash_closures'::regclass,
    'nuvora_private.cash_counts'::regclass,'nuvora_private.cash_count_reviews'::regclass,
    'nuvora_private.cash_post_close_corrections'::regclass,'public.expense_disbursements'::regclass,
    'public.payments'::regclass,'public.payment_items'::regclass,'public.payment_allocations'::regclass,
    'public.payment_voids'::regclass,'public.payment_receipts'::regclass,'public.refunds'::regclass,
    'public.invoices'::regclass,'public.invoice_items'::regclass,'public.credit_notes'::regclass,
    'nuvora_private.cash_request_receipts'::regclass,'public.security_default_probe'::regclass
  ];
  relation regclass;
begin
  foreach api_role in array array['anon','authenticated','service_role'] loop
    if has_schema_privilege(api_role,'public','create')
      or has_schema_privilege(api_role,'nuvora_private','create')
      or has_function_privilege(api_role,'public.security_function_probe()','execute')
      or has_sequence_privilege(api_role,'public.security_sequence_probe','usage,select,update') then
      raise exception 'Privilegios predeterminados o de esquema excesivos para %',api_role; end if;
  end loop;
  if has_schema_privilege('anon','nuvora_private','usage') then
    raise exception 'Anon puede acceder al esquema privado'; end if;
  for object in
    select c.oid,c.relkind,c.relrowsecurity from pg_class c join pg_namespace n on n.oid=c.relnamespace
    where n.nspname in ('public','nuvora_private') and c.relkind in ('r','p','v','m','S')
      and not exists(select from pg_depend d where d.classid='pg_class'::regclass and d.objid=c.oid and d.deptype='e')
  loop
    if object.relkind='S' then
      if has_sequence_privilege('anon',object.oid,'select,update,usage')
        or has_sequence_privilege('service_role',object.oid,'select,update,usage') then
        raise exception 'Secuencia con privilegios excesivos: %',object.oid::regclass; end if;
    elsif (object.relkind in ('r','p') and not object.relrowsecurity)
      or has_table_privilege('anon',object.oid,'select,insert,update,delete,truncate,references,trigger,maintain')
      or has_any_column_privilege('anon',object.oid,'select,insert,update,references')
      or has_table_privilege('service_role',object.oid,'select,insert,update,delete,truncate,references,trigger,maintain')
      or has_any_column_privilege('service_role',object.oid,'select,insert,update,references')
      or has_table_privilege('authenticated',object.oid,'truncate,trigger,maintain')
      or (object.relkind in ('v','m') and has_table_privilege('authenticated',object.oid,'select')
        and not exists(select from pg_class c where c.oid=object.oid and 'security_invoker=true'=any(c.reloptions))) then
      raise exception 'Relación con protección insuficiente: %',object.oid::regclass;
    end if;
  end loop;
  for object in
    select p.* from pg_proc p join pg_namespace n on n.oid=p.pronamespace
    where n.nspname in ('public','nuvora_private') and p.prokind in ('f','p')
      and not exists(select from pg_depend d where d.classid='pg_proc'::regclass and d.objid=p.oid and d.deptype='e')
  loop
    if has_function_privilege('anon',object.oid,'execute')
      or exists(select from aclexplode(coalesce(object.proacl,acldefault('f',object.proowner))) g
        where g.grantee=0 and g.privilege_type='EXECUTE')
      or has_function_privilege('service_role',object.oid,'execute') is distinct from
        (object.oid::regprocedure=any(allowed_service_routines))
      or (object.prosecdef and not exists(select from unnest(object.proconfig) config
        where config in ('search_path=""','search_path=')))
      or (object.pronamespace='public'::regnamespace and object.prosecdef
        and has_function_privilege('authenticated',object.oid,'execute'))
      or (object.prorettype='trigger'::regtype and has_function_privilege('authenticated',object.oid,'execute')) then
      raise exception 'Rutina con privilegios excesivos: %',object.oid::regprocedure;
    end if;
  end loop;
  foreach relation in array financial_relations loop
    if has_table_privilege('authenticated',relation,'select,insert,update,delete,truncate')
      or has_any_column_privilege('authenticated',relation,'select,insert,update,references') then
      raise exception 'Acceso financiero directo: %',relation; end if;
  end loop;
end $$;

set local role service_role;
do $$
begin
  begin
    truncate public.payments cascade;
    raise exception 'service_role pudo truncar el historial';
  exception when insufficient_privilege then null; end;
  begin
    update public.memberships set active=false;
    raise exception 'service_role pudo modificar membresías directamente';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
rollback;
