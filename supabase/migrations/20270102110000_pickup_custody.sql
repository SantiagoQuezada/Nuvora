-- There is no backfill. A row exists only for a visit scheduled under this contract.
create table nuvora_private.pickup_custody(
 leg uuid primary key,shop uuid not null,seat uuid not null,customer uuid not null, ticket uuid references public.orders(id),
 tag text not null unique default ('NV-'||upper(replace(gen_random_uuid()::text,'-',''))),
 origin text not null check(origin in ('order','request')),
 mode text not null check(mode in ('pickup','both')),
 revision int not null default 0,offer jsonb,legs jsonb, booked_by uuid not null,
 bags smallint check(bags between 1 and 1000),driver uuid,taken timestamptz,
 counted smallint check(counted between 0 and 1000),receiver uuid,arrived timestamptz,
 issue text,closed_by uuid,cleared timestamptz,request uuid,
 created timestamptz not null default clock_timestamp(),
 unique(shop,seat,leg),check(receiver is null or (receiver<>driver and driver is not null)),
 check(arrived is null or (bags is not null and counted is not null and receiver is not null))
);
create unique index custody_one_order on nuvora_private.pickup_custody(ticket) where ticket is not null and taken is not null;
create index custody_queue on nuvora_private.pickup_custody(shop,seat,created desc,leg);
create table nuvora_private.custody_log(
 seq bigint generated always as identity primary key,leg uuid not null references nuvora_private.pickup_custody(leg),
 actor uuid not null,operation text not null, note text,original integer,checked integer,
 occurred timestamptz not null default clock_timestamp()
);
create index custody_trail on nuvora_private.custody_log(leg,seq);
create table nuvora_private.custody_commands(
 shop uuid,actor uuid,token uuid,seat uuid not null,signature bytea not null,leg uuid,primary key(shop,actor,token)
);
alter table nuvora_private.pickup_custody enable row level security;
alter table nuvora_private.custody_log enable row level security;
alter table nuvora_private.custody_commands enable row level security;
revoke all on nuvora_private.pickup_custody,nuvora_private.custody_log,nuvora_private.custody_commands from public,authenticated,anon,service_role;
alter table public.deliveries alter column order_id drop not null;
alter table public.deliveries add column pickup_request uuid references nuvora_private.pickup_custody(leg);
alter table public.deliveries add constraint pickup_only_without_order check(
 (order_id is not null and (pickup_request is null or pickup_request=id)) or
 (order_id is null and direction='pickup' and pickup_request is not null and pickup_request=id)
) not valid;
alter table public.deliveries validate constraint pickup_only_without_order;

-- Existing pricing, workflow and assignment guards remain in place.

create or replace function nuvora_private.guard_branch_operation() returns trigger
language plpgsql security definer set search_path='' as $$
declare actor_role public.staff_role:=public.my_role(new.laundry_id);
begin
  if not nuvora_private.branch_access(new.laundry_id,new.branch_id) then
    raise exception 'Sucursal no autorizada';
  end if;
  if tg_op='UPDATE' and (old.laundry_id,old.branch_id) is distinct from (new.laundry_id,new.branch_id) then
    raise exception 'La sucursal de la operación es permanente';
  end if;
  if tg_table_name='orders' then
    if tg_op='INSERT' or (new.paid_at,new.payment_method,new.revision) is distinct from (old.paid_at,old.payment_method,old.revision) then
      if actor_role not in ('owner','manager','cashier') then raise exception 'Operación no autorizada'; end if;
    elsif actor_role='operator' and new.status not in ('washing','ready') then
      raise exception 'El operador solo puede actualizar el proceso';
    elsif actor_role='cashier' and new.status not in ('completed',old.status) then
      raise exception 'Recepción solo puede marcar la entrega';
    end if;
  else
    if new.order_id is null then
      if not exists(select from nuvora_private.pickup_custody r where r.leg=new.id and r.shop=new.laundry_id and r.seat=new.branch_id
       and r.origin='request' and r.ticket is null and new.pickup_request=new.id and new.direction='pickup') then raise insufficient_privilege;end if;
    elsif not exists(select 1 from public.orders o where (o.laundry_id,o.id,o.branch_id)=(new.laundry_id,new.order_id,new.branch_id)) then
      raise exception 'La entrega debe pertenecer a la sucursal de su orden';
    end if;
    if new.courier_id is not null and (tg_op='INSERT' or new.courier_id is distinct from old.courier_id)
      and not exists(select 1 from public.membership_branches a join public.memberships m using(laundry_id,user_id)
        where (a.laundry_id,a.branch_id,a.user_id)=(new.laundry_id,new.branch_id,new.courier_id) and m.active and m.role='courier') then
      raise exception 'Repartidor sin acceso a esta sucursal';
    end if;
  end if;
  return new;
end $$;

create or replace function nuvora_private.delivery_guard() returns trigger language plpgsql security definer set search_path='' as $$
declare workflow text; who public.staff_role:=public.my_role(new.laundry_id);
begin
 if who is null or not coalesce(nuvora_private.branch_access(new.laundry_id,new.branch_id),false) then raise insufficient_privilege; end if;
 if tg_op='UPDATE' and (old.order_id,old.pickup_request) is distinct from (new.order_id,new.pickup_request) then
   if old.order_id is null and old.status='delivered' and new.order_id is not null
     and who in ('owner','manager') and (to_jsonb(new)-'order_id')=(to_jsonb(old)-'order_id')
     and exists(select from nuvora_private.pickup_custody c where c.leg=old.id and c.ticket=new.order_id and c.arrived is not null and (c.issue is null or c.cleared is not null))
   then return new;end if;
   raise insufficient_privilege;
 end if;
 if tg_op='UPDATE' then
   if old.cancelled_at is not null or old.status='delivered' or (new.direction,new.run_id) is distinct from (old.direction,old.run_id)
    then raise exception 'Servicio cerrado o modalidad inválida';end if;
   if new.status='delivered' and (who<>'courier' or auth.uid() is distinct from old.courier_id) then raise insufficient_privilege;end if;
   if new.cancelled_at is not null and (old.status='in_transit' or who not in ('owner','manager')) then raise insufficient_privilege; end if;
   if new.status<>old.status or new.scheduled_at<>old.scheduled_at or new.window_end is distinct from old.window_end
      or new.cancelled_at is not null or new.courier_id is distinct from old.courier_id then
     if new.status<>'delivered' and not (old.status='scheduled' and new.status='in_transit' and old.courier_id=new.courier_id) then delete from nuvora_private.delivery_codes where delivery_id=old.id;end if;
     -- Sólo iniciar con la misma asignación y horario conserva un código vigente.
   end if;
   new.revision:=old.revision+1;
 end if;
 if new.cancelled_at is null and new.status in ('in_transit','delivered') then
   if not nuvora_private.courier_ok(new.laundry_id,new.branch_id,new.courier_id) then raise insufficient_privilege; end if;
   select o.status::text into workflow from public.orders o where o.laundry_id=new.laundry_id and o.id=new.order_id and o.branch_id=new.branch_id for share;
   if new.order_id is null and new.direction='pickup' and exists(select from nuvora_private.pickup_custody c
      where c.leg=new.id and c.shop=new.laundry_id and c.seat=new.branch_id and c.ticket is null and c.origin='request') then workflow:='received';end if;
   if workflow is null or workflow in ('cancelled','completed') or
     (new.direction='dropoff' and workflow<>'ready') or
     (new.direction='pickup' and workflow<>'received') or
     (new.direction='dropoff' and exists(select from public.deliveries x where x.order_id=new.order_id and x.direction='pickup'
      and x.cancelled_at is null and x.status<>'delivered')) then raise exception 'La orden no permite este recorrido';end if;
 end if;
 return new;
