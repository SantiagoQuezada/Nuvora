begin;
do $$
declare owner_id uuid:=gen_random_uuid(); manager_id uuid:=gen_random_uuid(); courier_id uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
  shop uuid; main_seat uuid; second_seat uuid; customer uuid; service uuid; ticket uuid;
  first_page jsonb; second_page jsonb; result jsonb; n integer;
begin
  insert into auth.users(id,email,email_confirmed_at) values(owner_id,'pages-owner@example.invalid',now()),(manager_id,'pages-manager@example.invalid',now()),(courier_id,'pages-courier@example.invalid',now()),(outsider,'pages-outsider@example.invalid',now());
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  set local role authenticated;
  shop:=public.create_laundry('Agenda sintética','DOP');
  reset role;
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
  service:=public.save_commercial_catalog(shop,'services',null,'save',jsonb_build_object('name','Lavado','price','25',
    'category_id',(select id from public.catalog_categories where laundry_id=shop and name='Básico'),
    'unit_id',(select id from public.catalog_units where laundry_id=shop and abbreviation='kg')));
  -- A fresh ticket isolates scheduling from the historical page fixture.
  ticket:=public.create_branch_order(shop,main_seat,customer,now()+interval '2 days','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
  declare
    service_id uuid; second_leg uuid; token uuid:=gen_random_uuid(); body jsonb; request jsonb; stats jsonb;
    slot jsonb:=jsonb_build_object('contact','Cliente sintético','phone','8095550123','address','Calle sintética 123','day',current_date+2,'start','08:00','end','09:00');
  begin
    body:=jsonb_build_object('order',ticket,'mode','both','customer',customer,'legs',jsonb_build_array(slot,slot||'{"start":"16:00","end":"17:00"}'));
    service_id:=public.delivery_action(shop,main_seat,token,'create',body);
    if public.delivery_action(shop,main_seat,token,'create',body)<>service_id then raise exception 'Reintento duplicado';end if;
    begin
      perform public.delivery_action(shop,main_seat,token,'create',body||'{"mode":"pickup"}');
      raise exception 'Cambio de contenido aceptado';
    exception when sqlstate 'P4091' then null;end;
    select id into strict second_leg from public.deliveries where order_id=ticket and direction='dropoff';
    request:=jsonb_build_object('id',service_id,'revision',0,'status','scheduled','courier',courier_id);
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'assign',request);
    begin
      perform public.delivery_action(shop,main_seat,gen_random_uuid(),'cancel',request||'{"reason":"Fecha incorrecta"}');
      raise exception 'Conflicto omitido';
    exception when sqlstate 'P4092' then null;end;
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'assign',request||'{"revision":1,"courier":"","reason":"Cambio de ruta"}');
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'schedule',request||slot||'{"revision":2,"start":"11:00","end":"13:00"}');
    stats:=public.delivery_view(shop,main_seat,'board',jsonb_build_object('q',service_id::text,'mode','both','empty',true),0);
    if (stats->>'count')::int<>1 or jsonb_array_length(stats->'rows'->0->'legs')<>2 or stats->'rows'->0->>'stage'<>'pending' then raise exception 'Conteo o filtro incorrecto';end if;
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'cancel',request||'{"revision":3,"reason":"Cambio de planes"}');
    if (select count(*) from public.deliveries where order_id=ticket and cancelled_at is not null)<>2 or
       (public.delivery_view(shop,main_seat,'detail',jsonb_build_object('id',service_id),0)->>'total')::int<>5 then raise exception 'Cancelación o auditoría incompleta';end if;
    begin
      perform public.delivery_action(shop,main_seat,gen_random_uuid(),'recover',request||slot||'{"revision":4,"status":"failed","reason":"Nueva visita"}');
      raise exception 'Reactivación de servicio cancelado';
    exception when sqlstate 'P4092' then null;end;
    foreach outsider in array array[courier_id,manager_id,outsider] loop
      perform set_config('request.jwt.claim.sub',outsider::text,true);
      begin
        perform public.delivery_view(shop,main_seat,'detail',jsonb_build_object('id',service_id),0);
        raise exception 'Acceso indebido al historial';
      exception when insufficient_privilege then null;end;
    end loop;
    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    if has_column_privilege('authenticated','public.deliveries','status','UPDATE') or has_any_column_privilege('authenticated','public.deliveries','INSERT') then raise exception 'Escritura directa habilitada';end if;
    if public.delivery_action(shop,main_seat,gen_random_uuid(),'create',body)=service_id then raise exception 'Dos servicios distintos con el mismo ID';end if;
  end;
end $$;
rollback;
