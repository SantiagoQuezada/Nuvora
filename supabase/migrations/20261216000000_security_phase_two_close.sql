-- Scope legacy correction keys without changing the one-void-per-payment identity.
alter table public.payment_voids add column laundry_id uuid;
update public.payment_voids v set laundry_id=p.laundry_id from public.payments p where p.id=v.payment_id;
alter table public.payment_voids alter column laundry_id set not null;
alter table public.payments add constraint payments_company_id_key unique(laundry_id,id);
alter table public.payment_voids
  add constraint payment_voids_company_payment_fkey foreign key(laundry_id,payment_id)
    references public.payments(laundry_id,id),
  add constraint payment_voids_company_request_key unique(laundry_id,request_key),
  drop constraint payment_voids_request_key_key;

create function nuvora_private.set_void_company() returns trigger
language plpgsql set search_path='' as $$
begin
  if new.laundry_id is null then
    select p.laundry_id into strict new.laundry_id from public.payments p where p.id=new.payment_id;
  end if;
  return new;
end $$;
create trigger set_void_company before insert on public.payment_voids
for each row execute function nuvora_private.set_void_company();

-- Storage's authorization probe rolls back before deferred constraints run.
-- Final object rows must contain size and MIME even when the probe omitted them.
create function nuvora_private.require_expense_object_metadata() returns trigger
language plpgsql set search_path='' as $$
begin
  if exists(select from storage.objects o where o.id=new.id and o.bucket_id='expense-evidence') then
    raise insufficient_privilege using message='Faltan los metadatos obligatorios del comprobante';
  end if;
  return null;
end $$;
create constraint trigger expense_evidence_metadata_required
after insert on storage.objects deferrable initially deferred
for each row when (new.bucket_id='expense-evidence' and
  (new.metadata->>'size' is null or new.metadata->>'mimetype' is null))
execute function nuvora_private.require_expense_object_metadata();

create function nuvora_private.protect_expense_object() returns trigger
language plpgsql set search_path='' as $$
begin
  if (old.bucket_id='expense-evidence' or new.bucket_id='expense-evidence') and
    (old.bucket_id,old.name,old.version,old.metadata->>'size',old.metadata->>'mimetype') is distinct from
    (new.bucket_id,new.name,new.version,new.metadata->>'size',new.metadata->>'mimetype') then
    raise insufficient_privilege using message='Los datos de un comprobante confirmado son permanentes';
  end if;
  return new;
end $$;
create trigger protect_expense_object before update on storage.objects
for each row execute function nuvora_private.protect_expense_object();

alter table public.expense_attachments add column content_sha256 text
  check(content_sha256 ~ '^[0-9a-f]{64}$');
create unique index expense_attachment_content_per_actor
  on public.expense_attachments(expense_id,created_by,content_sha256) where content_sha256 is not null;

create function nuvora_private.expense_evidence_status(object_path text,mime text,bytes integer,fingerprint text)
returns text language plpgsql security definer set search_path='' as $$
declare f public.expense_attachments;
begin
  select * into f from public.expense_attachments a where a.path=object_path and a.created_by=auth.uid();
  if not found or f.mime is distinct from mime or f.size_bytes is distinct from bytes
    or (f.content_sha256 is not null and f.content_sha256 is distinct from fingerprint)
    or not nuvora_private.expense_attachment_access(object_path,false) then return 'unavailable'; end if;
  if exists(select from storage.objects o where o.bucket_id='expense-evidence' and o.name=f.path
    and o.metadata->>'mimetype'=f.mime and o.metadata->>'size'=f.size_bytes::text) then return 'uploaded'; end if;
  if nuvora_private.expense_attachment_access(object_path,true,jsonb_build_object('mimetype',mime,'size',bytes)) then
    return 'reserved';
  end if;
  return 'unavailable';
end $$;
create function public.expense_evidence_status(object_path text,mime text,bytes integer,fingerprint text)
returns text language sql security invoker set search_path='' as $$
  select nuvora_private.expense_evidence_status(object_path,mime,bytes,fingerprint)
$$;
grant execute on function public.expense_evidence_status(text,text,integer,text),
  nuvora_private.expense_evidence_status(text,text,integer,text) to authenticated;


