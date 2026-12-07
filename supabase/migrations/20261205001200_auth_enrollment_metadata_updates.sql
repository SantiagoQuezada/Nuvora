-- Auth may populate admin app metadata in an UPDATE after inserting auth.users.
create trigger nuvora_staff_enrollment_updated after update of raw_app_meta_data on auth.users for each row
when (new.raw_app_meta_data ? 'nuvora_intake'
  and old.raw_app_meta_data->>'nuvora_intake' is distinct from new.raw_app_meta_data->>'nuvora_intake')
execute function nuvora_private.attach_new_staff();

create or replace function nuvora_private.capture_initial_credential() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if new.raw_app_meta_data->>'nuvora_password_change'='true' and
    (tg_op='INSERT' or old.raw_app_meta_data->>'nuvora_password_change' is distinct from 'true') then
    insert into nuvora_private.initial_credentials values(new.id,new.encrypted_password)
      on conflict(user_id) do nothing;
  elsif tg_op='UPDATE' and old.raw_app_meta_data->>'nuvora_password_change'='true'
    and new.raw_app_meta_data->>'nuvora_password_change' is distinct from 'true' then
    delete from nuvora_private.initial_credentials where user_id=new.id;
  end if;
  return new;
end $$;
