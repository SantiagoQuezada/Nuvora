create function nuvora_private.billing_corrections(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  invoice_key uuid := (payload->>'invoice')::uuid;
  payment_key uuid := (payload->>'payment')::uuid;
  request_key uuid := (payload->>'key')::uuid;
  reason text := trim(payload->>'reason');
  payment public.payments;
  invoice public.invoices;
  available numeric;
  choices jsonb;
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command='correction_access' then
    return to_jsonb(public.my_role(shop) in ('owner','manager'));
  end if;
  perform nuvora_private.billing_actor(shop,branch,true);
  if command in ('credit_options','credit_line') then
    select * into invoice from public.invoices
    where id=invoice_key and laundry_id=shop and branch_id=$2 and status='issued';
    if not found then raise exception 'Factura no disponible'; end if;
    if command='credit_options' then
      select coalesce(jsonb_agg(to_jsonb(q) order by q.position),'[]') into choices from (
        select i.id,i.position,i.description_snapshot as name,
          i.total-coalesce((select sum(c.total) from public.credit_note_items c where c.invoice_item_id=i.id),0) as available
        from public.invoice_items i where i.invoice_id=invoice_key
      ) q where q.available>0;
      return jsonb_build_object('choices',choices);
    end if;
  else
    select * into payment from public.payments
    where id=payment_key and laundry_id=shop and branch_id=$2 and status='confirmed' and source<>'legacy';
    if not found then raise exception 'Cobro no disponible para corregir'; end if;
    if command='payment_options' then
      select nuvora_private.net_payment(payment)-coalesce(sum(nuvora_private.net_allocation(a)),0) into available
      from public.payment_allocations a where a.payment_id=payment_key;
      select coalesce(jsonb_agg(to_jsonb(q) order by q.position),'[]') into choices from (
        select i.id,i.position,i.method_name_snapshot as name,least(available,
          i.amount-coalesce((select sum(r.amount) from public.refunds r where r.payment_item_id=i.id),0)) as available
        from public.payment_items i where i.payment_id=payment_key
      ) q where q.available>0;
      return jsonb_build_object('choices',choices,'canVoid',not exists(select from public.refunds r where r.payment_id=payment_key));
    end if;
  end if;
  if coalesce(length(reason),0) not between 3 and 500 then
    raise exception 'Escribe un motivo de 3 a 500 caracteres';
  end if;
  if command in ('credit_line','refund_item') and request_key is null then
    raise exception 'Falta la clave de operación';
  end if;
  case command
    when 'credit_line' then
      return to_jsonb(nuvora_private.credit_line(shop,invoice_key,(payload->>'line')::uuid,payload->>'amount',reason,request_key));
    when 'refund_item' then
      if coalesce(length(trim(payload->>'reference')),0) not between 1 and 60 then raise exception 'Escribe la referencia de devolución'; end if;
      return to_jsonb(nuvora_private.refund_item(shop,payment_key,(payload->>'line')::uuid,payload->>'amount',reason,payload->>'reference',request_key));
    when 'void_payment' then
      perform nuvora_private.void_collection(shop,payment_key,reason);
      return 'true'::jsonb;
    else raise exception 'Operación desconocida';
  end case;
end $$;
revoke all on function nuvora_private.billing_corrections(uuid,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function nuvora_private.billing_corrections(uuid,uuid,text,jsonb) to authenticated;

create or replace function public.internal_billing(shop uuid, branch uuid, command text, payload jsonb default '{}')
returns jsonb language sql security invoker set search_path='' as $$
  select case when command in ('correction_access','credit_options','payment_options','credit_line','refund_item','void_payment')
    then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end
$$;
