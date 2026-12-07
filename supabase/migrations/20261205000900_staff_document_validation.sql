-- Apply strict validation to new or changed documents while preserving old records.
alter function nuvora_private.write_staff_identity(uuid,uuid,jsonb) rename to write_staff_identity_and_work;
create function nuvora_private.write_staff_identity(shop uuid,member uuid,d jsonb)
returns void language plpgsql set search_path='' as $$
declare unchanged boolean; kind text:=d->>'kind'; document text:=upper(trim(d->>'document'));
begin
  select exists(select 1 from nuvora_private.staff_identity
    where laundry_id=shop and user_id=member and document_type=kind and document_no=document) into unchanged;
  if not unchanged or d ? 'work' then
    if kind='cedula' and document !~ '^[0-9]{11}$' then
      raise exception 'La cédula dominicana debe tener 11 dígitos';
    end if;
    if kind='passport' and coalesce(char_length(btrim(d->'work'->>'nationality')),0)<2 then
      raise exception 'Indica la nacionalidad';
    end if;
  end if;
  perform nuvora_private.write_staff_identity_and_work(shop,member,d);
end $$;
revoke all on function nuvora_private.write_staff_identity(uuid,uuid,jsonb) from public,anon,authenticated;
