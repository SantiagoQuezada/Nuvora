-- Activation requires a private, reachable scanner. Historical snapshots stay intact.
create table nuvora_private.logo_scan_receipts(
  laundry_id uuid not null references public.laundries(id),
  actor uuid not null references auth.users(id),
  sha256 text not null check(sha256 ~ '^[0-9a-f]{64}$'),
  expires_at timestamptz not null,
  primary key(laundry_id,actor)
);
alter table nuvora_private.logo_scan_receipts enable row level security;

create function public.record_logo_scan(shop uuid, actor_id uuid, fingerprint text)
returns void language plpgsql security definer set search_path='' as $$
begin
  if not exists(select from public.memberships m
    where m.laundry_id=shop and m.user_id=actor_id and m.role='owner' and m.active)
    or not nuvora_private.account_ready(actor_id) then raise insufficient_privilege; end if;
  insert into nuvora_private.logo_scan_receipts values(shop,actor_id,fingerprint,clock_timestamp()+interval '5 minutes')
  on conflict(laundry_id,actor) do update set sha256=excluded.sha256,expires_at=excluded.expires_at;
end $$;
revoke all on function public.record_logo_scan(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.record_logo_scan(uuid,uuid,text) to service_role;

create function nuvora_private.require_logo_scan() returns trigger
language plpgsql security definer set search_path='' as $$
declare fingerprint text;
begin
  if new.invoice_logo is null or (tg_op='UPDATE' and new.invoice_logo is not distinct from old.invoice_logo) then return new; end if;
  if length(new.invoice_logo)>98304 or new.invoice_logo not like 'data:image/jpeg;base64,%' then
    raise invalid_parameter_value;
  end if;
  fingerprint:=encode(sha256(decode(substr(new.invoice_logo,24),'base64')),'hex');
  delete from nuvora_private.logo_scan_receipts r
    where r.laundry_id=new.laundry_id and r.actor=auth.uid() and r.sha256=fingerprint and r.expires_at>=clock_timestamp();
  if not found then raise insufficient_privilege using message='El logo requiere una inspección de seguridad válida'; end if;
  return new;
end $$;
revoke all on function nuvora_private.require_logo_scan() from public,anon,authenticated,service_role;
create trigger required_logo_scan before insert or update of invoice_logo on public.store_settings
for each row execute function nuvora_private.require_logo_scan();
