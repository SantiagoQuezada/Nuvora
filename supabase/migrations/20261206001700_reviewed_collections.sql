-- A reviewed revision is recorded for new manual payments. Existing receipts retain
-- their original fingerprint and can still be read.
alter table public.payments
  add column reviewed_order_revision bigint check (reviewed_order_revision>=0),
  add column collection_mode text check (collection_mode in ('full','partial')),
  add constraint payment_review_requires_mode check ((reviewed_order_revision is null)=(collection_mode is null));

create or replace function nuvora_private.collect_order(shop uuid,order_key uuid,target uuid,methods jsonb,
 expected_balance numeric,request_key uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare o public.orders; inv public.invoices; old public.payments; actor uuid; fingerprint text;
 available numeric; amount numeric:=0; line jsonb; method public.payment_methods; pid uuid:=gen_random_uuid();
 num text; receipt jsonb; seq integer:=0; customer_name text; owner_name text; branch_name text; actor_name text; curr text;
begin
 select * into strict o from public.orders where id=order_key and laundry_id=shop for update;
 actor:=nuvora_private.billing_actor(shop,o.branch_id);
 if request_key is null then raise exception 'Falta la clave de operación'; end if;
 fingerprint:=jsonb_build_array(order_key,target,methods,expected_balance)::text;
 perform pg_advisory_xact_lock(hashtextextended(shop::text||request_key::text,0));
 select * into old from public.payments where laundry_id=shop and idempotency_key=request_key;
 if found then
 if old.request_fingerprint<>fingerprint or old.recorded_by<>actor then raise exception 'Clave de operación reutilizada' using errcode='NV003'; end if;
 return (select snapshot from public.payment_receipts where payment_id=old.id);
 end if;
 if o.status='cancelled' or o.paid_at is not null then raise exception 'Orden no disponible para cobro' using errcode='NV001'; end if;
 select l.name,l.currency,b.name,c.name into strict owner_name,curr,branch_name,customer_name
 from public.laundries l join public.branches b on b.laundry_id=l.id join public.customers c on c.laundry_id=l.id
 where l.id=shop and b.id=o.branch_id and c.id=o.customer_id;
 select coalesce(nullif(trim(m.staff_name),''),u.email) into strict actor_name from public.memberships m
 join auth.users u on u.id=m.user_id where m.laundry_id=shop and m.user_id=actor;
 if target is null then
 if exists(select from public.invoices where order_id=o.id and status='issued') then raise exception 'Selecciona la factura emitida'; end if;
 select o.total-coalesce(sum(nuvora_private.net_payment(p)),0) into available from public.payments p where p.order_id=o.id and p.status='confirmed';
 else
 select * into strict inv from public.invoices where id=target and order_id=o.id and status='issued' for update;
 available:=inv.total-nuvora_private.invoice_credits(inv.id)-nuvora_private.billing_applied(inv.id);
 end if;
 if available is distinct from expected_balance then raise exception 'El saldo cambió. Actualiza el cobro.' using errcode='NV002'; end if;
 if jsonb_typeof(methods) is distinct from 'array' or jsonb_array_length(methods) not between 1 and 12 then raise exception 'Selecciona los métodos de pago'; end if;
 for line in select value from jsonb_array_elements(methods) loop
 select * into method from public.payment_methods where code=line->>'method' and active;
 if not found then raise exception 'Método de pago no disponible'; end if;
 if length(coalesce(line->>'reference',''))>60 or (method.requires_reference and nullif(trim(line->>'reference'),'') is null)
 then raise exception 'Referencia inválida'; end if;
 if coalesce(line->>'reference','') ~ '^[0-9][0-9 -]{11,}[0-9]$'
 then raise exception 'Usa una referencia de operación sin números completos de cuentas o tarjetas'; end if;
 amount:=amount+nuvora_private.billing_money(line->>'amount');
 end loop;
 if amount>available then raise exception 'El importe supera el saldo'; end if;
 num:=nuvora_private.billing_number(shop,'internal_receipt','REC');
 insert into public.payments(id,laundry_id,branch_id,customer_id,order_id,payment_number,amount,currency,status,paid_at,recorded_by,
 recorded_by_name_snapshot,idempotency_key,request_fingerprint,source)
 values(pid,shop,o.branch_id,o.customer_id,o.id,num,amount,curr,'confirmed',now(),actor,actor_name,request_key,fingerprint,'manual');
 for line in select value from jsonb_array_elements(methods) loop
 seq:=seq+1;
 insert into public.payment_items(payment_id,position,payment_method_id,method_name_snapshot,amount,reference)
 select pid,seq,m.id,m.name,nuvora_private.billing_money(line->>'amount'),nullif(trim(line->>'reference'),'')
 from public.payment_methods m where m.code=line->>'method' and m.active;
 end loop;
 if (select sum(i.amount) from public.payment_items i where i.payment_id=pid) is distinct from amount then raise exception 'Desglose inconsistente'; end if;
 if target is not null then
 insert into public.payment_allocations(payment_id,invoice_id,laundry_id,branch_id,customer_id,currency,amount,applied_by)
 values(pid,target,shop,o.branch_id,o.customer_id,curr,amount,actor); end if;
 receipt:=jsonb_build_object('id',pid,'number',num,'paid_at',now(),'order',o.id,'invoice',inv.invoice_number,'advance',target is null,
 'issuer',owner_name,'branch',branch_name,'customer',customer_name,'actor',actor_name,'currency',curr,'amount',amount,
 'applied',case when target is null then 0 else amount end,'balance_after',available-amount,
 'accumulated',coalesce(inv.total,o.total)-nuvora_private.invoice_credits(inv.id)-available+amount,'methods',(select jsonb_agg(jsonb_build_object('name',i.method_name_snapshot,
 'amount',i.amount,'reference_suffix',right(i.reference,4)) order by i.position) from public.payment_items i where i.payment_id=pid));
 insert into public.payment_receipts values(pid,receipt);
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,pid,'payment_confirmed',actor);
 return receipt;
