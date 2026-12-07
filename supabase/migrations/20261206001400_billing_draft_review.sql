create function nuvora_private.review_billing_draft(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  ord public.orders;
  inv public.invoices;
  item uuid := (payload->>'line')::uuid;
  actor uuid;
  quote jsonb;
  review_token text;
  discount_kind text := payload->>'kind';
  discount_value numeric;
begin
  perform nuvora_private.billing_scope(shop,branch);
  perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
  actor:=nuvora_private.billing_actor(shop,branch,command='draft_discount');
  select * into ord from public.orders
  where id=(payload->>'order')::uuid and laundry_id=shop and branch_id=$2 for update;
  if not found then raise exception 'Orden no disponible'; end if;
  select * into inv from public.invoices where id=(payload->>'invoice')::uuid and order_id=ord.id for update;
  if not found then raise exception 'Factura no disponible'; end if;
  if command='issue' and inv.status='issued' then return to_jsonb(inv.invoice_number); end if;
  if inv.status<>'draft' or ord.revision<>inv.revision or ord.status='cancelled' or ord.paid_at is not null then
    raise exception 'El borrador necesita revisión';
  end if;

  if command='draft_discount' then
    if item is not null and not exists(select from public.invoice_items where invoice_id=inv.id and id=item) then
      raise exception 'Concepto no disponible';
    end if;
    if discount_kind='remove' then
      delete from public.invoice_discounts where invoice_id=inv.id and invoice_item_id is not distinct from item;
    else
      if discount_kind is null or discount_kind not in ('fixed','percent')
        or coalesce(length(trim(payload->>'reason')),0) not between 3 and 500 then
        raise exception 'Selecciona el tipo de descuento y escribe el motivo';
      end if;
      discount_value:=nuvora_private.billing_money(payload->>'value');
      insert into public.invoice_discounts(invoice_id,invoice_item_id,kind,value,applied_amount,reason,authorized_by)
      values(inv.id,item,discount_kind,discount_value,0,trim(payload->>'reason'),actor)
      on conflict(invoice_id,invoice_item_id) do update
      set kind=excluded.kind,value=excluded.value,reason=excluded.reason,authorized_by=excluded.authorized_by;
    end if;
    insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor)
    values(shop,$2,inv.id,'draft_discount_changed',actor);
  end if;

  perform nuvora_private.reprice_draft(inv.id);
  select jsonb_build_object('subtotal',i.subtotal,'discount',i.discount_total,'tax',i.tax_total,'total',i.total,
    'lines',(select jsonb_agg(jsonb_build_object('id',l.id,'name',l.description_snapshot,'discount',l.discount_amount,
      'tax',l.tax_amount,'taxRate',t.tax_rate_snapshot,'taxCode',t.tax_code_snapshot,'included',t.included,'total',l.total)
      order by l.position) from public.invoice_items l left join public.invoice_item_taxes t on t.invoice_item_id=l.id where l.invoice_id=i.id),
    'discounts',(select coalesce(jsonb_agg(jsonb_build_object('line',d.invoice_item_id,'kind',d.kind,'value',d.value) order by d.id),'[]')
      from public.invoice_discounts d where d.invoice_id=i.id))
  into quote from public.invoices i where i.id=inv.id;
  review_token:=md5(inv.id::text||quote::text);
  if command='issue' then
    if payload->>'review' is distinct from review_token then raise exception 'Los importes cambiaron. Revisa la factura antes de emitir.'; end if;
    return to_jsonb(nuvora_private.issue_invoice(shop,ord.id,inv.id));
  end if;
  return quote||jsonb_build_object('review',review_token);
end $$;
revoke all on function nuvora_private.review_billing_draft(uuid,uuid,text,jsonb) from public,anon,authenticated;
revoke execute on function nuvora_private.billing_corrections(uuid,uuid,text,jsonb) from authenticated;

-- Expose one dispatcher and remove the old path that could issue without review.
revoke execute on function nuvora_private.bill_operations(uuid,uuid,text,jsonb) from authenticated;
create function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language sql security definer set search_path='' as $$
  select case
    when command in ('draft_review','draft_discount','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line','refund_item','void_payment')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end
$$;
revoke all on function nuvora_private.dispatch_billing(uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function nuvora_private.dispatch_billing(uuid,uuid,text,jsonb) to authenticated;
create or replace function public.internal_billing(shop uuid, branch uuid, command text, payload jsonb default '{}')
returns jsonb language sql security invoker set search_path='' as $$
  select nuvora_private.dispatch_billing(shop,branch,command,payload)
$$;
