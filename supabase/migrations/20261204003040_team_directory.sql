alter table public.memberships add column active boolean not null default true, add column staff_name text check(char_length(btrim(staff_name)) between 2 and 80);
alter policy membership_read on public.memberships using (user_id=(select auth.uid()) and active);
create or replace function public.my_role(p_laundry uuid) returns public.staff_role language sql stable security invoker set search_path='' as $$
select role from public.memberships where laundry_id=p_laundry and user_id=auth.uid() and active
$$;
create function nuvora_private.team_directory(p_shop uuid) returns table(id uuid,name text,email text,role public.staff_role,active boolean,last_login timestamptz)
language sql stable security definer set search_path='' as $$
select m.user_id,coalesce(m.staff_name,nullif(u.raw_user_meta_data->>'display_name',''),split_part(u.email,'@',1)),u.email::text,m.role,m.active,u.last_sign_in_at
from public.memberships m join auth.users u on u.id=m.user_id where m.laundry_id=p_shop and public.my_role(p_shop)='owner' order by m.role,m.user_id
$$;
create function public.team_directory(p_shop uuid) returns table(id uuid,name text,email text,role public.staff_role,active boolean,last_login timestamptz)
language sql stable security invoker set search_path='' as $$select * from nuvora_private.team_directory(p_shop)$$;
create function nuvora_private.save_staff(p_shop uuid,p_id uuid,p_email text,p_name text,p_role public.staff_role,p_active boolean) returns void
language plpgsql security definer set search_path='' as $$
declare member_id uuid;
begin
 if public.my_role(p_shop) is distinct from 'owner' or p_role='owner' then raise exception 'Permiso denegado'; end if;
 if p_id is null then
   select id into member_id from auth.users where lower(email)=lower(btrim(p_email)) and email_confirmed_at is not null;
   if member_id is null then raise exception 'Registro no disponible'; end if;
   insert into public.memberships(laundry_id,user_id,role,active,staff_name) values(p_shop,member_id,p_role,p_active,btrim(p_name));
 else
   update public.memberships set role=p_role,active=p_active,staff_name=btrim(p_name) where laundry_id=p_shop and user_id=p_id and role<>'owner';
   if not found then raise exception 'Registro no disponible'; end if;
 end if;
end $$;
create function public.save_staff(p_shop uuid,p_id uuid,p_email text,p_name text,p_role public.staff_role,p_active boolean) returns void
language sql security invoker set search_path='' as $$ select nuvora_private.save_staff(p_shop,p_id,p_email,p_name,p_role,p_active) $$;
revoke all on function public.team_directory(uuid),nuvora_private.team_directory(uuid),public.save_staff(uuid,uuid,text,text,public.staff_role,boolean),nuvora_private.save_staff(uuid,uuid,text,text,public.staff_role,boolean) from public,anon;
grant execute on function public.team_directory(uuid),nuvora_private.team_directory(uuid),public.save_staff(uuid,uuid,text,text,public.staff_role,boolean),nuvora_private.save_staff(uuid,uuid,text,text,public.staff_role,boolean) to authenticated;
