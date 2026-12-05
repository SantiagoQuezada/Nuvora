begin;
do $$
declare actor uuid:=gen_random_uuid();shop uuid;customer uuid;service uuid;ord uuid;inv uuid;r jsonb;k uuid:=gen_random_uuid(); methods jsonb;
begin
 insert into auth.users(id,email) values(actor,'synthetic@example.invalid');
 perform set_config('request.jwt.claim.sub',actor::text,true);
 shop:=public.create_laundry('Prueba aislada','DOP');
 insert into public.customers(laundry_id,name) values(shop,'Cliente sintético') returning id into customer;
 insert into public.services(laundry_id,name,unit,price) values(shop,'Servicio sintético','pieza',2000) returning id into service;
 ord:=public.create_item_order(shop,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
 methods:='[{"method":"cash","amount":"500.00"}]';
 r:=nuvora_private.collect_order(shop,ord,null,methods,2000,k);
 if r is distinct from nuvora_private.collect_order(shop,ord,null,methods,2000,k) then raise exception 'Reintento inconsistente'; end if;
 inv:=nuvora_private.prepare_invoice(shop,ord,0,'cash',null);
 perform nuvora_private.issue_invoice(shop,ord,inv);
 if nuvora_private.billing_applied(inv)<>500 or (select count(*) from public.payments where order_id=ord)<>1 then raise exception 'Anticipo incorrecto'; end if;
 methods:='[{"method":"cash","amount":500},{"method":"debit","amount":700},{"method":"transfer","amount":300,"reference":"REF-TEST"}]';
 r:=nuvora_private.collect_order(shop,ord,inv,methods,1500,gen_random_uuid());
 if (r->>'balance_after')::numeric<>0 or jsonb_array_length(r->'methods')<>3 or nuvora_private.billing_applied(inv)<>2000 then raise exception 'Cobro combinado incorrecto'; end if;
 perform nuvora_private.void_collection(shop,(r->>'id')::uuid,'Registro de prueba duplicado');
 if nuvora_private.billing_applied(inv)<>500 or (select snapshot from public.payment_receipts where payment_id=(r->>'id')::uuid) is distinct from r then raise exception 'Anulación incorrecta'; end if;
 if (select count(*) from public.billing_events where laundry_id=shop)<>5 then raise exception 'Auditoría incorrecta'; end if;
 -- A15: the previous advance leaves 500 applied. Receive 1000 more, then credit 700.
 r:=nuvora_private.collect_order(shop,ord,inv,'[{"method":"cash","amount":1000}]',1500,gen_random_uuid());
 declare
   pid uuid:=(r->>'id')::uuid; mid uuid; line_key uuid; credit_key uuid:=gen_random_uuid(); refund_key uuid:=gen_random_uuid();
   cid uuid;rid uuid;
 begin
   select id into strict mid from public.payment_items where payment_id=pid;
   select id into strict line_key from public.invoice_items where invoice_id=inv;
   cid:=nuvora_private.credit_line(shop,inv,line_key,'700','Ajuste autorizado sintético',credit_key);
   if cid is distinct from nuvora_private.credit_line(shop,inv,line_key,'700','Ajuste autorizado sintético',credit_key)
      or nuvora_private.invoice_credits(inv)<>700 or nuvora_private.billing_applied(inv)<>1300 then raise exception 'Crédito o aplicación incorrectos'; end if;
   -- Transactions share now(); UUID breaks the tie. Locate the payment actually released.
   select a.payment_id into strict pid from public.payment_allocation_reversals ar join public.payment_allocations a on a.id=ar.allocation_id
     where ar.reason='Nota de crédito '||cid;
   select id into strict mid from public.payment_items where payment_id=pid;
   begin
     perform nuvora_private.refund_item(shop,pid,mid,'201','Prueba','REF-001',refund_key);
     raise exception 'Exceso aceptado';
   exception when raise_exception then if sqlerrm<>'La devolución supera los fondos disponibles' then raise; end if; end;
   rid:=nuvora_private.refund_item(shop,pid,mid,'200','Prueba','REF-001',refund_key);
   if rid is distinct from nuvora_private.refund_item(shop,pid,mid,'200','Prueba','REF-001',refund_key)
      or (select sum(amount) from public.refunds where laundry_id=shop)<>200 or nuvora_private.billing_applied(inv)<>1300
      or (select count(*) from public.credit_notes where invoice_id=inv)<>1 then raise exception 'Devolución incorrecta'; end if;
   begin
     perform nuvora_private.void_collection(shop,pid,'Intento incompatible');
     raise exception 'Anulación indebida';
   exception when raise_exception then if sqlerrm<>'Cobro no anulable' then raise; end if; end;
 end;
end $$;
rollback;
