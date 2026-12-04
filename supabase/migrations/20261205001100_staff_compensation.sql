create table nuvora_private.staff_compensation(
  laundry_id uuid not null, user_id uuid not null,
  kind text not null check(kind in ('salary','commission')),
  value numeric(12,2) not null check(value>0 and value<>'NaN'::numeric and (kind<>'commission' or value<=100)),
  primary key(laundry_id,user_id),
  foreign key(laundry_id,user_id) references public.memberships on delete cascade
);
alter table nuvora_private.staff_compensation enable row level security;
revoke all on nuvora_private.staff_compensation from public,anon,authenticated;

create function nuvora_private.staff_pay_terms(shop uuid,member uuid)
returns table(kind text,value numeric) language sql stable security definer set search_path='' as $$
  select p.kind,p.value from nuvora_private.staff_compensation p
  where p.laundry_id=shop and p.user_id=member and public.my_role(shop)='owner'
$$;
create function public.staff_pay_terms(shop uuid,member uuid) returns table(kind text,value numeric)
language sql stable security invoker set search_path='' as $$ select * from nuvora_private.staff_pay_terms(shop,member) $$;

create function nuvora_private.save_staff_pay_terms(shop uuid,member uuid,p_kind text,p_value numeric)
returns void language plpgsql security definer set search_path='' as $$
begin
  if public.my_role(shop) is distinct from 'owner' or not exists(
    select 1 from public.memberships where laundry_id=shop and user_id=member
  ) then raise exception 'Permiso denegado'; end if;
  if p_kind is null and p_value is null then
    delete from nuvora_private.staff_compensation where laundry_id=shop and user_id=member;
  else
    if p_kind is null or p_kind not in ('salary','commission') or p_value is null or p_value<>round(p_value,2)
      then raise exception 'Salario o comisión inválido'; end if;
    insert into nuvora_private.staff_compensation(laundry_id,user_id,kind,value) values(shop,member,p_kind,p_value)
    on conflict(laundry_id,user_id) do update set kind=excluded.kind,value=excluded.value
    where (staff_compensation.kind,staff_compensation.value) is distinct from (excluded.kind,excluded.value);
  end if;
  if found then
    -- Keep payroll events and amounts out of the branch administrator's view.
    perform nuvora_private.append_audit(shop,null,auth.uid(),'staff_edited',member);
  end if;
end $$;
create function public.save_staff_pay_terms(shop uuid,member uuid,p_kind text,p_value numeric) returns void
language sql security invoker set search_path='' as $$ select nuvora_private.save_staff_pay_terms(shop,member,p_kind,p_value) $$;
revoke all on function public.staff_pay_terms(uuid,uuid),nuvora_private.staff_pay_terms(uuid,uuid),public.save_staff_pay_terms(uuid,uuid,text,numeric),nuvora_private.save_staff_pay_terms(uuid,uuid,text,numeric) from public,anon,authenticated;
grant execute on function public.staff_pay_terms(uuid,uuid),nuvora_private.staff_pay_terms(uuid,uuid),public.save_staff_pay_terms(uuid,uuid,text,numeric),nuvora_private.save_staff_pay_terms(uuid,uuid,text,numeric) to authenticated;
