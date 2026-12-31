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
    service_id uuid; second_leg uuid; service_id_previous uuid; token uuid:=gen_random_uuid(); body jsonb; request jsonb; stats jsonb;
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
    -- No permission can be acquired through the recovery token.
    perform set_config('request.jwt.claim.sub',manager_id::text,true);
    begin
      perform public.delivery_action(shop,main_seat,token,'lookup','{}');
      raise exception 'Consulta fuera de la sede';
    exception when insufficient_privilege then null;end;
    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    -- Each new service has an ID, even without a partner. Keep run_id null on imported rows.
    if public.delivery_action(shop,main_seat,token,'lookup','{}')<>service_id then raise exception 'Respuesta perdida';end if;
    begin
      perform public.delivery_action(shop,main_seat,gen_random_uuid(),'lookup','{}');
      raise exception 'Resultado inventado';
    exception when sqlstate 'P4093' then null;end;
    if public.delivery_view(shop,main_seat,'board',jsonb_build_object('q',service_id::text,'mode','both'),0)->'rows'->0->>'stage' is distinct from 'cancelled' then raise exception 'Cancelación doble sin trazabilidad';end if;
    for n in 1..3 loop
      ticket:=public.create_branch_order(shop,main_seat,customer,now()+interval '2 days','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
      body:=body||jsonb_build_object('order',ticket,'mode',case n when 1 then 'pickup' when 2 then 'dropoff' else 'both' end,
         'legs',case when n=3 then jsonb_build_array(slot,slot||'{"start":"16:00","end":"17:00"}') else jsonb_build_array(slot) end);
      service_id:=public.delivery_action(shop,main_seat,gen_random_uuid(),'create',body);
      stats:=public.delivery_view(shop,main_seat,'board',jsonb_build_object('mode',body->>'mode','q',service_id::text),0);
      if stats->'rows'->0->>'mode' is distinct from body->>'mode' or (stats->>'count')::int<>1 then raise exception 'Modalidad %',n; end if;
      if n=3 then
        begin
          perform public.delivery_action(shop,main_seat,gen_random_uuid(),'schedule',slot||jsonb_build_object('id',service_id,'revision',0,'status','scheduled','start','16:00','end','17:00'));
          raise exception 'Ventanas superpuestas';
        exception when invalid_datetime_format or invalid_parameter_value then null;end;
      end if;
      if n=1 then
        begin
          update public.orders set status='washing' where id=ticket;
          raise exception 'Lavado sin verificar custodia';
        exception when sqlstate 'P4092' then null;end;
        update public.orders set status='cancelled' where id=ticket;
        begin
          perform public.delivery_action(shop,main_seat,gen_random_uuid(),'assign',jsonb_build_object('id',service_id,'revision',0,'status','scheduled','courier',courier_id));
          raise exception 'Retiro desfasado';
        exception when sqlstate 'P4092' then null;
          when raise_exception then if sqlerrm<>'Orden cerrada' then raise;end if;end;
      elsif n=2 then
        update public.orders set status='cancelled' where id=ticket;
      end if;
      if n<3 and public.delivery_view(shop,main_seat,'board',jsonb_build_object('q',service_id::text),0)->'rows'->0->>'stage' is distinct from 'blocked' then raise exception 'Orden incompatible';end if;
      perform public.delivery_action(shop,main_seat,gen_random_uuid(),'cancel',jsonb_build_object('id',service_id,'revision',0,'status','scheduled','reason','Solicitud del cliente'));
      if public.delivery_view(shop,main_seat,'board',jsonb_build_object('q',service_id::text),0)->'rows'->0->>'mode' is distinct from body->>'mode' then raise exception 'Cancelación cambió la modalidad';end if;
    end loop;
    second_leg:=service_id;
    service_id:=public.delivery_action(shop,main_seat,gen_random_uuid(),'create',body);
    if service_id=second_leg then raise exception 'Dos servicios distintos con el mismo ID';end if;
    service_id_previous:=ticket;
    ticket:=public.create_branch_order(shop,main_seat,customer,now()+interval '2 days','normal','',jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    reset role;
    if exists(select from public.deliveries where run_id is null and order_id=ticket) then raise exception 'Trayecto actual sin clave'; end if;
    -- Reproduce the pre-run storage shape with a single historical, overdue leg.
    insert into public.deliveries(laundry_id,branch_id,order_id,direction,contact_name,address,scheduled_at)
      values(shop,main_seat,ticket,'pickup','Cliente histórico','Dirección de prueba',now()-interval '1 day') returning id into second_leg;
    set local role authenticated;
    stats:=public.delivery_view(shop,main_seat,'board',jsonb_build_object('q',second_leg::text,'late',true,'empty',true),0);
    if stats->'rows'->0->>'mode' is distinct from 'pickup' then raise exception 'Histórico individual mal agrupado'; end if;
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'cancel',jsonb_build_object('id',second_leg,'revision',0,'status','scheduled','reason','Solicitud histórica'));
    ticket:=service_id_previous;
    -- Revoke the driver's scope during a visit. A supervisor records the failure,
    -- removes the stale assignment and recovers without touching the sale.
    request:=jsonb_build_object('id',service_id,'revision',0,'status','scheduled','courier',courier_id);
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'assign',request);
    perform public.issue_delivery_code(shop,service_id);
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'start',request||'{"revision":1}');
    reset role;
    update auth.users set banned_until=now()+interval '1 hour' where id=courier_id;
    set local role authenticated;
    perform set_config('request.jwt.claim.sub',courier_id::text,true);
    begin
      perform public.courier_agenda(shop,main_seat,'{}',0);
      raise exception 'Agenda disponible tras suspensión';
    exception when insufficient_privilege then null;end;
    begin
      perform public.courier_confirm(shop,main_seat,service_id,2,gen_random_uuid(),null);
      raise exception 'Recuperación tras suspensión';
    exception when insufficient_privilege then null;end;
    set local role authenticated;
    perform set_config('request.jwt.claim.sub',courier_id::text,true);
    begin
      perform public.delivery_action(shop,main_seat,gen_random_uuid(),'fail',request||'{"revision":2,"status":"in_transit","reason":"Fallo sin acceso"}');
      raise exception 'Repartidor suspendido';
    exception when insufficient_privilege then null;end;
    perform set_config('request.jwt.claim.sub',owner_id::text,true);
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'fail',request||'{"revision":2,"status":"in_transit","reason":"Conductor suspendido"}');
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'assign',request||'{"revision":3,"status":"failed","courier":"","reason":"Asignación suspendida"}');
    perform public.delivery_action(shop,main_seat,gen_random_uuid(),'recover',request||slot||'{"revision":4,"status":"failed","reason":"Segunda visita","start":"10:10","end":"10:30"}');
    reset role;
    if exists(select from nuvora_private.delivery_codes where delivery_id=service_id) or
       (select count(*) from nuvora_private.delivery_events where leg=service_id and operation in ('recover','fail'))<>2 then raise exception 'Código o auditoría inconsistente'; end if;
    set local role authenticated;
    stats:=public.delivery_view(shop,main_seat,'board','{}',0);
    declare pair record; rule jsonb;
    begin
      for pair in select * from jsonb_each_text(stats->'metrics') loop
        rule:=case pair.key when 'unassigned' then '{"empty":true}'::jsonb when 'late' then '{"late":true}'::jsonb
          when 'total' then '{}'::jsonb else jsonb_build_object('phase',pair.key) end;
        if (public.delivery_view(shop,main_seat,'board',rule,0)->>'count')::int<>pair.value::int then raise exception 'Indicador %',pair.key;end if;
      end loop;
    end;
  end;
end $$;
rollback;