end $$;

create or replace FUNCTION nuvora_private.issue_delivery_code(p_laundry uuid, p_delivery uuid)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare code text; salt uuid:=gen_random_uuid();
begin
  if public.my_role(p_laundry) is null or public.my_role(p_laundry) not in ('owner','manager') then
    raise exception 'Operación no autorizada';
  end if;
  perform 1 from public.deliveries where id=p_delivery and laundry_id=p_laundry and nuvora_private.branch_access(laundry_id,branch_id)
    and status in ('scheduled','in_transit') and cancelled_at is null and nuvora_private.courier_ok(laundry_id,branch_id,courier_id)
    and ((order_id is null and direction='pickup' and exists(select from nuvora_private.pickup_custody q
       where q.leg=p_delivery and q.shop=p_laundry and q.ticket is null and q.origin='request'))
       or exists(select from public.orders o where o.id=order_id and o.laundry_id=p_laundry and o.status not in ('cancelled','completed')
     and ((direction='pickup' and o.status='received') or (direction='dropoff' and o.status='ready'
       and not exists(select from public.deliveries other where other.order_id=o.id and other.direction='pickup' and other.status<>'delivered' and other.cancelled_at is null)))))
    for update;
  if not found then raise exception 'La entrega debe estar activa y asignada'; end if;
  if exists (select 1 from nuvora_private.delivery_codes where delivery_id=p_delivery and expires_at>now()) then
    raise exception 'Ya existe un código activo. Espera su vencimiento';
  end if;
  code := lpad((('x'||left(replace(gen_random_uuid()::text,'-',''),8))::bit(32)::bigint % 100000000)::text,8,'0');
  insert into nuvora_private.delivery_codes(delivery_id,encoded,salt,expires_at)
    values(p_delivery,nuvora_private.delivery_digest(p_delivery,salt,code),salt,now()+interval '30 minutes')
  on conflict(delivery_id) do update set encoded=excluded.encoded,salt=excluded.salt,
    expires_at=excluded.expires_at,attempts=0,verified=false;
  insert into nuvora_private.delivery_audit(laundry_id,delivery_id,actor_id,action)
    values(p_laundry,p_delivery,auth.uid(),'code_created');
  return code;
end $function$;

