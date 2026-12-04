begin;
do $$
declare
  owner_id uuid:=gen_random_uuid(); worker uuid:=gen_random_uuid(); shop uuid; ticket uuid;
  identity jsonb:='{"first":"Marta","last":"Díaz","kind":"passport","document":"AB123456","birth":"1994-05-08","work":{"nationality":"Colombiana","phone":"8095550101","started_on":"2026-01-01","shift":"morning","notes":"Dato interno"}}';
begin
  insert into auth.users(id) values(owner_id);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Prueba de expediente','DOP');
  ticket:=public.stage_staff(shop,owner_id,'expediente@example.invalid',identity,'cashier',true);
  insert into auth.users(id,email,raw_app_meta_data) values(worker,'expediente@example.invalid',jsonb_build_object('nuvora_intake',ticket));
  if not exists(select 1 from public.staff_work_directory(shop) where id=worker and work->>'phone'='8095550101' and work->>'nationality'='Colombiana') then
    raise exception 'Expediente incompleto';
  end if;
  begin
    perform public.edit_staff_profile(shop,worker,jsonb_set(identity,'{work,nationality}','""'),'cashier',true);
    raise exception 'Pasaporte sin nacionalidad aceptado';
  exception when raise_exception then if sqlerrm<>'Indica la nacionalidad' then raise; end if; end;
  begin
    perform public.edit_staff_profile(shop,worker,identity||'{"kind":"cedula","document":"123"}','cashier',true);
    raise exception 'Cédula inválida aceptada';
  exception when raise_exception then if sqlerrm<>'La cédula dominicana debe tener 11 dígitos' then raise; end if; end;
  perform public.edit_staff_profile(shop,worker,identity||'{"kind":"cedula","document":"00112345678"}','cashier',true);
  if not exists(select 1 from public.staff_work_directory(shop) where id=worker and work->>'nationality' is null)
    or exists(select 1 from public.audit_log where laundry_id=shop and to_jsonb(audit_log)::text like '%Dato interno%') then raise exception 'Edición o privacidad incorrecta'; end if;
  perform set_config('request.jwt.claim.sub',worker::text,true);
  if exists(select 1 from public.staff_work_directory(shop)) then raise exception 'Expediente visible fuera del alcance administrativo'; end if;
end $$;
rollback;
