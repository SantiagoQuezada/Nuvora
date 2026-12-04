begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); employee uuid:=gen_random_uuid(); shop uuid;
begin
  insert into auth.users(id) values(owner_id),(manager_id),(employee);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  set local role authenticated;
  shop:=public.create_laundry('Privacidad de compensación','DOP');
  perform public.assign_staff(shop,manager_id,'manager');
  perform public.assign_staff(shop,employee,'operator');
  perform public.save_staff_pay_terms(shop,employee,'salary',23147.95);
  if not exists(select 1 from public.staff_pay_terms(shop,employee) where kind='salary' and value=23147.95) then
    raise exception 'El propietario no pudo guardar salario';
  end if;
  if exists(select 1 from public.audit_log where laundry_id=shop and to_jsonb(audit_log)::text like '%23147%') then raise exception 'Salario en auditoría'; end if;
  begin
    perform public.save_staff_pay_terms(shop,employee,'commission',100.01);
    raise exception 'Comisión superior a cien aceptada';
  exception when check_violation then null; end;
  perform set_config('request.jwt.claim.sub',manager_id::text,true);
  if exists(select 1 from public.staff_pay_terms(shop,employee)) then raise exception 'Compensación visible a administrador de sucursal'; end if;
  begin
    perform public.save_staff_pay_terms(shop,employee,'commission',20);
    raise exception 'Administrador de sucursal pudo escribir compensación';
  exception when raise_exception then if sqlerrm<>'Permiso denegado' then raise; end if; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.save_staff_pay_terms(shop,employee,null,null);
  if exists(select 1 from public.staff_pay_terms(shop,employee)) then raise exception 'No se eliminó la compensación'; end if;
end $$;
rollback;