create or replace function nuvora_private.post_payment_correction(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=nuvora_private.billing_actor(shop,branch,true);
  pid uuid:=(payload->>'payment')::uuid; attempt_key uuid:=(payload->>'key')::uuid;
  reason text:=trim(payload->>'reason'); reference text:=trim(payload->>'reference');
  prior public.payment_voids; rid uuid;
begin
  if attempt_key is null or coalesce(length(reason),0) not between 3 and 500 then raise exception 'Falta la clave o el motivo de la corrección'; end if;
  if not exists(select from public.payments where id=pid and laundry_id=shop and branch_id=$2 and source='manual') then
    raise exception 'Cobro no disponible para corregir';
  end if;
  if command='void_payment' then
    select * into prior from public.payment_voids where laundry_id=shop and payment_id=pid;
    if found then
      if prior.request_key=attempt_key and prior.voided_by=actor and prior.reason=reason then return 'true'::jsonb; end if;
      raise exception 'El cobro ya fue anulado';
    end if;
    if exists(select from public.payment_voids where laundry_id=shop and request_key=attempt_key) then
      raise exception 'Clave de operación reutilizada' using errcode='NV003';
    end if;
    perform nuvora_private.void_collection(shop,pid,reason);
    update public.payment_voids set request_key=attempt_key where laundry_id=shop and payment_id=pid;
    return 'true'::jsonb;
  end if;
  if coalesce(length(reference),0) not between 1 and 60 or reference ~ '^[0-9][0-9 -]{11,}[0-9]$' then
    raise exception 'Escribe una referencia de devolución sin números completos de tarjetas o cuentas';
  end if;
  rid:=nuvora_private.refund_item(shop,pid,(payload->>'line')::uuid,payload->>'amount',reason,reference,attempt_key);
  if exists(select from public.refunds where id=rid and receipt_number is null) then
    update public.refunds set receipt_number=nuvora_private.billing_number(shop,'internal_refund','DEV') where id=rid;
  end if;
  return to_jsonb(rid);
end $$;

create or replace function nuvora_private.check_delivery() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  if (select auth.uid()) is null then raise exception 'Sesión requerida'; end if;
  if tg_op='UPDATE' and (old.laundry_id,old.order_id,old.branch_id) is distinct from
    (new.laundry_id,new.order_id,new.branch_id) then
    raise insufficient_privilege using message='La orden y la sucursal del reparto son permanentes';
  end if;
  if new.courier_id is not null and (tg_op='INSERT' or new.courier_id is distinct from old.courier_id
      or new.scheduled_at is distinct from old.scheduled_at
      or (new.status='scheduled' and old.status='failed')) then
    perform 1 from auth.users where id=new.courier_id for share;
    perform 1 from public.memberships
      where (laundry_id,user_id)=(new.laundry_id,new.courier_id) and active and role='courier' for share;
    if not found or not nuvora_private.account_ready(new.courier_id) then
      raise insufficient_privilege using message='Repartidor inválido';
    end if;
    perform 1 from public.branches
      where (laundry_id,id)=(new.laundry_id,new.branch_id) and active for share;
    if not found then raise insufficient_privilege using message='Sucursal no autorizada'; end if;
    perform 1 from public.membership_branches
      where (laundry_id,branch_id,user_id)=(new.laundry_id,new.branch_id,new.courier_id) for share;
    if not found then raise insufficient_privilege using message='Repartidor sin acceso a esta sucursal'; end if;
  end if;
  if tg_op='UPDATE' then
    if public.my_role(new.laundry_id)='courier' and
      (new.scheduled_at is distinct from old.scheduled_at or new.courier_id is distinct from old.courier_id)
    then raise exception 'Solo el personal de operaciones puede reprogramar'; end if;
    if new.status <> old.status and not (
      (old.status='scheduled' and new.status='in_transit') or
      (old.status='in_transit' and new.status in ('delivered','failed')) or
      (old.status='failed' and new.status='scheduled' and public.my_role(new.laundry_id)<>'courier')
    ) then raise exception 'Cambio de estado inválido'; end if;
  end if;
  return new;
end $$;

create or replace function nuvora_private.consume_edge_limit(p_action text) returns boolean
language plpgsql security definer set search_path='' as $$
declare
  actor_id uuid:=auth.uid();
  instant timestamptz:=clock_timestamp();
  allowance integer:=case p_action when 'staff-account' then 12 when 'staff-provision' then 30 when 'staff-initial-password' then 12 when 'staff-recovery' then 12 when 'staff-photo' then 20 when 'expense-evidence' then 20 end;
  accepted boolean;
begin
  if allowance is null or actor_id is null or not exists(
    select from auth.users u where u.id=actor_id and u.deleted_at is null
      and (u.banned_until is null or u.banned_until<=instant)
  ) then return false; end if;
  insert into nuvora_private.edge_rate_limits as counters(actor,action,started_at,hits)
  values(actor_id,p_action,instant,1)
  on conflict(actor,action) do update set
    started_at=case when counters.started_at<=instant-interval '5 minutes' then instant else counters.started_at end,
    hits=case when counters.started_at<=instant-interval '5 minutes' then 1 else counters.hits+1 end
  where counters.started_at<=instant-interval '5 minutes' or counters.hits<allowance
  returning true into accepted;
  return coalesce(accepted,false);
end $$;
create or replace function nuvora_private.expense_reserve_attachment(shop uuid,branch_key uuid,payload jsonb) returns text
language plpgsql set search_path='' as $$
declare staff public.staff_role:=nuvora_private.expense_scope(shop,branch_key,true);
  e public.expenses; prior public.expense_attachments; attachment uuid:=gen_random_uuid(); object_path text;
  mime_type text:=payload->>'mime'; bytes integer:=(payload->>'size')::integer;
  file_name text:=btrim(payload->>'name'); fingerprint text:=payload->>'fingerprint';
begin
  select * into e from public.expenses where (laundry_id,branch_id,id)=(shop,branch_key,(payload->>'id')::uuid) for update;
  if not found or (staff='cashier' and e.created_by<>auth.uid()) then raise insufficient_privilege; end if;

  if mime_type is null or mime_type not in ('application/pdf','image/jpeg','image/png') or bytes is null or bytes not between 1 and 10485760
    or coalesce(length(file_name),0) not between 1 and 160 or file_name ~ '[[:cntrl:]/\\]' then
    raise exception 'Adjunta un PDF, JPG o PNG de hasta 10 MB' using errcode='NV005'; end if;
  if fingerprint is not null then
    if fingerprint !~ '^[0-9a-f]{64}$' then raise invalid_parameter_value; end if;
    select * into prior from public.expense_attachments f
      where f.expense_id=e.id and f.created_by=auth.uid() and f.content_sha256=fingerprint;
    if found then
      if prior.mime<>mime_type or prior.size_bytes<>bytes then raise invalid_parameter_value; end if;
      if exists(select from storage.objects o where o.bucket_id='expense-evidence' and o.name=prior.path)
        or prior.created_at>=now()-interval '30 minutes' then return prior.path; end if;
    end if;
  end if;
  if e.state not in ('draft','pending') then raise exception 'Solo se admiten comprobantes antes de aprobar el gasto' using errcode='NV005'; end if;
  if (select count(*) from public.expense_attachments f where f.expense_id=e.id and
    (f.created_at>=now()-interval '30 minutes' or exists(select from storage.objects o where o.bucket_id='expense-evidence' and o.name=f.path)))>=12 then
    raise exception 'Este gasto ya tiene 12 comprobantes o reservas activas' using errcode='NV005'; end if;
  if prior.id is not null then
    update public.expense_attachments set created_at=clock_timestamp() where id=prior.id;
    return prior.path;
  end if;
  object_path:=shop||'/'||branch_key||'/'||e.id||'/'||attachment||case mime_type when 'application/pdf' then '.pdf'
    when 'image/jpeg' then '.jpg' else '.png' end;
  insert into public.expense_attachments(id,laundry_id,branch_id,expense_id,path,name,mime,size_bytes,created_by,content_sha256)
  values(attachment,shop,branch_key,e.id,object_path,file_name,mime_type,bytes,auth.uid(),fingerprint);
  perform nuvora_private.expense_audit(shop,branch_key,e.id,'attachment_reserved',jsonb_build_object('attachment',attachment));
  return object_path;
end $$;