end $$;

create function nuvora_private.collect_reviewed_order(p_shop uuid,p_branch uuid,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  current_order public.orders;
  existing public.payments;
  order_key uuid:=(p_payload->>'order')::uuid;
  invoice_key uuid:=(p_payload->>'invoice')::uuid;
  request_key uuid:=(p_payload->>'key')::uuid;
  methods jsonb:=p_payload->'methods';
  expected numeric:=(p_payload->>'balance')::numeric;
  expected_revision bigint:=(p_payload->>'expected_revision')::bigint;
  mode text:=p_payload->>'mode';
  receipt jsonb;
begin
  perform nuvora_private.billing_scope(p_shop,p_branch);
  if request_key is null or expected_revision is null or expected_revision<0 or mode is null or mode not in ('full','partial') then
    raise exception 'Falta la revisión o el tipo de cobro';
  end if;
  select * into current_order from public.orders
    where id=order_key and laundry_id=p_shop and branch_id=p_branch for update;
  if not found then raise exception 'Orden no disponible' using errcode='NV001'; end if;

  -- Keep the same lock order as the collection primitive. Existing, matching
  -- operations return their receipt before the current revision is compared.
  perform pg_advisory_xact_lock(hashtextextended(p_shop::text||request_key::text,0));
  select * into existing from public.payments where laundry_id=p_shop and idempotency_key=request_key;
  if found then
    if existing.reviewed_order_revision is not null
      and (existing.reviewed_order_revision,existing.collection_mode) is distinct from (expected_revision,mode) then
      raise exception 'Clave de operación reutilizada' using errcode='NV003';
    end if;
    return nuvora_private.collect_order(p_shop,order_key,invoice_key,methods,expected,request_key);
  end if;
  if current_order.revision is distinct from expected_revision then
    raise exception 'La orden cambió. Actualiza y revisa el cobro' using errcode='NV001';
  end if;
  if expected is null or expected<=0 or expected>999999999999.99 or expected<>round(expected,2) then
    raise exception 'Saldo de cobro inválido';
  end if;
  if jsonb_typeof(methods) is distinct from 'array' or jsonb_array_length(methods) not between 1 and 12 then
    raise exception 'Selecciona los métodos de pago';
  end if;
  if mode='full' and (select sum(nuvora_private.billing_money(line->>'amount')) from jsonb_array_elements(methods) line) is distinct from expected then
    raise exception 'El pago completo debe cubrir el saldo exacto';
  end if;
  receipt:=nuvora_private.collect_order(p_shop,order_key,invoice_key,methods,expected,request_key);
  update public.payments set reviewed_order_revision=expected_revision,collection_mode=mode
    where id=(receipt->>'id')::uuid;
  return receipt;
end $$;
revoke all on function nuvora_private.collect_reviewed_order(uuid,uuid,jsonb) from public,anon,authenticated;

create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language sql security definer set search_path='' as $$
  select case
    when command='collect' then nuvora_private.collect_reviewed_order(shop,branch,payload)
    when command in ('tax_access','tax_services','tax_save') then nuvora_private.configure_service_tax(shop,branch,command,payload)
    when command in ('draft_review','draft_discount','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line','refund_item','void_payment')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end
$$;
