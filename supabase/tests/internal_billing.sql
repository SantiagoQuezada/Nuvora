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
end $$;
rollback;
