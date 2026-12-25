begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); courier_id uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
  shop uuid; main_seat uuid; second_seat uuid; customer uuid; service uuid; ticket uuid;
  term text; may_identify boolean; entry jsonb; a uuid; staff text; disclosed boolean; contact boolean; can_insert boolean; can_edit boolean; leaked boolean;
  first_page jsonb; second_page jsonb; result jsonb; n integer;
begin
  insert into auth.users(id,email,email_confirmed_at) values(owner_id,'before11-owner@example.invalid',now()),(manager_id,'pages-manager@example.invalid',now()),(courier_id,'pages-courier@example.invalid',now()),(outsider,'pages-outsider@example.invalid',now());
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Control de acceso de clientes','DOP');
  insert into nuvora_private.billing_enabled(laundry_id) values(shop) on conflict do nothing;
  select id into main_seat from public.branches where laundry_id=shop and is_main;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claims','{"aal":"aal2","amr":[{"method":"totp"}]}',true);
  set local role authenticated;
  perform public.assign_staff(shop,manager_id,'manager');
  second_seat:=public.open_branch(shop,'Segunda sede',null,null,null,manager_id);
  perform public.assign_staff_branches(shop,manager_id,array[second_seat]);
  perform public.assign_staff(shop,courier_id,'courier');
  perform public.assign_staff_branches(shop,courier_id,array[main_seat]);
  customer:=public.customer_change(shop,main_seat,null,null,'create','{"name":"María García","phone":"8095550123","document_type":"cedula"}',false);
  customer:=public.customer_change(shop,main_seat,null,null,'create','{"name":"Contacto común","document_type":"passport","document_no":"DOCX887766","phone":"8090001111"}',false);
  service:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado','price','25',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='kg')));
  ticket:=public.create_branch_order(shop,main_seat,customer,now()+interval '1 day','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  for staff,a in select * from (values ('owner',owner_id),('manager',manager_id),('cashier',gen_random_uuid()),('operator',gen_random_uuid()),('courier',courier_id)) z loop
    if staff in ('cashier','operator') then
      reset role;
      insert into auth.users(id,email,email_confirmed_at) values(a,staff||'@example.invalid',now());
      insert into public.memberships(laundry_id,user_id,role) values(shop,a,staff::public.staff_role);
      insert into public.membership_branches(laundry_id,user_id,branch_id) values(shop,a,main_seat) on conflict do nothing;
      set local role authenticated;
    end if;
    perform set_config('request.jwt.claim.sub',a::text,true);
    select exists(select 1 from public.customers where id=customer) into contact;
    begin select exists(select 1 from public.customers where id=customer and document_no='DOCX887766') into disclosed;
    exception when insufficient_privilege then disclosed:=false;end;
    begin insert into public.customers(laundry_id,name) values(shop,'Entrada directa');can_insert:=found;
    exception when insufficient_privilege then can_insert:=false; end;
    begin update public.customers set name='Contacto común' where id=customer;can_edit:=found;
    exception when insufficient_privilege then can_edit:=false;end;
    begin select exists(select from public.workspace_customer_search(shop,'DOCX887766',20) where id=customer) into leaked;
    exception when insufficient_privilege then leaked:=false;end;

    may_identify:=staff in ('owner','manager','cashier');
    if disclosed or can_insert or can_edit or contact<>(staff<>'courier') or leaked<>may_identify then
      raise exception 'Acceso a tabla y búsqueda fuera de contrato para %',staff;
    end if;
    if exists(select from public.customer_contacts c where c.id=customer and c.document_no='DOCX887766')<>may_identify
      or exists(select from public.client_directory(shop) c where c.id=customer and c.document_no='DOCX887766')<>may_identify
      or exists(select from public.branch_client_directory(shop,case when staff='manager' then second_seat else main_seat end) c where c.id=customer and c.document_no='DOCX887766')<>may_identify then
      raise exception 'Permiso inconsistente en el directorio heredado para %',staff;
    end if;
    if staff='operator' then
      if not exists(select from public.workspace_customer_search(shop,'Contacto común',20) where id=customer and document_no is null) then raise exception 'No se conservó el contacto compartido';end if;
      entry:=public.customer_profile(shop,main_seat,customer);
      if entry->>'document_type' is not null or entry->>'document_no' is not null then raise exception 'Documento de la ficha';end if;
      result:=public.workspace_customer_directory(shop,main_seat,false,'',0,null,false);
      if result::text like '%DOCX887766%' or (result->'rows'->0->>'document_type') is not null then raise exception 'Documento visible en Historial';end if;
      first_page:=public.workspace_order_page(shop,main_seat,'','',null,null,'','',0);
      if (first_page->>'total')::int<>1 or first_page::text like '%DOCX887766%' then raise exception 'Documento de la orden';end if;
      foreach term in array array['DOCX887766','DOCX88','DO-CX 887766','887766'] loop
        if (public.workspace_customer_directory(shop,main_seat,false,term,0,null,true)->>'total')::int<>0
          or (public.workspace_order_page(shop,main_seat,term,'',null,null,'','',0)->>'total')::int<>0
          or (public.customer_page(shop,main_seat,term,0,'active','name',true)->>'total')::int<>0
          or exists(select from public.workspace_customer_search(shop,term,25))
          or exists(select from public.workspace_delivery_order_search(shop,main_seat,term,0))
          or exists(select from public.workspace_history_ids(shop,main_seat,customer,term,null,null,0))
          then raise exception 'Se pudo inferir el documento';end if;
      end loop;
      if exists(select 1 from public.customer_account_directory(shop,main_seat,false,0) c where c.document_no is not null or c.document_type is not null)
          then raise exception 'Documento en su cuenta';end if;
    end if;
  end loop;
  if has_any_column_privilege('authenticated','public.customers','insert')
    or has_any_column_privilege('authenticated','public.customers','update')
    or has_table_privilege('authenticated','public.customers','delete')
    or has_column_privilege('authenticated','public.customers','document_type','select')
    or has_any_column_privilege('anon','public.customers','select') then raise exception 'Privilegios heredados de clientes';end if;
end $$;
rollback;
