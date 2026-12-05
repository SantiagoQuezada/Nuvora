create function nuvora_private.prepare_invoice(shop uuid,order_key uuid,expected_revision integer,condition text,due date)
returns uuid language plpgsql security definer set search_path='' as $$
declare o public.orders; actor uuid; iid uuid; total_due numeric;
begin
 select * into strict o from public.orders where laundry_id=shop and id=order_key for update;
 actor:=nuvora_private.billing_actor(shop,o.branch_id);
 if o.status='cancelled' or o.paid_at is not null or o.revision<>expected_revision or expected_revision is null then raise exception 'Revisa la orden actualizada'; end if;
 if condition not in ('credit','cash') or (condition='credit' and due is null) then raise exception 'Condición de pago inválida'; end if;
 insert into public.invoices(laundry_id,branch_id,customer_id,order_id,document_type_id,currency,payment_condition,due_at,revision)
 select shop,o.branch_id,o.customer_id,o.id,d.id,l.currency,condition,due,o.revision from public.document_types d,public.laundries l
 where l.id=shop and d.code='internal_invoice' returning id into strict iid;
 insert into public.invoice_items(invoice_id,laundry_id,order_id,position,order_position,service_id,description_snapshot,
 unit_snapshot,quantity,unit_price,gross_amount,discount_amount,taxable_amount,tax_amount,total)
 select iid,shop,o.id,row_number() over(order by i.position),i.position,i.service_id,concat_ws(' · ',i.service_name,nullif(i.article,'')),
 i.unit,i.quantity,i.unit_price,round(i.quantity*i.unit_price,2),0,0,0,round(i.quantity*i.unit_price,2)
 from public.order_items i where i.order_id=o.id;
 if not found then
 insert into public.invoice_items(invoice_id,laundry_id,order_id,position,service_id,description_snapshot,
 unit_snapshot,quantity,unit_price,gross_amount,discount_amount,taxable_amount,tax_amount,total)
 select iid,shop,o.id,1,s.id,coalesce(nullif(o.service_name,''),s.name),s.unit,o.quantity,o.unit_price,o.total,0,0,0,o.total
 from public.services s where s.id=o.service_id and s.laundry_id=shop;
 end if;
 select sum(total) into total_due from public.invoice_items where invoice_id=iid;
 if total_due is distinct from o.total then raise exception 'El detalle no concuerda con la orden'; end if;
 update public.invoices set subtotal=total_due,total=total_due where id=iid;
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,iid,'invoice_drafted',actor);
 return iid;
end $$;

create function nuvora_private.issue_invoice(shop uuid,order_key uuid,iid uuid)
returns text language plpgsql security definer set search_path='' as $$
declare o public.orders; inv public.invoices; actor uuid; advances numeric; num text;
begin
 select * into strict o from public.orders where id=order_key and laundry_id=shop for update;
 actor:=nuvora_private.billing_actor(shop,o.branch_id);
 select * into strict inv from public.invoices where id=iid and order_id=o.id for update;
 if inv.status='issued' then return inv.invoice_number; end if;
 if inv.status<>'draft' or o.status='cancelled' or o.paid_at is not null or o.revision<>inv.revision then raise exception 'El borrador necesita revisión'; end if;
 select coalesce(sum(amount),0) into advances from public.payments where order_id=o.id and status='confirmed';
 if advances>inv.total then raise exception 'Resuelve el excedente del anticipo antes de emitir'; end if;
 num:=nuvora_private.billing_number(shop,'internal_invoice','FAC');
 update public.invoices set status='issued',invoice_number=num,issued_by=actor,issued_at=now(),updated_at=now(),
 customer_name_snapshot=c.name,customer_tax_id_snapshot=c.document_no,customer_address_snapshot=c.address,
 issuer_snapshot=jsonb_build_object('name',l.name,'branch',b.name,'tax_id',s.tax_id,'address',coalesce(b.address,s.address),'phone',coalesce(b.phone,s.phone),'email',s.email)
 from public.customers c,public.branches b,public.laundries l left join public.store_settings s on s.laundry_id=l.id
 where invoices.id=iid and c.id=o.customer_id and b.id=o.branch_id and l.id=shop;
 insert into public.payment_allocations(payment_id,invoice_id,laundry_id,branch_id,customer_id,currency,amount,applied_by)
 select p.id,iid,shop,o.branch_id,o.customer_id,p.currency,p.amount,actor from public.payments p where p.order_id=o.id and p.status='confirmed';
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,iid,'invoice_issued',actor);
 return num;
end $$;

create function nuvora_private.void_collection(shop uuid,pid uuid,reason text) returns void
language plpgsql security definer set search_path='' as $$
declare p public.payments;actor uuid;
begin
 select * into strict p from public.payments where id=pid and laundry_id=shop;
 actor:=nuvora_private.billing_actor(shop,p.branch_id,true);
 perform 1 from public.orders where id=p.order_id for update;
 select * into strict p from public.payments where id=pid for update;
 if p.status<>'confirmed' or p.source='legacy' then raise exception 'Cobro no anulable'; end if;
 insert into public.payment_voids(payment_id,voided_by,reason) values(pid,actor,trim(reason));
 insert into public.payment_allocation_reversals(allocation_id,amount,actor,reason)
 select id,amount,actor,trim(reason) from public.payment_allocations where payment_id=pid;
 update public.payments set status='voided' where id=pid;
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,p.branch_id,pid,'payment_voided',actor);
end $$;

create function nuvora_private.protect_billed_order() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if exists(select from public.invoices where order_id=old.id and status='issued') or
 exists(select from public.payments where order_id=old.id and status='confirmed') then
 if tg_op='DELETE' then raise exception 'La orden tiene movimientos financieros'; end if;
 if new.status='cancelled' or (new.revision,new.paid_at,new.payment_method,new.customer_id,new.quantity,new.unit_price,new.items_total,new.branch_id,new.service_id)
 is distinct from (old.revision,old.paid_at,old.payment_method,old.customer_id,old.quantity,old.unit_price,old.items_total,old.branch_id,old.service_id)
 then raise exception 'La orden tiene movimientos financieros'; end if;
 end if;
 if tg_op='DELETE' then return old; end if;
 return new;
end $$;
create trigger protect_billed_order before update or delete on public.orders for each row execute function nuvora_private.protect_billed_order();
revoke all on function nuvora_private.prepare_invoice(uuid,uuid,integer,text,date),nuvora_private.issue_invoice(uuid,uuid,uuid),
 nuvora_private.void_collection(uuid,uuid,text),nuvora_private.protect_billed_order() from public,anon,authenticated;
