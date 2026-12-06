create table nuvora_private.closed_collection_attempts (
  laundry_id uuid not null,
  branch_id uuid not null,
  request_key uuid not null,
  actor uuid not null,
  closed_at timestamptz not null default now(),
  primary key(laundry_id,request_key),
  foreign key(laundry_id,branch_id) references public.branches(laundry_id,id)
);
alter table nuvora_private.closed_collection_attempts enable row level security;
revoke all on nuvora_private.closed_collection_attempts from public,anon,authenticated;

create function nuvora_private.recover_collection(shop uuid,branch uuid,command text,payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=nuvora_private.billing_actor(shop,branch);
  attempt uuid:=(payload->>'key')::uuid;
  p public.payments; c nuvora_private.closed_collection_attempts;
begin
  if attempt is null then raise exception 'Falta la clave de la operación'; end if;
  select * into p from public.payments where laundry_id=shop and idempotency_key=attempt;
  if found then
    if p.branch_id<>branch or p.recorded_by is distinct from actor then
      raise insufficient_privilege using message='Operación fuera de tu ámbito';
    end if;
    return jsonb_build_object('state','processed','receipt',
      nuvora_private.bill_operations(shop,branch,'receipt',jsonb_build_object('payment',p.id)));
  end if;
  select * into c from nuvora_private.closed_collection_attempts where laundry_id=shop and request_key=attempt;
  if found then
    if c.branch_id<>branch or c.actor<>actor then
      raise insufficient_privilege using message='Operación fuera de tu ámbito';
    end if;
    return '{"state":"closed"}'::jsonb;
  end if;
  if command='collection_close' then
    insert into nuvora_private.closed_collection_attempts(laundry_id,branch_id,request_key,actor)
      values(shop,branch,attempt,actor);
    return '{"state":"closed"}'::jsonb;
  end if;
  return '{"state":"unconfirmed"}'::jsonb;
end $$;
revoke all on function nuvora_private.recover_collection(uuid,uuid,text,jsonb) from public,anon,authenticated;


create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command in ('collect','collect_batch','apply_funds','draft','draft_discard','draft_review','draft_discount',
    'draft_update_terms','issue','credit_line','refund_item','void_payment','tax_save','collection_status','collection_close') then
    perform nuvora_private.lock_billing_ledger(shop);
  end if;
  if command in ('collect','collect_batch') and exists(
    select from nuvora_private.closed_collection_attempts
    where laundry_id=shop and request_key=(payload->>'key')::uuid
  ) then raise exception 'Esta operación se cerró sin registrar un cobro' using errcode='NV003'; end if;
  return case
    when command in ('collection_status','collection_close') then nuvora_private.recover_collection(shop,branch,command,payload)
    when command in ('collect_batch','apply_funds') then nuvora_private.allocate_billing_batch(shop,branch,command,payload)
    when command in ('batch_targets','funds') then nuvora_private.billing_batch_options(shop,branch,command,payload)
    when command='orders' then nuvora_private.billing_orders_with_status(shop,branch,payload)
    when command='collect' then nuvora_private.collect_reviewed_order(shop,branch,payload)
    when command in ('tax_access','tax_services','tax_save') then nuvora_private.configure_service_tax(shop,branch,command,payload)
    when command in ('draft','draft_discard') then nuvora_private.change_invoice_draft(shop,branch,command,payload)
    when command in ('draft_review','draft_discount','draft_update_terms','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line','refund_item','void_payment')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end;
end $$;
