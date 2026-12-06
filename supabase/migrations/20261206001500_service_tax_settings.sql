create function nuvora_private.configure_service_tax(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid;
  service_key uuid := (payload->>'service')::uuid;
  classification_key text := payload->>'classification';
  tax_name text := trim(payload->>'name');
  tax_code text := upper(trim(payload->>'code'));
  rate_input text := payload->>'rate';
  tax_key uuid;
  included_price boolean := coalesce((payload->>'included')::boolean,false);
  today date := (now() at time zone 'America/Santo_Domingo')::date;
begin
  perform nuvora_private.billing_scope(shop,branch);
  actor:=nuvora_private.billing_actor(shop,branch,true);
  if public.my_role(shop) is distinct from 'owner'::public.staff_role then
    raise exception 'Solo el propietario puede configurar impuestos de la lavandería' using errcode='42501';
  end if;
  if command='tax_access' then return 'true'::jsonb; end if;
  if command='tax_services' then
    return (select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,
      'classification',r.classification,'included',r.included,'code',t.code,'taxName',t.name,'rate',t.rate)
      order by s.name,s.id),'[]') from public.services s left join public.service_tax_rules r
      on r.laundry_id=s.laundry_id and r.service_id=s.id left join public.taxes t on t.id=r.tax_id where s.laundry_id=shop);
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
  if not exists(select from public.services where id=service_key and laundry_id=shop) then raise exception 'Servicio no disponible'; end if;
  if classification_key is null or classification_key not in ('taxable','exempt','not_subject') then raise exception 'Selecciona el tratamiento del servicio'; end if;
  if classification_key='taxable' then
    if tax_code is null or tax_code !~ '^[A-Z0-9_-]{1,24}$' or coalesce(length(tax_name),0) not between 1 and 80
      or rate_input is null or rate_input !~ '^\d{1,3}(\.\d{1,4})?$' then raise exception 'Revisa el código, nombre y tasa del impuesto'; end if;
    if rate_input::numeric>100 then raise exception 'La tasa máxima es 100 %%'; end if;
    -- Distinct definitions are immutable, including when the same civil day is used.
    insert into public.taxes(laundry_id,code,name,rate,effective_from)
    values(shop,tax_code,tax_name,rate_input::numeric,today)
    on conflict(laundry_id,code,effective_from) do nothing;
    select id into tax_key from public.taxes where laundry_id=shop and code=tax_code and effective_from=today
      and name=tax_name and rate=rate_input::numeric and active and (effective_to is null or effective_to>=today);
    if not found then raise exception 'Ese código ya tiene otra definición para hoy. Usa un código diferente'; end if;
  end if;
  insert into public.service_tax_rules(laundry_id,service_id,tax_id,classification,included)
  values(shop,service_key,tax_key,classification_key,included_price and classification_key='taxable')
  on conflict(laundry_id,service_id) do update set tax_id=excluded.tax_id,classification=excluded.classification,included=excluded.included;
  insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor)
  values(shop,$2,service_key,'service_tax_changed',actor);
  return 'true'::jsonb;
end $$;
revoke all on function nuvora_private.configure_service_tax(uuid,uuid,text,jsonb) from public,anon,authenticated;
create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language sql security definer set search_path='' as $$
  select case
    when command in ('tax_access','tax_services','tax_save') then nuvora_private.configure_service_tax(shop,branch,command,payload)
    when command in ('draft_review','draft_discount','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line','refund_item','void_payment')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end
$$;