create or replace function nuvora_private.delivery_offer(shop uuid,branch uuid,p jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 z nuvora_private.delivery_zones;r nuvora_private.delivery_rates;s public.services;
 d date:=(p->'legs'->0->>'day')::date; offer jsonb;
begin
 if not exists(select from nuvora_private.delivery_rates t where t.laundry_id=shop and t.branch_id=branch) then
   -- Unconfigured branches remain operational. They do not receive a fictional free rate.
   return jsonb_build_object('configured',false);
 end if;
 if (p->>'order') is null and p->>'mode' in ('pickup','both') and exists(select from public.customers c
   where c.laundry_id=shop and c.id=(p->>'customer')::uuid and not c.archived) then null;
 elsif not exists(select from public.orders o where (o.laundry_id,o.branch_id,o.id,o.customer_id)=(shop,branch,(p->>'order')::uuid,(p->>'customer')::uuid) and o.status not in ('cancelled','completed') and o.paid_at is null) then raise insufficient_privilege; end if;
 select * into z from nuvora_private.delivery_zones t where t.laundry_id=shop and t.branch_id=branch and t.id=(p->>'zone')::uuid and t.active;
 if not found then raise exception 'Elige una zona activa de esta sucursal';end if;
 select * into r from nuvora_private.delivery_rates t where t.laundry_id=shop and t.branch_id=branch and t.zone_id=z.id
  and t.mode=p->>'mode' and t.active and t.start_day<=d and (t.end_day is null or t.end_day>=d);
 if not found then raise exception 'Sin tarifa vigente para esa fecha y modalidad';end if;
 if exists(select from jsonb_array_elements(p->'legs') leg where (leg->>'day')::date<r.start_day
    or (leg->>'day')::date>r.end_day) then raise exception 'Los trayectos requieren la misma vigencia';end if;
 select * into s from public.services t where t.id=r.service_id and t.laundry_id=shop and t.active and
   (t.available_everywhere or exists(select from public.catalog_service_branches a where a.laundry_id=shop and a.branch_id=branch and a.service_id=t.id)) for share;
 if not found then raise exception 'Revisa el concepto de la tarifa';end if;
 offer:=jsonb_build_object('configured',true,'mode',r.mode,'day',d,'zone',z.id,'name',z.name,'code',z.code,'zone_revision',z.revision,
   'rate',r.id,'revision',r.revision,'amount',r.amount,'currency','DOP','service',s.id,'concept',s.name,'unit',s.unit,
   'reason',r.free_reason,'start',r.start_day,'end',r.end_day,
   'tax',(select jsonb_build_object('classification',t.classification,'included',t.included,'rate',a.rate,'name',a.name)
           from public.service_tax_rules t left join public.taxes a on a.id=t.tax_id where t.laundry_id=shop and t.service_id=s.id));
 offer:=offer||jsonb_build_object('tax_amount',nuvora_private.commercial_tax(r.amount,(offer->'tax'->>'rate')::numeric,coalesce((offer->'tax'->>'included')::boolean,false)));
 offer:=offer||jsonb_build_object('final',r.amount+case when coalesce((offer->'tax'->>'included')::boolean,false) then 0 else coalesce((offer->>'tax_amount')::numeric,0) end);
 return offer||jsonb_build_object('confirmation',md5(jsonb_build_array(shop,branch,p->'order',p->'customer',p->'legs',offer)::text));
end $$;

create or replace function nuvora_private.delivery_action(shop uuid,branch uuid,request_id uuid,command text,params jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
 me uuid:=auth.uid(); staff public.staff_role; target uuid; fingerprint bytea:=sha256(convert_to(jsonb_build_array(branch,command,params)::text,'UTF8'));
 saved nuvora_private.delivery_commands%rowtype; ticket public.orders%rowtype; leg public.deliveries%rowtype;
 parts jsonb; entry jsonb; i int:=0; starts_at timestamptz; ends_at timestamptz; previous_end timestamptz;
 driver uuid; number text; reason text:=btrim(params->>'reason'); route text; action_id uuid; run_key uuid:=gen_random_uuid();
 offer jsonb; rate_code uuid; leg_day date; charge nuvora_private.delivery_charges;
begin
 if me is null or request_id is null or jsonb_typeof(params) is distinct from 'object' then raise insufficient_privilege;end if;
 perform 1 from public.memberships where laundry_id=shop and user_id=me for share;
 select public.my_role(shop) into staff;
 if staff is null or staff not in ('owner','manager','courier') or
   (staff='courier' and command not in ('start','fail','lookup')) or not coalesce(nuvora_private.branch_access(shop,branch),false)
   then raise insufficient_privilege; end if;
 perform from public.branches b where b.laundry_id=shop and b.id=branch and b.active for share;
 if not found then raise insufficient_privilege; end if;
 if staff<>'owner' then
   perform from public.membership_branches mb where mb.laundry_id=shop and mb.branch_id=branch and mb.user_id=me for share;
   if not found then raise insufficient_privilege;end if;
 end if;
 insert into nuvora_private.delivery_commands(shop,actor,token,branch,signature) values(shop,me,request_id,branch,fingerprint)
 on conflict on constraint delivery_commands_pkey do nothing;
 select * into strict saved from nuvora_private.delivery_commands r where (r.shop,r.actor,r.token)=($1,me,$3) for update;
 -- The command row lock also serializes a probe against a submission still in flight.
 -- A missing result is unknown: roll back the provisional row rather than consume the key.
 if command='lookup' then
   if saved.branch is distinct from branch then raise insufficient_privilege;end if;
   if saved.result is null then raise exception using errcode='P4093',message='Sin resultado confirmado';end if;
 elsif saved.signature<>fingerprint then raise exception using errcode='P4091',message='Clave utilizada con otros datos'; end if;
 if saved.result is not null then
    if staff='courier' and not exists(select from public.deliveries where id=saved.result and courier_id=me and branch_id=branch) then raise insufficient_privilege; end if;
    return saved.result;
 end if;
 if command is null or command not in ('create','assign','schedule','start','cancel','fail','recover') then raise invalid_parameter_value;end if;
 if command='create' then
   target:=(params->>'order')::uuid;
 else
   action_id:=(params->>'id')::uuid;
   select order_id into target from public.deliveries where laundry_id=shop and branch_id=branch and id=action_id and (staff<>'courier' or courier_id=me);
 end if;
 if target is null then
   if command='create' or not exists(select from nuvora_private.pickup_custody u where u.leg=action_id and u.shop=delivery_action.shop and u.seat=branch and u.origin='request' and u.ticket is null) then raise insufficient_privilege;end if;
   ticket.status:='received';
 else
   select * into ticket from public.orders o where (o.laundry_id,o.branch_id,o.id)=(shop,branch,target) for update;
   if not found then raise insufficient_privilege;end if;
 end if;
 if command not in ('cancel','fail') and ticket.status in ('completed','cancelled') then raise exception 'Orden cerrada';end if;
 if command='create' then
   perform pg_advisory_xact_lock(hashtextextended('dv22:'||branch,0));
   if params ?| array['price','amount','currency','fee','total','service_id','rate_id','discount','tax'] then raise invalid_parameter_value;end if;
   offer:=nuvora_private.delivery_offer(shop,branch,params);
   if (offer->>'configured')::boolean then
     perform nuvora_private.delivery_unlocked(target);
     if offer->>'confirmation' is distinct from params->>'confirmation' then
       raise exception using errcode='P4095',message='Tarifa modificada. Vuelve a cotizar y confirmar.';end if;
     rate_code:=(offer->>'rate')::uuid;
   elsif params ? 'confirmation' or nullif(params->>'zone','') is not null then raise invalid_parameter_value;
   end if;
   parts:=params->'legs';
   if jsonb_typeof(parts) is distinct from 'array' or jsonb_array_length(parts) not between 1 and 2
      or (params->>'customer')::uuid is distinct from ticket.customer_id
      or not exists(select from public.customers c where c.id=ticket.customer_id and c.laundry_id=shop and not c.archived) then raise invalid_parameter_value;end if;
   if exists(select from public.deliveries d where d.order_id=target and d.cancelled_at is null and (d.status<>'delivered' or d.direction='dropoff')) then
      raise unique_violation using message='Ya hay un servicio para esta orden';end if;
   if params->>'mode' not in ('pickup','dropoff','both') or (params->>'mode') is null
      or jsonb_array_length(parts)<>(case when params->>'mode'='both' then 2 else 1 end) then raise invalid_parameter_value;end if;
   action_id:=gen_random_uuid();
 else
   select * into leg from public.deliveries d where d.id=action_id and d.laundry_id=shop and d.branch_id=branch for update;
   if not found or leg.order_id is distinct from target or leg.cancelled_at is not null or leg.status='delivered' or leg.revision is distinct from (params->>'revision')::integer
      or leg.status::text is distinct from params->>'status' then raise exception using errcode='P4092',message='Delivery modificado';end if;
   if staff='courier' and leg.courier_id is distinct from me then raise insufficient_privilege; end if;
   if target is null and command in ('schedule','recover') and exists(
     select from nuvora_private.pickup_custody c where c.leg=leg.id and c.offer->>'start' is not null
       and ((params->>'day')::date<(c.offer->>'start')::date or (params->>'day')::date>(c.offer->>'end')::date)
   ) then raise exception 'La nueva fecha requiere revisar el contrato';end if;
   if command not in ('cancel','fail') and leg.direction='pickup' and ticket.status<>'received' then
     raise exception using errcode='P4092',message='El retiro ya no corresponde a esta orden';
   end if;
   if command in ('fail','cancel','recover') or (command='assign' and leg.courier_id is not null) then
     if coalesce(length(reason),0) not between 4 and 300 then raise invalid_parameter_value;end if;
   end if;
   if length(reason)>300 then raise invalid_parameter_value;end if;
   perform set_config('nuvora.delivery_reason',coalesce(reason,''),true);
   if exists(select from public.deliveries dep where dep.run_id=leg.run_id and dep.direction='pickup' and leg.direction='dropoff'
       and dep.status<>'delivered' and dep.cancelled_at is null) and command not in ('assign','schedule') then raise invalid_parameter_value; end if;
   if command='start' and (leg.courier_id is null or not nuvora_private.courier_ok(shop,branch,leg.courier_id)) then raise insufficient_privilege;end if;
   select * into charge from nuvora_private.delivery_charges h where h.run_id=leg.run_id and h.order_id=target and h.revoked_at is null for update;
   if command='cancel' then
     perform from public.deliveries d where d.run_id=leg.run_id for update;
     if leg.status='in_transit' or exists(select from public.deliveries d where d.run_id=leg.run_id and d.status='in_transit') then raise invalid_parameter_value;end if;
     if charge.run_id is not null then
       if exists(select from public.invoices i where i.order_id=target and i.status='draft') then
         raise exception using errcode='P4094',message='Descarta el borrador antes de cancelar el servicio.';
       end if;
       if exists(select from public.deliveries d where d.run_id=leg.run_id and d.status='delivered')
          or exists(select from public.invoices i where i.order_id=target) then
         if staff<>'owner' or coalesce(params->>'decision','') not in ('retain','withdraw') then
           raise exception using errcode='P4094',message='Se requiere decisión del administrador y revisión previa en Facturación.';
         end if;
         perform nuvora_private.require_admin_mfa();
         perform from public.invoices i where i.order_id=target for update;
         if params->>'decision'='withdraw' and exists(
           select from public.invoice_items l join public.invoices i on i.id=l.invoice_id
           where l.delivery_run_id=charge.run_id and i.order_id=target and i.status='issued'
             and l.total>coalesce((select sum(c.total) from public.credit_note_items c
               where c.invoice_item_id=l.id and c.invoice_id=i.id),0)
         ) then
           raise exception using errcode='P4094',message='Corrige primero la línea de Delivery en Facturación y revisa el saldo y las devoluciones.';
         end if;
         perform set_config('nuvora.delivery_reason',
          case params->>'decision' when 'retain' then 'Mantener cargo: ' else 'Retirar cargo: ' end||left(reason,275),true);
       else
         perform nuvora_private.delivery_unlocked(target);
         if params->>'decision'='retain' then raise invalid_parameter_value;end if;
       end if;
       if params->>'decision' is distinct from 'retain' then
         update nuvora_private.delivery_charges set revoked_at=clock_timestamp(),revoked_by=me where run_id=charge.run_id;
       end if;
     end if;
     update public.deliveries d set cancelled_at=clock_timestamp(),status='failed'
       where (d.id=leg.id or d.run_id=leg.run_id) and d.cancelled_at is null and d.status not in ('delivered','in_transit');
   elsif command='start' then
     if leg.status<>'scheduled' or leg.courier_id is null then raise invalid_parameter_value;end if;
     update public.deliveries set status='in_transit' where id=leg.id;
   elsif command='fail' then
     if leg.status<>'in_transit' then raise invalid_parameter_value;end if;
     update public.deliveries set status='failed' where id=leg.id;
   elsif command='assign' then
     driver:=nullif(params->>'courier','')::uuid;
     if driver is not null and not nuvora_private.courier_ok(shop,branch,driver) then raise insufficient_privilege; end if;
     if leg.status not in ('scheduled','failed') or driver is not distinct from leg.courier_id then raise invalid_parameter_value;end if;
     update public.deliveries set courier_id=driver where id=leg.id;
   elsif command in ('schedule','recover') then
     if (command='recover' and leg.status<>'failed') or (command='schedule' and leg.status<>'scheduled') then raise invalid_parameter_value;end if;
     parts:=jsonb_build_array(params);
   end if;
 end if;

 if parts is not null then
   for entry in select value from jsonb_array_elements(parts) loop
     i:=i+1;
     starts_at:=((entry->>'day')||' '||(entry->>'start'))::timestamp at time zone 'America/Santo_Domingo';
     ends_at:=((entry->>'day')||' '||(entry->>'end'))::timestamp at time zone 'America/Santo_Domingo';
     if not coalesce(entry->>'day' ~ '^\d{4}-\d{2}-\d{2}$' and entry->>'start' ~ '^([01]\d|2[0-3]):[0-5]\d$'
       and entry->>'end' ~ '^([01]\d|2[0-3]):[0-5]\d$',false)
       or starts_at<clock_timestamp()-interval '1 minute' or ends_at<=starts_at or starts_at<previous_end
       or starts_at>now()+interval '2 years' then raise invalid_datetime_format;end if;
     previous_end:=ends_at;
     if command='create' then
       route:=case when params->>'mode'='both' then case i when 1 then 'pickup' else 'dropoff' end else params->>'mode' end;
       if rate_code is not null and not exists(select from nuvora_private.delivery_rates t where t.id=rate_code and t.start_day<=(entry->>'day')::date and (t.end_day is null or (entry->>'day')::date<=t.end_day)) then raise exception 'Los dos trayectos requieren la misma vigencia';end if;
       if route='pickup' and ticket.status<>'received' then raise exception 'Retiro incompatible con la orden';end if;
       number:=regexp_replace(entry->>'phone','[ .()+-]','','g');
       driver:=nullif(entry->>'courier','')::uuid;
       if coalesce(length(btrim(entry->>'contact')),0) not between 2 and 120
          or coalesce(length(btrim(entry->>'address')),0) not between 5 and 300 or coalesce(number,'')!~ '^[0-9]{10,15}$'
          or entry->>'phone' !~ '^[+]?[0-9 ().-]{10,28}$' or length(entry->>'landmark')>200 or length(entry->>'instructions')>400
          or (entry->>'contact') ~ '[[:cntrl:]]' or (entry->>'address') ~ '[[:cntrl:]]'
          then raise invalid_parameter_value; end if;
       insert into public.deliveries(run_id,laundry_id,branch_id,order_id,direction,courier_id,contact_name,phone,address,landmark,instructions,scheduled_at,window_end)
        values(run_key,shop,branch,target,route,driver,trim(entry->>'contact'),trim(entry->>'phone'),trim(entry->>'address'),
         nullif(trim(entry->>'landmark'),''),nullif(trim(entry->>'instructions'),''),starts_at,ends_at) returning id into target;
       if i=1 then action_id:=target;end if;
       target:=ticket.id;
     else
       -- Keep the original window, even after a catalog edit or retirement.
       if charge.run_id is not null and (charge.snapshot->>'start' is null
          or (entry->>'day')::date < (charge.snapshot->>'start')::date
          or (entry->>'day')::date > (charge.snapshot->>'end')::date) then
         raise exception using errcode='P4095',message='Fecha fuera del contrato. Solicita revisión administrativa antes de cambiar el precio.';
       end if;
       if (command='recover' and leg.courier_id is not null and not nuvora_private.courier_ok(shop,branch,leg.courier_id))
         or exists(select from public.deliveries x where x.run_id=leg.run_id and x.id<>leg.id and x.cancelled_at is null and
           ((leg.direction='pickup' and x.scheduled_at<ends_at) or
            (leg.direction='dropoff' and coalesce(x.completed_at,x.window_end,x.scheduled_at)>starts_at)))
         then raise invalid_parameter_value; end if;
       if command='recover' then
         update public.deliveries set scheduled_at=starts_at,window_end=ends_at,status='scheduled' where id=action_id;
       else
         if (starts_at,ends_at) is not distinct from (leg.scheduled_at,leg.window_end) then raise invalid_parameter_value;end if;
         update public.deliveries set scheduled_at=starts_at,window_end=ends_at where id=action_id;
       end if;
     end if;
   end loop;
 end if;
 perform set_config('nuvora.delivery_reason','',true);
 if command='create' and rate_code is not null then
   insert into nuvora_private.delivery_charges(run_id,laundry_id,branch_id,order_id,rate_id,zone_id,mode,service_id,description,unit,amount,snapshot,actor)
    values(run_key,shop,branch,target,rate_code,(offer->>'zone')::uuid,offer->>'mode',(offer->>'service')::uuid,
      concat('Delivery · ',case offer->>'mode' when 'pickup' then 'Retiro' when 'dropoff' then 'Entrega' else 'Retiro y entrega' end,' · ',offer->>'name'),
      offer->>'unit',(offer->>'amount')::numeric,offer-'confirmation',me);
 end if;
 update nuvora_private.delivery_commands r set result=action_id where (r.shop,r.actor,r.token)=($1,me,$3);
 return action_id;
end $$;

create or replace function nuvora_private.courier_lock(shop uuid,leg uuid)
returns public.deliveries language plpgsql security definer set search_path='' as $$
declare me uuid:=auth.uid(); d public.deliveries;
begin
 perform from public.memberships m where m.laundry_id=shop and m.user_id=me and m.role='courier' and m.active for share;
 if not found or public.my_role(shop) is distinct from 'courier' then raise insufficient_privilege;end if;
 select * into d from public.deliveries where id=leg and laundry_id=shop and courier_id=me and cancelled_at is null;
 if not found then raise insufficient_privilege;end if;
 perform from public.branches b where b.laundry_id=shop and b.id=d.branch_id and b.active for share;
 if not found then raise insufficient_privilege;end if;
 perform from public.membership_branches m where m.laundry_id=shop and m.user_id=me and m.branch_id=d.branch_id for share;
 if not found or not nuvora_private.courier_ok(shop,d.branch_id,me) or not coalesce(nuvora_private.branch_access(shop,d.branch_id),false) then raise insufficient_privilege;end if;
 if d.order_id is not null then
 perform from public.orders o where o.id=d.order_id and o.branch_id=d.branch_id and o.laundry_id=shop for update;
 if not found then raise insufficient_privilege;end if;
 end if;
 select * into d from public.deliveries a where a.id=leg and a.laundry_id=shop and a.courier_id=me and a.cancelled_at is null
    and a.branch_id=d.branch_id and a.order_id is not distinct from d.order_id for update;
 if not found then raise insufficient_privilege;end if;
 return d;
end $$;

create or replace function nuvora_private.courier_agenda(shop uuid,branch uuid,filters jsonb,page_start int)
returns jsonb language plpgsql stable security definer set search_path='' set jit=off set plan_cache_mode='force_custom_plan' as $$
declare
 me uuid:=auth.uid(); staff_name text; seats uuid[]; payload jsonb;
 tab text:=coalesce(filters->>'tab','active'); kind text:=coalesce(filters->>'direction','');
 stage text:=coalesce(filters->>'status',''); chosen date:=nullif(filters->>'day','')::date;
 today date:=(now() at time zone 'America/Santo_Domingo')::date;
begin
 if public.my_role(shop) is distinct from 'courier' or me is null then raise insufficient_privilege;end if;
 if page_start is null or page_start not between 0 and 2000000 or jsonb_typeof(filters) is distinct from 'object'
   or tab not in ('active','today','next','history','issues','holding')
   or stage not in ('','scheduled','in_transit','failed','delivered','late') or kind not in ('','pickup','dropoff') then
    raise invalid_parameter_value;
 end if;
 select m.staff_name into staff_name from public.memberships m where m.user_id=me and m.laundry_id=shop and m.active;
 select array_agg(b.id) into seats from public.branches b where b.laundry_id=shop and (branch is null or branch=b.id)
   and nuvora_private.courier_ok(shop,b.id,me) and nuvora_private.branch_access(shop,b.id);
 if seats is null then raise insufficient_privilege;end if;
 with mine as materialized (
   select d.id,(case when d.status='delivered' and c.taken is not null and c.arrived is null then 'custody' else d.status::text end) state,d.direction way,d.scheduled_at ts,
    d.status in ('scheduled','in_transit') and coalesce(d.window_end,d.scheduled_at)<now() late
   from public.deliveries d left join nuvora_private.pickup_custody c on c.leg=d.id and c.driver=me where d.laundry_id=courier_agenda.shop and d.branch_id=any(seats)
     and d.cancelled_at is null and d.courier_id=me
 ), matched as materialized (
   select * from mine where (kind='' or way=kind) and (stage='' or state=stage or (stage='late' and late))
     and (chosen is null or (ts at time zone 'America/Santo_Domingo')::date=chosen)
     and case tab when 'active' then state in ('scheduled','in_transit','custody')
       when 'today' then (ts at time zone 'America/Santo_Domingo')::date=today
       when 'next' then state='scheduled' and (ts at time zone 'America/Santo_Domingo')::date>today
       when 'issues' then state='failed' when 'holding' then state='custody' else state in ('failed','delivered') end
 ), portion as materialized (
    select * from matched order by (state='in_transit') desc,
     case when tab in ('history','issues') then ts end desc,ts,id limit 12 offset page_start
 ), cards as (
    select p.ts,p.state,p.id,jsonb_build_object('id',d.id,'branch_id',d.branch_id,'branchName',b.name,'number',case when o.id is null then to_jsonb(c.tag) else to_jsonb(o.order_number) end,'transport',c.tag,'bags',c.bags,'arrival',c.arrived,'review',c.issue is not null and c.cleared is null,
       'direction',p.way,'scheduled_at',p.ts,'window_end',d.window_end,'status',p.state,'revision',d.revision,'late',p.late,
       'can_start',p.state='scheduled' and ((p.way='pickup' and (o.status='received' or (d.order_id is null and c.origin='request'))) or
         (p.way='dropoff' and o.status='ready' and not exists(select from public.deliveries x where x.order_id=o.id
           and x.direction='pickup' and x.cancelled_at is null and x.status<>'delivered'))))
       ||case when p.state in ('scheduled','in_transit') then jsonb_build_object('contact_name',d.contact_name,'phone',d.phone,
         'address',d.address,'landmark',d.landmark,'instructions',d.instructions) else '{}'::jsonb end card
    from portion p join public.deliveries d on d.id=p.id join public.branches b on b.id=d.branch_id
    left join nuvora_private.pickup_custody c on c.leg=d.id
    left join public.orders o on (o.laundry_id,o.branch_id,o.id)=(courier_agenda.shop,d.branch_id,d.order_id)
 )
 select jsonb_build_object('name',staff_name,'total',(select count(*) from matched),
   'counts',(select jsonb_build_object('scheduled',count(*) filter(where state='scheduled'),
    'in_transit',count(*) filter(where state='in_transit'),'delivered',count(*) filter(where state='delivered'),
    'late',count(*) filter(where late)) from mine),
   'rows',coalesce((select jsonb_agg(card order by (state='in_transit') desc,case when tab in ('history','issues') then ts end desc,ts,id) from cards),'[]')) into payload;
 return payload;
end $$;

-- Only new pickups enrol. Price and order workflows are independent from physical custody.
create function nuvora_private.custody_visit() returns trigger language plpgsql security definer set search_path='' as $$
declare event_name text; pieces integer; original smallint;
begin
 if new.direction<>'pickup' then return null;end if;
 if tg_op='INSERT' then
   if new.order_id is not null then
    insert into nuvora_private.pickup_custody(leg,shop,seat,customer,ticket,origin,mode,booked_by)
     select new.id,new.laundry_id,new.branch_id,o.customer_id,o.id,'order',
       case when exists(select from public.deliveries b where b.run_id=new.run_id and b.direction='dropoff') then 'both' else 'pickup' end,auth.uid()
       from public.orders o where o.id=new.order_id and o.branch_id=new.branch_id and o.laundry_id=new.laundry_id and o.status='received' for update;
    if not found then raise exception 'La orden debe estar recibida';end if;
   end if;
   event_name:='Programado';
 elsif old.order_id is null and new.order_id is not null then return null;
 else
   if not exists(select from nuvora_private.pickup_custody h where h.leg=new.id) then return null;end if;
   if new.status='delivered' then
     pieces:=nullif(current_setting('nuvora.bag_count',true),'')::int;
     if pieces is null or pieces not between 1 and 1000 or auth.uid() is distinct from new.courier_id then raise exception 'Indica los bultos retirados';end if;
     update nuvora_private.pickup_custody h set driver=new.courier_id,bags=pieces,taken=clock_timestamp(),revision=revision+1
      where h.leg=new.id and h.taken is null;
     if not found then raise invalid_parameter_value;end if;
     insert into nuvora_private.custody_log(leg,actor,operation,original)
       values(new.id,auth.uid(),'Retiro confirmado por código',pieces),(new.id,auth.uid(),'En custodia del repartidor',pieces);
     return null;
   end if;
   update nuvora_private.pickup_custody set revision=revision+1 where leg=new.id;
   event_name:=case when new.cancelled_at is not null then 'Cancelado' when new.status='failed' then 'Incidencia de recorrido'
     when new.status='in_transit' then 'En camino' when new.courier_id is distinct from old.courier_id then 'Asignación actualizada'
     else 'Programación revisada' end;
 end if;
 insert into nuvora_private.custody_log(leg,actor,operation,note) values(new.id,auth.uid(),event_name,
   nullif(current_setting('nuvora.delivery_reason',true),''));
 return null;
end $$;
create trigger custody_track after insert or update of status,cancelled_at,courier_id,scheduled_at,window_end on public.deliveries
 for each row execute function nuvora_private.custody_visit();

create function nuvora_private.custody_order_gate() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if old.status is distinct from new.status or old.customer_id is distinct from new.customer_id then
   if exists(select from nuvora_private.pickup_custody k join public.deliveries d on d.id=k.leg where k.ticket=old.id
     and d.cancelled_at is null and (new.status<>'cancelled' or k.taken is not null) and (k.arrived is null or (k.issue is not null and k.cleared is null)
       or new.customer_id is distinct from k.customer or (new.status='cancelled' and k.taken is not null))) then
     raise exception using errcode='P4092',message='Revisa la recepción de Delivery y la custodia de la orden';end if;
 end if;
 return new;
end $$;
create trigger hold_pickup before update of status,customer_id on public.orders for each row execute function nuvora_private.custody_order_gate();

create function nuvora_private.confirm_packages(shop uuid,branch uuid,leg uuid,expected integer,token uuid,passcode text,packages int)
returns text language plpgsql security definer set search_path='' as $$
declare outcome text;
begin
 if passcode is not null and exists(select from nuvora_private.pickup_custody k where k.leg=$3 and k.shop=$1 and k.seat=$2)
    and (packages is null or packages not between 1 and 1000) then raise invalid_parameter_value;end if;
 perform set_config('nuvora.bag_count',coalesce(packages::text,''),true);
 outcome:=nuvora_private.courier_confirm(shop,branch,leg,expected,token,passcode);
 perform set_config('nuvora.bag_count','',true);
 return outcome;
end $$;
create function public.confirm_packages(shop uuid,branch uuid,leg uuid,expected integer,token uuid,passcode text,packages int)
returns text language sql security invoker set search_path='' as $$select nuvora_private.confirm_packages(shop,branch,leg,expected,token,passcode,packages)$$;
create function nuvora_private.custody_lock(p_shop uuid,p_branch uuid)
returns public.staff_role language plpgsql security definer set search_path='' as $$
declare staff public.staff_role;
begin
 select m.role into staff from public.memberships m where m.laundry_id=p_shop and m.user_id=auth.uid() and m.active for share;
 if not found or staff not in ('owner','manager') or public.my_role(p_shop) is distinct from staff then raise insufficient_privilege;end if;
 perform from public.branches b where b.laundry_id=p_shop and b.id=p_branch and b.active for share;
 if not found then raise insufficient_privilege;end if;
 if staff='manager' then
  perform from public.membership_branches m where m.laundry_id=p_shop and m.branch_id=p_branch and m.user_id=auth.uid() for share;
  if not found then raise insufficient_privilege;end if;
 end if;
 if not coalesce(nuvora_private.branch_access(p_shop,p_branch),false) then raise insufficient_privilege;end if;
 return staff;
end $$;

create function nuvora_private.custody_plan(s uuid,b uuid,person uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select from public.customers c where c.laundry_id=s and c.id=person and not c.archived)
  and coalesce(nuvora_private.branch_access(s,b),false)
$$;
create function nuvora_private.custody_insert(s uuid,b uuid,run_key uuid,leg_id uuid,ticket_id uuid,way text,entry jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare starts timestamptz; ends timestamptz; courier uuid:=(entry->>'courier')::uuid;
begin
 if entry->>'day' !~ '^\d{4}-\d\d-\d\d$' or entry->>'start' !~ '^([01]\d|2[0-3]):[0-5]\d$' or entry->>'end' !~ '^([01]\d|2[0-3]):[0-5]\d$'
    or coalesce(length(trim(entry->>'address')),0) not between 5 and 300 or coalesce(length(trim(entry->>'contact')),0) not between 2 and 120
    or coalesce(entry->>'phone','')!~ '^\+?[0-9 ().-]{10,28}$' or length(regexp_replace(entry->>'phone','[^0-9]','','g')) not between 10 and 15
    or length(entry->>'landmark')>200 or length(entry->>'instructions')>400 or concat(entry->>'address',entry->>'contact',entry->>'landmark',entry->>'instructions')~'[[:cntrl:]]'
    or not coalesce(nuvora_private.courier_ok(s,b,courier),false) then raise exception 'Verifica contacto, dirección, horario y repartidor';end if;
 starts:=((entry->>'day')||' '||(entry->>'start'))::timestamp at time zone 'America/Santo_Domingo';
 ends:=((entry->>'day')||' '||(entry->>'end'))::timestamp at time zone 'America/Santo_Domingo';
 if starts is null or ends is null or starts<clock_timestamp()-interval '1 min' or starts>now()+interval '2 years' or ends<=starts then raise exception 'Revisa la ventana de servicio';end if;
 insert into public.deliveries(id,run_id,laundry_id,branch_id,order_id,pickup_request,direction,courier_id,contact_name,phone,address,landmark,instructions,scheduled_at,window_end)
 values(leg_id,run_key,s,b,ticket_id,case when ticket_id is null then leg_id end,way,courier,trim(entry->>'contact'),trim(entry->>'phone'),
 trim(entry->>'address'),nullif(trim(entry->>'landmark'),''),nullif(trim(entry->>'instructions'),''),starts,ends);
end $$;

create function nuvora_private.custody_read(s uuid,b uuid,kind text,pattern text,skip_count integer)
returns jsonb language plpgsql stable security definer set search_path='' set jit=off as $$
declare response jsonb; who public.staff_role:=public.my_role(s); needle text:=lower(trim(coalesce(pattern,'')));
begin
 if who is null or who not in ('owner','manager') or not coalesce(nuvora_private.branch_access(s,b),false) then raise insufficient_privilege;end if;
 if kind is null or skip_count is null or skip_count not between 0 and 2000000 or length(needle)>100 then raise invalid_parameter_value;end if;
 if kind='people' then
   if length(needle)<2 then return '[]';end if;
   return (select coalesce(jsonb_agg(entry),'[]') from (
    select jsonb_build_object('customer',c.id,'id','','name',c.name,'address',c.address,'district',c.district,
     'contact_phone',c.contact_phone,'phone',c.phone,'location_hint',c.location_hint,'order_number','','status','received') entry
     from public.customers c where c.laundry_id=s and not c.archived and
     (strpos(lower(c.name),needle)>0 or (needle~'^[0-9]{3,}$' and strpos(regexp_replace(coalesce(c.phone,''),'[^0-9]','','g'),needle)>0))
     order by c.name,c.id offset skip_count limit 21) z);
 end if;
 if kind='trail' then
   if not exists(select from nuvora_private.pickup_custody r where r.leg=pattern::uuid and r.shop=s and r.seat=b) then raise insufficient_privilege;end if;
   return (select coalesce(jsonb_agg(event),'[]') from (
     select jsonb_build_object('id',h.seq,'operation',h.operation,'name',m.staff_name,'time',h.occurred,
       'note',h.note,'original',h.original,'checked',h.checked) event from nuvora_private.custody_log h
      left join public.memberships m on m.user_id=h.actor and m.laundry_id=s where h.leg=pattern::uuid order by h.seq desc offset skip_count limit 21
    ) k);
 end if;
 if kind not in ('queue','planned','review','accepted','convert','archive','all','cancelled') then raise invalid_parameter_value;end if;
 with base as materialized(
   select d.id,d.scheduled_at,d.status::text stage,d.revision route_version,k.revision,c.name person,k.tag,o.order_number,
     case when k.leg is null then 'archive' when d.cancelled_at is not null then 'cancelled'
     when k.issue is not null and k.cleared is null then 'review' when k.arrived is not null and k.ticket is null then 'convert'
     when k.arrived is not null then 'accepted' when k.taken is not null then 'queue' else 'planned' end phase
    from public.deliveries d left join nuvora_private.pickup_custody k on k.leg=d.id
    left join public.orders o on o.id=d.order_id and (o.laundry_id,o.branch_id)=(s,b)
    join public.customers c on c.id=coalesce(k.customer,o.customer_id) and c.laundry_id=s
    where d.laundry_id=s and d.branch_id=b and d.direction='pickup'
    and (needle='' or strpos(lower(k.tag),needle)>0 or strpos(lower(c.name),needle)>0 or strpos(lower(o.order_number::text),needle)>0 or strpos(d.id::text,needle)>0)
 ), portion as (select * from base where kind='all' or phase=kind order by scheduled_at desc,id limit 12 offset skip_count)
 select jsonb_build_object('counts',(select jsonb_object_agg(phase,n) from (select phase,count(*) n from base group by phase)t),
  'total',(select count(*) from base where kind='all' or phase=kind),
  'rows',coalesce((select jsonb_agg(to_jsonb(p)||jsonb_build_object(
    'driver',m.staff_name,'assignee',coalesce(k.driver,d.courier_id),'contact',d.contact_name,'address',d.address,
    'mode',k.mode,'requested',k.origin='request','customer',k.customer,'ticket',k.ticket,'bags',k.bags,'counted',k.counted,
    'issue',k.issue,'taken',k.taken,'arrived',k.arrived,'cleared',k.cleared,'window',d.window_end,'offer',k.offer-'confirmation',
    'instructions',d.instructions,'run',d.run_id,'charged',fee.snapshot->'final','revoked',fee.revoked_at)
    order by p.scheduled_at desc,p.id) from portion p join public.deliveries d on d.id=p.id
    left join nuvora_private.pickup_custody k on k.leg=p.id
    left join nuvora_private.delivery_charges fee on fee.run_id=d.run_id
    left join public.memberships m on m.user_id=coalesce(k.driver,d.courier_id) and m.laundry_id=s),'[]')) into response;
 return response;
end $$;
create function nuvora_private.custody_write(s uuid,b uuid,nonce uuid,op text,p jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare actor_id uuid:=auth.uid();staff public.staff_role;signature_value bytea:=sha256(convert_to(jsonb_build_array(b,op,p)::text,'UTF8'));
 prior nuvora_private.custody_commands; booking nuvora_private.pickup_custody; visit public.deliveries; linked public.orders;
 target uuid:=(p->>'leg')::uuid; client_id uuid:=(p->>'customer')::uuid; pieces integer:=(p->>'count')::int;
 why text:=nullif(trim(p->>'note'),''); problem text:=nullif(p->>'issue',''); label text; offer jsonb;
 mode text:=p->>'mode'; entry jsonb:=p->'legs'->0;second_leg jsonb;leg_id uuid; key_order uuid; proof uuid;
begin
 staff:=nuvora_private.custody_lock(s,b);
 if nonce is null or op is null or op not in ('book','receive','resolve','convert')
    or jsonb_typeof(p) is distinct from 'object' or length(p::text)>64000 then raise invalid_parameter_value;end if;
 if length(why)>400 or why~'[[:cntrl:]]' then raise exception 'Revisa la observación';end if;
 insert into nuvora_private.custody_commands values(s,actor_id,nonce,b,signature_value,null) on conflict do nothing;
 select * into strict prior from nuvora_private.custody_commands x where x.shop=s and x.actor=actor_id and x.token=nonce for update;
 if prior.signature<>signature_value or prior.seat<>b then raise exception using errcode='P4091',message='La operación original contiene otros datos';end if;
 if prior.leg is not null then
   if op='convert' then return (select k.ticket from nuvora_private.pickup_custody k where k.leg=prior.leg and k.shop=s and k.seat=b);end if;
   return prior.leg;
 end if;
 if op='book' then
   if p - array['customer','legs','mode','zone','confirmation'] <> '{}'::jsonb or mode is null or mode not in ('pickup','both')
     or jsonb_typeof(p->'legs') is distinct from 'array' or jsonb_array_length(p->'legs')<>(case when mode='both' then 2 else 1 end)
     or nullif(entry->>'courier','') is null then raise invalid_parameter_value;end if;
   perform from public.customers c where c.laundry_id=s and c.id=client_id and not c.archived for share;
   if not found then raise insufficient_privilege;end if;
   perform pg_advisory_xact_lock(hashtextextended('dv22:'||b,0));
   offer:=nuvora_private.delivery_offer(s,b,p);
   if (offer->>'configured')::boolean and (nullif(offer->>'confirmation','') is null or offer->>'confirmation' is distinct from p->>'confirmation') then
     raise exception using errcode='P4095',message='Vuelve a consultar la tarifa antes de confirmar';end if;
   if not (offer->>'configured')::boolean and (p?'zone' or p?'confirmation') then raise invalid_parameter_value;end if;
   if mode='both' and ((p->'legs'->1->>'day')::date,(p->'legs'->1->>'start')::time)<((entry->>'day')::date,(entry->>'end')::time) then
    raise exception 'La entrega requiere un horario posterior al retiro';end if;
   target:=gen_random_uuid();
   insert into nuvora_private.pickup_custody(leg,shop,seat,customer,origin,mode,booked_by,offer,legs)
    values(target,s,b,client_id,'request',mode,actor_id,offer-'confirmation',p->'legs');
   perform nuvora_private.custody_insert(s,b,target,target,null,'pickup',entry);
   if mode='both' then
    -- Validate the proposed second leg without inventing a processing order.
    if coalesce(length(trim(p->'legs'->1->>'address')),0) not between 5 and 300
      or (p->'legs'->1->>'end')::time<=(p->'legs'->1->>'start')::time
      or not coalesce(nuvora_private.courier_ok(s,b,(p->'legs'->1->>'courier')::uuid),false) then
      raise exception 'Revisa la entrega prevista, su horario y su asignación';end if;
   end if;
 else
   select * into visit from public.deliveries d where (d.laundry_id,d.branch_id,d.id)=(s,b,target);
   if not found then raise insufficient_privilege;end if;
   if visit.order_id is not null then perform from public.orders o where o.id=visit.order_id for update;end if;
   select * into visit from public.deliveries d where (d.laundry_id,d.branch_id,d.id)=(s,b,target) for update;
   if not found or visit.status<>'delivered' or visit.cancelled_at is not null or visit.direction<>'pickup'
     or visit.revision is distinct from (p->>'visit_revision')::integer then raise exception 'Visita fuera de revisión';end if;
   select * into booking from nuvora_private.pickup_custody k where (k.shop,k.seat,k.leg)=(s,b,target) for update;
   if not found or booking.driver is null or actor_id=booking.driver or booking.driver<>visit.courier_id
     or booking.revision is distinct from (p->>'revision')::integer then raise exception using errcode='P4092',message='Custodia modificada o no autorizada';end if;
   if op='receive' then
     if booking.arrived is not null or booking.cleared is not null or booking.issue is not null or pieces is null or pieces not between 0 and 1000
       or (problem is not null and problem not in ('Faltante','Adicional','Etiqueta incorrecta','Daño','Parcial','Otra sucursal','Rechazo')) then raise invalid_parameter_value;end if;
     if pieces<>booking.bags and problem is null then problem:=case when pieces<booking.bags then 'Faltante' else 'Adicional' end;end if;
     if problem is not null and coalesce(length(why),0)<5 then raise exception 'Explica la incidencia antes de guardar';end if;
     if problem in ('Otra sucursal','Rechazo') then
       if pieces<>0 then raise exception 'No se puede aceptar custodia durante un rechazo';end if;
       label:='Sin traspaso · '||problem;
     else
       if pieces=0 then raise exception 'Indica los bultos recibidos o registra un rechazo';end if;
       label:=case when problem is null then 'Recepción verificada' else 'Recepción observada · '||problem end;
     end if;
     update nuvora_private.pickup_custody set revision=revision+1,issue=problem,
       counted=pieces,receiver=case when pieces>0 then actor_id end,arrived=case when pieces>0 then clock_timestamp() end where leg=target;
   elsif op='resolve' then
     if booking.issue is null or booking.cleared is not null or staff not in ('owner','manager') or coalesce(length(why),0)<8 then raise insufficient_privilege; end if;
     if booking.arrived is null then
       if pieces is null or pieces not between 1 and 1000 then raise exception 'Confirma los bultos recibidos en esta sucursal';end if;
       update nuvora_private.pickup_custody set counted=pieces,arrived=clock_timestamp(),receiver=actor_id where leg=target;
     elsif pieces is not null then raise exception 'El conteo original se conserva';end if;
     label:='Resolución administrativa · '||booking.issue;
     update nuvora_private.pickup_custody set revision=revision+1,cleared=clock_timestamp(),closed_by=actor_id where leg=target;
   else
     if booking.ticket is not null or booking.origin<>'request' or booking.arrived is null or (booking.issue is not null and booking.cleared is null)
       or client_id is distinct from booking.customer or visit.order_id is not null then raise exception 'Verifica recepción, cliente y orden';end if;
     key_order:=gen_random_uuid();
     proof:=public.receive_order(s,b,key_order,booking.customer,(p->>'due')::timestamptz,p->>'priority',p->>'notes',p->'lines',null,null,null);
     select * into linked from public.orders o where o.id=proof and o.laundry_id=s and o.branch_id=b and o.customer_id=booking.customer and o.status='received' for update;
     if not found then raise insufficient_privilege;end if;
     update nuvora_private.pickup_custody set revision=revision+1,ticket=proof where leg=target;
     update public.deliveries set order_id=proof where id=target and order_id is null;
     if not found then raise serialization_failure;end if;
     if booking.mode='both' then
       second_leg:=coalesce(p->'return_leg',booking.legs->1);
       if (second_leg->>'day')::date<(booking.offer->>'start')::date or (second_leg->>'day')::date>(booking.offer->>'end')::date
         then raise exception 'La entrega está fuera del contrato. Solicita revisión de administración';end if;
       perform nuvora_private.custody_insert(s,b,visit.run_id,gen_random_uuid(),proof,'dropoff',second_leg);
     end if;
     offer:=booking.offer;
     if (offer->>'configured')::boolean then
       insert into nuvora_private.delivery_charges(run_id,laundry_id,branch_id,order_id,rate_id,zone_id,mode,service_id,description,unit,amount,snapshot,actor)
        values(visit.run_id,s,b,proof,(offer->>'rate')::uuid,(offer->>'zone')::uuid,booking.mode,(offer->>'service')::uuid,
         concat('Delivery · ',case booking.mode when 'both' then 'Retiro y entrega' else 'Retiro' end,' · ',offer->>'name'),
         offer->>'unit',(offer->>'amount')::numeric,offer,actor_id);
     end if;
     label:='Orden registrada · '||linked.order_number;why:=null;
   end if;
   insert into nuvora_private.custody_log(leg,actor,operation,note,original,checked) values(target,actor_id,label,why,booking.bags,coalesce(booking.counted,pieces));
 end if;
 update nuvora_private.custody_commands c set leg=target where (c.shop,c.actor,c.token)=(s,actor_id,nonce);
 return coalesce(proof,target);
end $$;

create function public.custody_read(s uuid,b uuid,kind text,pattern text default '',skip_count integer default 0)
returns jsonb language sql security invoker set search_path='' as $$ select nuvora_private.custody_read(s,b,kind,pattern,skip_count) $$;
create function public.custody_write(s uuid,b uuid,nonce uuid,op text,p jsonb)
returns uuid language sql security invoker set search_path='' as $$ select nuvora_private.custody_write(s,b,nonce,op,p) $$;
revoke execute on function nuvora_private.custody_visit(),nuvora_private.custody_order_gate(),nuvora_private.custody_lock(uuid,uuid),
 nuvora_private.custody_insert(uuid,uuid,uuid,uuid,uuid,text,jsonb) from public,authenticated,anon,service_role;
revoke all on function public.confirm_packages(uuid,uuid,uuid,integer,uuid,text,integer),nuvora_private.confirm_packages(uuid,uuid,uuid,integer,uuid,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.confirm_packages(uuid,uuid,uuid,integer,uuid,text,integer),nuvora_private.confirm_packages(uuid,uuid,uuid,integer,uuid,text,integer) to authenticated;
revoke all on function public.custody_read(uuid,uuid,text,text,integer),nuvora_private.custody_read(uuid,uuid,text,text,integer) from public,anon,authenticated,service_role;
grant execute on function public.custody_read(uuid,uuid,text,text,integer),nuvora_private.custody_read(uuid,uuid,text,text,integer) to authenticated;
revoke all on function public.custody_write(uuid,uuid,uuid,text,jsonb),nuvora_private.custody_write(uuid,uuid,uuid,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.custody_write(uuid,uuid,uuid,text,jsonb),nuvora_private.custody_write(uuid,uuid,uuid,text,jsonb) to authenticated;

-- Allow exactly the verified, one-way assignment to the order created by receipt.
CREATE OR REPLACE FUNCTION nuvora_private.check_delivery()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if (select auth.uid()) is null then raise exception 'Sesión requerida'; end if;
  if tg_op='UPDATE' and (old.laundry_id,old.order_id,old.branch_id) is distinct from
    (new.laundry_id,new.order_id,new.branch_id) and not (
      old.order_id is null and old.id=old.pickup_request and new.order_id is not null and old.direction='pickup'
      and old.status='delivered' and public.my_role(old.laundry_id) in ('owner','manager')
      and (new.laundry_id,new.branch_id,new.id)=(old.laundry_id,old.branch_id,old.id)
      and exists(select from nuvora_private.pickup_custody k join public.orders o on o.id=k.ticket
        where (k.shop,k.seat,k.leg,k.ticket,k.customer)=(new.laundry_id,new.branch_id,new.id,new.order_id,o.customer_id)
        and k.origin='request' and k.arrived is not null and (k.issue is null or k.cleared is not null))
    ) then
    raise insufficient_privilege using message='La orden y la sucursal del reparto son permanentes';
  end if;
  if new.courier_id is not null and (tg_op='INSERT' or new.courier_id is distinct from old.courier_id
      or new.scheduled_at is distinct from old.scheduled_at
      or (new.status='scheduled' and old.status='failed')) then
    perform 1 from auth.users where id=new.courier_id for share;
    perform 1 from public.memberships
      where (laundry_id,user_id)=(new.laundry_id,new.courier_id) and active and role='courier' for share;
    if not found or not nuvora_private.account_ready(new.courier_id) then
      raise insufficient_privilege using message='Repartidor inválido';
    end if;
    perform 1 from public.branches
      where (laundry_id,id)=(new.laundry_id,new.branch_id) and active for share;
    if not found then raise insufficient_privilege using message='Sucursal no autorizada'; end if;
    perform 1 from public.membership_branches
      where (laundry_id,branch_id,user_id)=(new.laundry_id,new.branch_id,new.courier_id) for share;
    if not found then raise insufficient_privilege using message='Repartidor sin acceso a esta sucursal'; end if;
  end if;
  if tg_op='UPDATE' then
    if public.my_role(new.laundry_id)='courier' and
      (new.scheduled_at is distinct from old.scheduled_at or new.courier_id is distinct from old.courier_id)
    then raise exception 'Solo el personal de operaciones puede reprogramar'; end if;
    if new.status <> old.status and not (
      (new.cancelled_at is not null and old.status in ('scheduled','failed') and new.status='failed' and public.my_role(new.laundry_id) in ('owner','manager')) or
      (old.status='scheduled' and new.status='in_transit') or
      (old.status='in_transit' and new.status in ('delivered','failed')) or
      (old.status='failed' and new.status='scheduled' and public.my_role(new.laundry_id)<>'courier')
    ) then raise exception 'Cambio de estado inválido'; end if;
  end if;
  return new;
end $function$
