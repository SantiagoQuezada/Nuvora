insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('staff-photos','staff-photos',false,2097152,array['image/webp']);

create function nuvora_private.staff_photo_access(object_name text,change_photo boolean)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare parts text[]:=string_to_array(object_name,'/'); shop uuid; member uuid;
begin
  if object_name !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.webp$'
    then return false; end if;
  shop:=parts[1]::uuid;
  member:=left(parts[2],-5)::uuid;
  return (not change_photo and member=(select auth.uid()) and public.my_role(shop) is not null)
    or nuvora_private.staff_scope(shop,member,change_photo);
end $$;
revoke all on function nuvora_private.staff_photo_access(text,boolean) from public,anon,authenticated;
grant execute on function nuvora_private.staff_photo_access(text,boolean) to authenticated;
create policy staff_photos_read on storage.objects for select to authenticated
  using(bucket_id='staff-photos' and nuvora_private.staff_photo_access(name,false));
create function public.may_manage_staff_photo(shop uuid,member uuid) returns boolean
language sql stable security invoker set search_path='' as $$
  select nuvora_private.staff_photo_access(shop::text||'/'||member::text||'.webp',true)
$$;
revoke all on function public.may_manage_staff_photo(uuid,uuid) from public,anon,authenticated;
grant execute on function public.may_manage_staff_photo(uuid,uuid) to authenticated;
