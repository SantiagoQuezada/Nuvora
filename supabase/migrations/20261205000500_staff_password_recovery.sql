create function nuvora_private.may_recover_staff(shop uuid,member uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select member is distinct from (select auth.uid())
    and nuvora_private.staff_scope(shop,member,true)
    and exists(select 1 from public.memberships
      where laundry_id=shop and user_id=member and active and role<>'owner')
$$;
create function public.may_recover_staff(shop uuid,member uuid) returns boolean
language sql stable security invoker set search_path='' as $$
  select nuvora_private.may_recover_staff(shop,member)
$$;
revoke all on function public.may_recover_staff(uuid,uuid),nuvora_private.may_recover_staff(uuid,uuid) from public,anon,authenticated;
grant execute on function public.may_recover_staff(uuid,uuid),nuvora_private.may_recover_staff(uuid,uuid) to authenticated;
