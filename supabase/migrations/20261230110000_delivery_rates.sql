-- Independent commercial coverage, not a second ledger. Distances and dates are half open.
create table nuvora_private.delivery_zones(
 id uuid primary key default gen_random_uuid(),
 laundry_id uuid not null, branch_id uuid not null,
 code text not null check (code ~ '^[A-Z0-9][A-Z0-9_-]{0,19}$'),
 name text not null check(length(btrim(name)) between 2 and 90),
 description text not null check(length(description)<=300),
 sectors text not null check(length(btrim(sectors)) between 2 and 500),
 km_from numeric(8,2),km_to numeric(8,2),priority int not null check(priority between 0 and 999),
 active boolean not null, revision int not null default 0,
 created_at timestamptz not null default clock_timestamp(),
 check((km_from is null and km_to is null) or
   (km_from is not null and km_to is not null and km_from>=0 and km_from<km_to and km_to<10000)),
 unique(laundry_id,branch_id,code), unique(laundry_id,branch_id,id),
 foreign key(branch_id) references public.branches(id)
);
create table nuvora_private.delivery_rates(
 id uuid primary key default gen_random_uuid(),
 laundry_id uuid not null,branch_id uuid not null,zone_id uuid not null,
 mode text not null check(mode in ('pickup','dropoff','both')),
 service_id uuid not null references public.services(id),
 amount numeric(16,2) not null check(amount>=0 and amount<1000000000000),
 free_reason text check(length(free_reason) between 4 and 240),
 start_day date not null,end_day date,
 active boolean not null default true,revision int not null default 0,
 created_at timestamptz not null default clock_timestamp(),
 check(amount>0 or free_reason is not null),
 check(end_day is null or end_day>=start_day),
 foreign key(laundry_id,branch_id,zone_id) references nuvora_private.delivery_zones(laundry_id,branch_id,id),
 unique(laundry_id,branch_id,id)
);
create index delivery_rate_calendar on nuvora_private.delivery_rates(laundry_id,branch_id,zone_id,mode,start_day desc) where active;
create table nuvora_private.delivery_price_history(
 seq bigint generated always as identity primary key,laundry_id uuid not null,branch_id uuid not null,
 subject uuid not null,actor uuid not null,operation text not null,before_data jsonb,after_data jsonb not null,
 happened timestamptz not null default clock_timestamp()
);
create index delivery_price_activity on nuvora_private.delivery_price_history(laundry_id,branch_id,seq desc);
create table nuvora_private.delivery_charges(
 run_id uuid primary key,laundry_id uuid not null,branch_id uuid not null,order_id uuid not null references public.orders(id),
 rate_id uuid not null,zone_id uuid not null,mode text not null,
 service_id uuid not null references public.services(id),description text not null,unit text not null,
 amount numeric(16,2) not null check(amount>=0 and amount<1000000000000),
 snapshot jsonb not null,actor uuid not null,created_at timestamptz not null default clock_timestamp(),
 revoked_at timestamptz,revoked_by uuid,
 foreign key(laundry_id,branch_id,rate_id) references nuvora_private.delivery_rates(laundry_id,branch_id,id),
 foreign key(laundry_id,branch_id,zone_id) references nuvora_private.delivery_zones(laundry_id,branch_id,id)
);
create index delivery_charge_ticket on nuvora_private.delivery_charges(order_id,created_at,run_id) where revoked_at is null;
create table nuvora_private.delivery_cost_links(
 expense_id uuid primary key references public.expenses(id),laundry_id uuid not null,branch_id uuid not null,
 actor uuid not null,happened timestamptz not null default clock_timestamp()
);
create index delivery_cost_seat on nuvora_private.delivery_cost_links(laundry_id,branch_id);
do $$
declare relation regclass;
begin
 foreach relation in array array['nuvora_private.delivery_zones'::regclass,'nuvora_private.delivery_rates'::regclass,
   'nuvora_private.delivery_price_history'::regclass,'nuvora_private.delivery_charges'::regclass,'nuvora_private.delivery_cost_links'::regclass] loop
   execute format('alter table %s enable row level security',relation);
   execute format('revoke all on %s from public,anon,authenticated,service_role',relation);
 end loop;
end $$;

create function nuvora_private.delivery_rate_actor(shop uuid,branch uuid,maintenance boolean default false)
returns public.staff_role language plpgsql security definer set search_path='' as $$
declare staff public.staff_role:=public.my_role(shop); actor uuid:=auth.uid();
begin
 if actor is null or staff is null or staff not in ('owner','manager') or not coalesce(nuvora_private.account_ready(actor),false)
   or not coalesce(nuvora_private.branch_access(shop,branch),false) then raise insufficient_privilege;end if;
 if maintenance then
   if staff<>'owner' then raise insufficient_privilege;end if;
   perform nuvora_private.require_admin_mfa();
   perform 1 from public.memberships where laundry_id=shop and user_id=actor and active and role=staff for share;
   if not found then raise insufficient_privilege;end if;
 end if;
 perform 1 from public.branches b where (b.laundry_id,b.id)=(shop,branch) and b.active for share;
 if not found then raise insufficient_privilege;end if;
 return staff;
end $$;

-- Serialize configuration changes with the last confirmation in the same branch.
create function nuvora_private.delivery_definition(shop uuid,branch uuid,op text,p jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
 k uuid:=(p->>'id')::uuid;old_data jsonb;new_data jsonb;low numeric;high numeric;enabled boolean;
 z uuid;svc uuid;starts date;ends date;value numeric;modality text;rule text;key_code text;
begin
 perform nuvora_private.delivery_rate_actor(shop,branch,true);
 perform pg_advisory_xact_lock(hashtextextended('dv22:'||branch,0));
 enabled:=(p->>'active')::boolean;
 if enabled is null then raise invalid_parameter_value;end if;
 if op='zone' then
   key_code:=upper(trim(p->>'code'));
   low:=nullif(p->>'km_from','')::numeric;high:=nullif(p->>'km_to','')::numeric;
   if low<>round(low,2) or high<>round(high,2) then raise exception 'Usa dos decimales para la distancia';end if;
   if enabled and low is not null and exists(select from nuvora_private.delivery_zones a
      where a.branch_id=branch and a.active and a.id is distinct from k and a.km_from<high and a.km_to>low)
    then raise exception 'Distancia compartida con otra zona';end if;
   if k is null then
     insert into nuvora_private.delivery_zones(laundry_id,branch_id,code,name,description,sectors,km_from,km_to,priority,active)
     values(shop,branch,key_code,trim(p->>'name'),trim(coalesce(p->>'description','')),trim(p->>'sectors'),low,high,(p->>'priority')::int,enabled)
     returning id,to_jsonb(delivery_zones) into k,new_data;
   else
     select to_jsonb(a) into strict old_data from nuvora_private.delivery_zones a where (a.laundry_id,a.branch_id,a.id)=(shop,branch,k) for update;
     update nuvora_private.delivery_zones a set name=trim(p->>'name'),code=key_code,sectors=trim(p->>'sectors'),
      description=trim(coalesce(p->>'description','')),km_from=low,km_to=high,priority=(p->>'priority')::int,
      active=enabled,revision=revision+1 where id=k and revision=(p->>'revision')::integer returning to_jsonb(a) into new_data;
   end if;
 elsif op='rate' then
   starts:=(p->>'start')::date;ends:=nullif(p->>'end','')::date;
   modality:=p->>'mode';z:=(p->>'zone')::uuid;svc:=(p->>'service')::uuid;
   if coalesce(p->>'amount','')!~ '^[0-9]{1,12}([.][0-9]{1,2})?$' or
     not coalesce((p->>'authorized')::boolean,false) then raise exception 'Autoriza la tarifa y el concepto comercial';end if;
   value:=(p->>'amount')::numeric;
   rule:=nullif(trim(p->>'reason'),'');
   if value=0 and coalesce(length(rule),0)<4 then raise exception 'Justifica la tarifa gratuita';end if;
   if starts is null or not isfinite(starts) or not coalesce(isfinite(ends),true) or starts>ends then raise invalid_datetime_format;end if;
   if not exists(select from nuvora_private.delivery_zones a where a.id=z and a.branch_id=branch and a.laundry_id=shop and a.active) then raise exception 'Zona no disponible';end if;
   if not exists(select 1 from public.services s where s.id=svc and s.laundry_id=shop and s.active and
     (s.available_everywhere or exists(select from public.catalog_service_branches x where x.laundry_id=shop and x.service_id=svc and x.branch_id=branch))) then raise exception 'Servicio no disponible';end if;
   if enabled and exists(select from nuvora_private.delivery_rates t where t.zone_id=z and t.mode=modality and t.active and t.id is distinct from k
     and daterange(t.start_day,t.end_day,'[]')&&daterange(starts,ends,'[]')) then raise exception 'Ya existe una tarifa para esas fechas';end if;
   if k is null then
     insert into nuvora_private.delivery_rates(laundry_id,branch_id,zone_id,mode,service_id,amount,free_reason,start_day,end_day,active)
      values(shop,branch,z,modality,svc,value,rule,starts,ends,enabled) returning id,to_jsonb(delivery_rates) into k,new_data;
   else
     select to_jsonb(t) into strict old_data from nuvora_private.delivery_rates t where (t.laundry_id,t.branch_id,t.id)=(shop,branch,k) for update;
     update nuvora_private.delivery_rates t set active=enabled,amount=value,free_reason=rule,start_day=starts,end_day=ends,service_id=svc,revision=revision+1
     where id=k and zone_id=z and mode=modality and revision=(p->>'revision')::int returning to_jsonb(t) into new_data;
   end if;
 elsif op='link_cost' then
   if not exists(select from public.expenses e where (e.laundry_id,e.branch_id,e.id)=(shop,branch,k) and not e.historical and e.currency='DOP' and e.state not in ('cancelled','voided','rejected') for share) then raise insufficient_privilege;end if;
   if enabled then
    insert into nuvora_private.delivery_cost_links(expense_id,laundry_id,branch_id,actor) values(k,shop,branch,auth.uid()) on conflict do nothing;
   else
    delete from nuvora_private.delivery_cost_links where expense_id=k and branch_id=branch and laundry_id=shop;
   end if;
   if not found then return k;end if;
   new_data:=jsonb_build_object('id',k,'linked',enabled);
   old_data:=jsonb_build_object('id',k,'linked',not enabled);
 else raise invalid_parameter_value;end if;
 if new_data is null then raise exception using errcode='P4092',message='Configuración modificada';end if;
 insert into nuvora_private.delivery_price_history(laundry_id,branch_id,actor,subject,operation,before_data,after_data)
 values(shop,branch,auth.uid(),k,op,old_data,new_data);
 return k;
end $$;

create function nuvora_private.delivery_offer(shop uuid,branch uuid,p jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 z nuvora_private.delivery_zones;r nuvora_private.delivery_rates;s public.services;
 d date:=(p->'legs'->0->>'day')::date; offer jsonb;
begin
 if not exists(select from nuvora_private.delivery_rates t where t.laundry_id=shop and t.branch_id=branch) then
   -- Unconfigured branches remain operational. They do not receive a fictional free rate.
   return jsonb_build_object('configured',false);
 end if;
 if not exists(select from public.orders o where (o.laundry_id,o.branch_id,o.id,o.customer_id)=(shop,branch,(p->>'order')::uuid,(p->>'customer')::uuid) and o.status not in ('cancelled','completed') and o.paid_at is null) then raise insufficient_privilege; end if;
 select * into z from nuvora_private.delivery_zones t where t.laundry_id=shop and t.branch_id=branch and t.id=(p->>'zone')::uuid and t.active;
 if not found then raise exception 'Elige una zona activa de esta sucursal';end if;
 select * into r from nuvora_private.delivery_rates t where t.laundry_id=shop and t.branch_id=branch and t.zone_id=z.id
  and t.mode=p->>'mode' and t.active and t.start_day<=d and (t.end_day is null or t.end_day>=d);
 if not found then raise exception 'Sin tarifa vigente para esa fecha y modalidad';end if;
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

create function nuvora_private.delivery_unlocked(target uuid)
returns void language plpgsql set search_path='' as $$
begin
 if exists(select from public.invoices i where i.order_id=target and i.status in ('draft','issued'))
    or exists(select from public.orders o where o.id=target and o.paid_at is not null) then
   raise exception using errcode='P4094',message='Descarta el borrador o tramita la corrección en Facturación';end if;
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
 select * into ticket from public.orders o where (o.laundry_id,o.branch_id,o.id)=(shop,branch,target) for update;
 if not found then raise insufficient_privilege;end if;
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
   if not found or leg.cancelled_at is not null or leg.status='delivered' or leg.revision is distinct from (params->>'revision')::integer
      or leg.status::text is distinct from params->>'status' then raise exception using errcode='P4092',message='Delivery modificado';end if;
   if staff='courier' and leg.courier_id is distinct from me then raise insufficient_privilege; end if;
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
       if exists(select 1 from public.deliveries y where y.run_id=leg.run_id and y.status='delivered') then
         raise exception using errcode='P4096',message='Retiro ya efectuado: requiere una decisión comercial.';end if;
       perform nuvora_private.delivery_unlocked(target);
       update nuvora_private.delivery_charges set revoked_at=clock_timestamp(),revoked_by=me where run_id=charge.run_id;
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
       if charge.run_id is not null and not exists(select from nuvora_private.delivery_rates r join nuvora_private.delivery_zones z on z.id=r.zone_id where r.id=charge.rate_id and r.active and z.active
          and (entry->>'day')::date>=r.start_day and (r.end_day is null or r.end_day>=(entry->>'day')::date)
          and r.revision=(charge.snapshot->>'revision')::integer and z.revision=(charge.snapshot->>'zone_revision')::integer)
         then raise exception using errcode='P4095',message='Nueva fecha fuera de la tarifa confirmada';end if;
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


-- Reassigning a failed visit is an assignment, not another failure.

create or replace function nuvora_private.delivery_view(shop uuid,branch uuid,purpose text,filters jsonb,page_start int)
returns jsonb language plpgsql stable security definer set search_path='' set plan_cache_mode='force_custom_plan' set jit=off as $$
declare
 staff public.staff_role:=public.my_role(shop);
 scope_ids uuid[]; response jsonb; needle text:=trim(coalesce(filters->>'q','')); digits text:=regexp_replace(needle,'[^0-9]','','g');
 operator_id uuid:=nullif(filters->>'driver','')::uuid;
 mode text:=coalesce(filters->>'mode',''); phase text:=coalesce(filters->>'phase','');
 d1 timestamptz:=nullif(filters->>'from','')::date::timestamp at time zone 'America/Santo_Domingo';
 d2 timestamptz:=(nullif(filters->>'to','')::date+1)::timestamp at time zone 'America/Santo_Domingo';
 stamp timestamptz:=statement_timestamp();
begin
 if staff is null or staff not in ('owner','manager') then raise insufficient_privilege;end if;
 select array_agg(b.id) into scope_ids from public.branches b where b.laundry_id=shop and (branch is null or b.id=branch)
   and nuvora_private.branch_access(shop,b.id);
 if scope_ids is null then raise insufficient_privilege;end if;
 if page_start is null or page_start<0 or length(needle)>120 or d1>=d2 or jsonb_typeof(filters) is distinct from 'object' then raise invalid_parameter_value;end if;
 if lower(needle) like 'dl-%' and length(needle)>3 then needle:=substr(needle,4);end if;
 if purpose='drivers' then
   if branch is null then raise insufficient_privilege;end if;
   select coalesce(jsonb_agg(jsonb_build_object('id',m.user_id,'name',m.staff_name,'load',m.load) order by m.staff_name,m.user_id),'[]') into response from (
    select a.user_id,a.staff_name,(select count(*) from public.deliveries d where d.laundry_id=shop and d.courier_id=a.user_id
       and d.branch_id=branch and d.cancelled_at is null and d.status in ('scheduled','in_transit')) load
      from public.memberships a where a.laundry_id=shop and a.role='courier' and a.active
        and nuvora_private.courier_ok(shop,branch,a.user_id)
        and strpos(lower(a.staff_name),lower(needle))>0 order by a.staff_name,a.user_id offset page_start limit 21) m;
   return response;
 elsif purpose='orders' then
   if branch is null or mode not in ('pickup','dropoff','both') then raise invalid_parameter_value;end if;
   select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc,x.id),'[]') into response from (
     select o.id,o.order_number,o.status,o.created_at,c.name,c.id customer,c.address,c.district,c.location_hint,c.phone,c.contact_phone
     from public.orders o join public.customers c on c.id=o.customer_id and c.laundry_id=o.laundry_id
     where o.laundry_id=shop and o.branch_id=branch and not c.archived and o.status not in ('completed','cancelled')
      and (mode='dropoff' or o.status='received')
      and not exists(select from public.deliveries r where r.laundry_id=shop and r.order_id=o.id and r.cancelled_at is null
          and (r.direction='dropoff' or r.status<>'delivered' or mode<>'dropoff'))
      and (needle='' or strpos(lower(o.order_number),lower(needle))>0 or strpos(lower(c.name),lower(needle))>0
       or o.id in (select k.order_id from nuvora_private.intake_marks k where k.position is not null and k.code=needle)
       or (length(digits)>=4 and strpos(regexp_replace(c.phone,'[^0-9]','','g'),digits)>0))
     order by o.created_at desc,o.id offset page_start limit 21) x;
   return response;
 elsif purpose='detail' then
   select jsonb_build_object(
     'ticket',jsonb_build_object('id',o.id,'order_number',o.order_number,'status',o.status,'created_at',o.created_at,
      'due_at',o.due_at,'priority',o.priority,'notes',o.notes,'branch_id',o.branch_id,'branchName',b.name,
      'reference',(select code from nuvora_private.intake_marks where order_id=o.id and position=0),
      'order_items',coalesce((select jsonb_agg(jsonb_build_object('position',i.position,'service_name',i.service_name,'article',i.article,
       'unit',i.unit,'quantity',i.quantity,'intake',m.details,'receipt_code',m.code) order by i.position)
       from public.order_items i left join nuvora_private.intake_marks m on (m.order_id,m.position)=(i.order_id,i.position)
       where i.order_id=o.id and i.laundry_id=shop),'[]'),
      'steps',coalesce((select jsonb_agg(jsonb_build_object('action',s.action,'state',s.state,'previous',s.previous_state,
         'responsible',s.responsible,'at',s.moment) order by s.seq) from nuvora_private.order_steps s where s.order_id=o.id),'[]')),
     'total',(select count(*) from nuvora_private.delivery_events e where e.leg=d.id),
     'events',coalesce((select jsonb_agg(to_jsonb(t) order by t.seq desc) from
       (select seq,happened,responsible,operation,before_state,after_state,before_name,after_name,reason,old_start,new_start,old_end,new_end
        from nuvora_private.delivery_events where leg=d.id order by seq desc offset page_start limit 20) t),'[]'))
     into response from public.deliveries d join public.orders o on (o.laundry_id,o.branch_id,o.id)=(d.laundry_id,d.branch_id,d.order_id)
       join public.branches b on b.id=o.branch_id
     where d.laundry_id=shop and d.branch_id=any(scope_ids) and d.id=(filters->>'id')::uuid;
   if response is null then raise insufficient_privilege;end if;
   return response;
 elsif purpose<>'board' or purpose is null then raise invalid_parameter_value;end if;
 with base as not materialized (
   select d.id,d.order_id,d.branch_id,d.scheduled_at,d.courier_id,d.status,d.direction,
       case when sibling.id is not null then 'both' else d.direction end modality,
       d.cancelled_at is not null cancelled,coalesce(d.run_id,d.id) service,d.run_id,
       coalesce(d.window_end,d.scheduled_at)<stamp and d.status in ('scheduled','in_transit') and d.cancelled_at is null late,
       case when d.cancelled_at is not null then 'cancelled' when d.status='delivered' then 'done'
         when d.status='failed' then 'failed' when o.status in ('cancelled','completed') then 'blocked'
         when d.direction='pickup' then case when o.status<>'received' then 'blocked' when d.status='scheduled' then 'pending' else 'collecting' end
         when d.status='in_transit' then 'distributing' when o.status='ready' then 'ready' else 'processing' end stage
   from public.deliveries d join public.orders o on (o.laundry_id,o.id,o.branch_id)=(d.laundry_id,d.order_id,d.branch_id)
    left join public.deliveries sibling on d.run_id=sibling.run_id and sibling.direction<>d.direction
     and (sibling.laundry_id,sibling.branch_id,sibling.order_id)=(d.laundry_id,d.branch_id,d.order_id)
    where d.laundry_id=shop and d.branch_id=any(scope_ids)
      and (sibling.id is null or (d.direction='pickup' and d.status<>'delivered')
        or (d.direction='dropoff' and sibling.status='delivered'))

     and (needle='' or strpos(lower(o.order_number),lower(needle))>0 or strpos(d.id::text,lower(needle))>0 or strpos(sibling.id::text,lower(needle))>0
       or strpos(coalesce(d.run_id,d.id)::text,lower(needle))>0 or exists(select from public.customers c where c.id=o.customer_id and c.laundry_id=shop and (strpos(lower(c.name),lower(needle))>0 or (length(digits)>=4 and strpos(regexp_replace(c.phone,'[^0-9]','','g'),digits)>0)))
       or o.id in (select k.order_id from nuvora_private.intake_marks k where k.code=needle and k.position is not null)
       or (length(digits)>=4 and (strpos(regexp_replace(d.phone,'[^0-9]','','g'),digits)>0)))
 ), scoped as materialized (
    select t.* from base t
    where (d1 is null or t.scheduled_at>=d1) and (d2 is null or t.scheduled_at<d2)
      and (operator_id is null or t.courier_id=operator_id) and (not coalesce((filters->>'late')::boolean,false) or t.late)
      and (not coalesce((filters->>'empty')::boolean,false) or (t.courier_id is null and t.stage not in ('done','cancelled')))
      and (mode='' or mode=t.modality)
 ), selected as materialized (select * from scoped where phase='' or stage=phase or
    phase='active' and stage not in ('done','cancelled','failed','blocked') or phase='route' and status='in_transit' or
    phase='open' and status='scheduled' and not cancelled
 ), page as materialized (select * from selected order by scheduled_at,id limit 16 offset page_start),
 cards as (select v.scheduled_at,v.id,jsonb_build_object('id',v.service,'branch',b.name,'branch_id',v.branch_id,'main',v.id,
    'zone',fare.snapshot->>'name','amount',fare.snapshot->'final',
    'stage',v.stage,'late',v.late,'mode',v.modality,'person',c.name,'order_number',o.order_number,'order_id',o.id,'workflow',o.status,
    'legs',(select jsonb_agg(jsonb_build_object('id',r.id,'direction',r.direction,'contact',r.contact_name,'phone',r.phone,
       'address',r.address,'landmark',r.landmark,'instructions',r.instructions,'scheduled_at',r.scheduled_at,'window_end',r.window_end,
       'status',r.status,'cancelled',r.cancelled_at is not null,'completed_at',r.completed_at,'completed_by_name',r.completed_by_name,
       'revision',r.revision,'courier',r.courier_id,'driver',m.staff_name,'enabled',nuvora_private.courier_ok(shop,r.branch_id,r.courier_id))
       order by r.direction desc) from public.deliveries r left join public.memberships m on m.laundry_id=shop and r.courier_id=m.user_id
       where r.order_id=o.id and r.laundry_id=shop and r.branch_id=v.branch_id and (r.id=v.id or r.run_id=v.run_id)))
     card from page v left join lateral (select f.snapshot from nuvora_private.delivery_charges f where f.run_id=v.run_id and f.laundry_id=shop and f.branch_id=v.branch_id and f.order_id=v.order_id limit 1) fare on true
     join public.orders o on o.id=v.order_id join public.branches b on b.id=v.branch_id join public.customers c on c.id=o.customer_id)
 select jsonb_build_object('count',(select count(*) from selected),'metrics',(select jsonb_build_object('total',count(*),
   'active',count(*) filter(where stage not in ('done','cancelled','failed','blocked')),
   'route',count(*) filter(where status='in_transit'),'open',count(*) filter(where status='scheduled' and not cancelled),
   'done',count(*) filter(where stage='done'),'unassigned',count(*) filter(where courier_id is null and stage not in ('done','cancelled')),
   'late',count(*) filter(where late)) from scoped),
   'counts',(select jsonb_object_agg(stage,amount) from (select stage,count(*) amount from scoped group by stage) t),
   'rows',coalesce((select jsonb_agg(card order by scheduled_at,id) from cards),'[]')) into response;
 return response;
end $$;


-- No updates to existing items. Previously issued receipts remain intact.
alter table public.invoice_items add column delivery_run_id uuid references nuvora_private.delivery_charges(run_id);
create unique index delivery_line_per_document on public.invoice_items(invoice_id,delivery_run_id) where delivery_run_id is not null;
create index delivery_charge_invoices on public.invoice_items(delivery_run_id,invoice_id) where delivery_run_id is not null;
CREATE OR REPLACE FUNCTION nuvora_private.prepare_invoice(shop uuid, order_key uuid, expected_revision integer, condition text, due date)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $b$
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
 -- Same draft and same accounting pipeline. One service run is one additional item.
 insert into public.invoice_items(invoice_id,laundry_id,order_id,position,service_id,description_snapshot,
    unit_snapshot,quantity,unit_price,gross_amount,discount_amount,taxable_amount,tax_amount,total,delivery_run_id)
 select iid,shop,o.id,(select max(position) from public.invoice_items where invoice_id=iid)+
    row_number() over(order by h.created_at,h.run_id),h.service_id,h.description,h.unit,1,h.amount,h.amount,0,0,0,h.amount,h.run_id
 from nuvora_private.delivery_charges h where h.order_id=o.id and h.laundry_id=shop and h.branch_id=o.branch_id and h.revoked_at is null;
 select sum(total) into total_due from public.invoice_items where invoice_id=iid;
 update public.invoices set subtotal=total_due,total=total_due where id=iid;
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,iid,'invoice_drafted',actor);
 return iid;
end $b$;


-- Issued amounts are read from the invoice, never rebuilt from today's tariff.
-- No cash attribution for a partial settlement on a multi-line invoice.
create function nuvora_private.delivery_financial(shop uuid,branch uuid,runs uuid[])
returns jsonb language sql stable security definer set search_path='' as $$
 with current_runs as materialized (
    select h.* from nuvora_private.delivery_charges h where h.run_id=any(runs)
       and h.laundry_id=shop and h.branch_id=branch
 ), docs as materialized (
    select h.run_id, i.id document, i.invoice_number number, i.status state,i.total invoice_total,
      l.id item,l.total billed,l.discount_amount discount,l.tax_amount tax
    from current_runs h join public.invoice_items l on l.delivery_run_id=h.run_id
     join public.invoices i on (i.id,i.laundry_id,i.branch_id,i.order_id)=(l.invoice_id,h.laundry_id,h.branch_id,h.order_id)
     where i.status in ('issued','draft','voided')
 ), adjustments as (
    select i.item,sum(a.total) amount from docs i join public.credit_note_items a on a.invoice_item_id=i.item and a.invoice_id=i.document
    group by i.item
 ), totals as (
    select d.*,coalesce(a.amount,0) credited,
      nuvora_private.billing_applied(d.document) paid,nuvora_private.invoice_credits(d.document) invoice_credit
    from docs d left join adjustments a on a.item=d.item
 ), latest as (
    select distinct on(run_id) * from totals order by run_id,case state when 'issued' then 0 when 'draft' then 1 else 2 end,number desc
 )
 select coalesce(jsonb_object_agg(h.run_id,jsonb_build_object(
 'zone',h.snapshot->>'name','code',h.snapshot->>'code','label',h.description,'mode',h.mode,
 'concept',h.snapshot->>'concept','unit',h.unit,'gross',h.amount,'programmed',h.snapshot->'final',
 'reason',h.snapshot->>'reason','start',h.snapshot->>'start','end',h.snapshot->>'end','day',h.snapshot->>'day',
 'state',case when h.revoked_at is not null then 'cancelled' else coalesce(i.state::text,'scheduled') end,
 'invoice',i.number,'invoice_id',i.document,
 'invoiced',case when i.state='issued' then i.billed end,'discount',case when i.state='issued' then i.discount end,
 'tax',case when i.state='issued' then i.tax end,'credit',case when i.state='issued' then i.credited end,
 'settled',case when i.state='issued' then case
   when i.paid=0 or i.billed=i.credited then 0
   when i.paid>=i.invoice_total-i.invoice_credit then i.billed-i.credited end end,
 'bill_paid',case when i.state='issued' then i.paid end,
 'bill_remaining',case when i.state='issued' then greatest(0,i.invoice_total-i.invoice_credit-i.paid) end,
 'bill_total',case when i.state='issued' then i.invoice_total end,
 'void',case when h.revoked_at is not null then h.amount else 0 end
 )), '{}'::jsonb) from current_runs h left join latest i using(run_id)
$$;


create function nuvora_private.delivery_commerce(shop uuid,branch uuid,purpose text,filters jsonb,page_start integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 staff public.staff_role; zone uuid:=nullif(filters->>'zone','')::uuid;
 wanted_mode text:=coalesce(filters->>'mode','');term text:=lower(trim(coalesce(filters->>'q','')));
 d1 date:=nullif(filters->>'from','')::date;d2 date:=nullif(filters->>'to','')::date;
 local_day date:=(clock_timestamp() at time zone 'America/Santo_Domingo')::date;
 active_only boolean:=(filters->>'active')::boolean;result jsonb;services jsonb; coverage jsonb;zones jsonb;stats jsonb;
begin
 staff:=nuvora_private.delivery_rate_actor(shop,branch);
 if page_start is null or page_start<0 or page_start>2000000 or length(term)>100 or jsonb_typeof(filters) is distinct from 'object'
    or d1>d2 or wanted_mode not in ('','both','pickup','dropoff') then raise invalid_parameter_value;end if;
 if purpose in ('zone','rate','link_cost') then
   return to_jsonb(nuvora_private.delivery_definition(shop,branch,purpose,filters));
 elsif purpose='quote' then
   return nuvora_private.delivery_offer(shop,branch,filters);
 elsif purpose='selectors' then
   return jsonb_build_object('configured',exists(select from nuvora_private.delivery_rates r where r.branch_id=branch and r.laundry_id=shop),
    'zones',coalesce((select jsonb_agg(jsonb_build_object('id',z.id,'name',z.name,'code',z.code,'sectors',z.sectors,
     'km_from',z.km_from,'km_to',z.km_to) order by z.priority,z.name,z.id) from
      (select * from nuvora_private.delivery_zones a where a.laundry_id=shop and a.branch_id=branch and a.active
        and (term='' or strpos(lower(a.code||' '||a.name||' '||a.sectors),term)>0) order by a.priority,a.name,a.id offset page_start limit 21) z),'[]'));
 elsif purpose='charges' then
   if jsonb_typeof(filters->'ids') is distinct from 'array' or jsonb_array_length(filters->'ids')>16 then raise invalid_parameter_value;end if;
   return nuvora_private.delivery_financial(shop,branch,array(select jsonb_array_elements_text(filters->'ids')::uuid));
 elsif purpose='services' then
   return coalesce((select jsonb_agg(to_jsonb(t)) from (select s.id,s.name,s.unit from public.services s
     where s.laundry_id=shop and s.active and (s.available_everywhere or exists(select from public.catalog_service_branches b
     where b.laundry_id=shop and b.branch_id=branch and b.service_id=s.id))
     and (term='' or strpos(lower(s.name),term)>0) order by s.name,s.id offset page_start limit 21) t),'[]');
 elsif purpose='changes' then
   if staff<>'owner' then raise insufficient_privilege;end if;
   return coalesce((select jsonb_agg(to_jsonb(e)) from (select h.seq,h.operation,h.happened,m.staff_name,h.before_data,h.after_data
     from nuvora_private.delivery_price_history h left join public.memberships m on m.laundry_id=h.laundry_id and m.user_id=h.actor
     where h.laundry_id=shop and h.branch_id=branch and (zone is null or h.subject=zone or h.after_data->>'zone_id'=zone::text)
     order by h.seq desc offset page_start limit 21) e),'[]');
 elsif purpose='coverage' then
   select coalesce(jsonb_agg(model order by priority,title,k),'[]') into coverage from (select * from (
    select z.priority,z.name title,z.id k,to_jsonb(z)||jsonb_build_object('rates',coalesce((select jsonb_agg(to_jsonb(r)||jsonb_build_object(
       'concept',s.name,'state',case when not r.active or not z.active then 'inactive' when r.start_day>local_day then 'future'
       when r.end_day<local_day then 'expired' else 'current' end) order by r.mode,r.start_day desc,r.id)
       from nuvora_private.delivery_rates r join public.services s on (s.laundry_id,s.id)=(r.laundry_id,r.service_id)
       where r.zone_id=z.id and r.branch_id=branch and (wanted_mode='' or r.mode=wanted_mode)
       and (d1 is null or r.end_day is null or r.end_day>=d1) and (d2 is null or r.start_day<=d2)
       and (active_only is null or r.active=active_only)
       and (filters->>'period' is null or filters->>'period'='' or filters->>'period'=case when not z.active or not r.active then 'inactive'
        when r.start_day>local_day then 'future' when r.end_day<local_day then 'expired' else 'current' end)
       ),'[]')) model
    from nuvora_private.delivery_zones z where z.branch_id=branch and z.laundry_id=shop and (active_only is null or z.active=active_only)
      and (term='' or strpos(lower(z.code||' '||z.name||' '||z.description||' '||z.sectors),term)>0)
     ) t where (wanted_mode='' and d1 is null and d2 is null and coalesce(filters->>'period','')='' or jsonb_array_length(t.model->'rates')>0)
     order by priority,title,k offset page_start limit 21) as one_page;
   return jsonb_build_object('items',coverage,'manage',staff='owner','day',local_day,
    'active',(select count(*) from nuvora_private.delivery_zones z where z.laundry_id=shop and z.branch_id=branch and z.active));
 elsif purpose='statement' then
   perform nuvora_private.billing_actor(shop,branch);
   -- Cohort by booking date in Santo Domingo. Payment balances belong to the whole document.
   with days as materialized (
    select h.run_id,h.created_at,h.amount,h.mode,h.revoked_at,h.snapshot,h.order_id,o.order_number
     from nuvora_private.delivery_charges h join public.orders o on (o.id,o.laundry_id,o.branch_id)=(h.order_id,shop,branch)
     where (h.laundry_id,h.branch_id)=(shop,branch)
       and (d1 is null or h.created_at>=d1::timestamp at time zone 'America/Santo_Domingo')
       and (d2 is null or h.created_at<(d2+1)::timestamp at time zone 'America/Santo_Domingo')
       and (zone is null or h.zone_id=zone) and (wanted_mode='' or h.mode=wanted_mode)
       and (term='' or strpos(lower(o.order_number||' '||(h.snapshot->>'code')||' '||(h.snapshot->>'name')),term)>0)
   ), page as (select * from days order by created_at desc,run_id offset page_start limit 20),
   ledger as materialized (
     select d.run_id,d.revoked_at,d.amount,d.snapshot->>'final' estimated,l.invoice_id,l.total,l.discount_amount,l.tax_amount
     from days d left join public.invoice_items l on l.delivery_run_id=d.run_id and l.invoice_id in (select i.id from public.invoices i
       where i.laundry_id=shop and i.branch_id=branch and i.order_id=d.order_id and i.status='issued')
   ), refunds as (
    select y.delivery_run_id,sum(c.total) amount from public.credit_note_items c join public.invoice_items y on y.id=c.invoice_item_id
      join ledger l on l.run_id=y.delivery_run_id and l.invoice_id=y.invoice_id group by y.delivery_run_id
   ), document_ids as (select distinct invoice_id from ledger where invoice_id is not null),
   payments as (
    select a.invoice_id,sum(a.amount-coalesce(reversed.amount,0)) paid
    from public.payment_allocations a join document_ids u using(invoice_id) join public.payments p on p.id=a.payment_id and p.status='confirmed'
    left join lateral (select sum(t.amount) amount from public.payment_allocation_reversals t where t.allocation_id=a.id) reversed on true group by a.invoice_id
   ), documents as materialized (
    select i.id,coalesce(p.paid,0) paid,i.total-nuvora_private.invoice_credits(i.id) due
    from document_ids u join public.invoices i on i.id=u.invoice_id left join payments p on p.invoice_id=i.id
   ), totals as (
    select count(*) count,coalesce(sum(l.estimated::numeric) filter(where l.revoked_at is null),0) programmed,
     coalesce(sum(l.total),0) invoiced,coalesce(sum(l.discount_amount),0) discount,
     coalesce(sum(l.tax_amount),0) tax,coalesce(sum(a.amount),0) credited,
     coalesce(sum(l.estimated::numeric) filter(where l.revoked_at is not null),0) cancelled,
     coalesce(sum(l.total-coalesce(a.amount,0)) filter(where i.paid=i.due),0) settled,
     coalesce(sum(l.total-coalesce(a.amount,0)) filter(where i.paid=0 and i.due>0),0) unpaid,
     coalesce(sum(l.total-coalesce(a.amount,0)) filter(where i.paid>0 and i.paid<i.due),0) partial
     from ledger l left join documents i on i.id=l.invoice_id left join refunds a on a.delivery_run_id=l.run_id
   )
   select jsonb_build_object('totals',(select to_jsonb(t) from totals t),
     'documents',(select jsonb_build_object('paid',coalesce(sum(paid),0),'balance',coalesce(sum(greatest(0,due-paid)),0),'count',count(*)) from documents),
     'rows',coalesce((select jsonb_agg(jsonb_build_object('id',p.run_id,'order',p.order_number,'mode',p.mode,'at',p.created_at,'name',p.snapshot->>'name')
         order by p.created_at desc,p.run_id) from page p),'[]'),
     'charges',nuvora_private.delivery_financial(shop,branch,array(select run_id from page))) into result;
   return result;
 elsif purpose='costs' then
   if staff<>'owner' then raise insufficient_privilege;end if;
   return coalesce((select jsonb_agg(to_jsonb(a)) from (
     select e.id,e.number,e.concept,e.amount,e.spent_on,e.state,l.expense_id is not null linked,
      coalesce((select sum(case d.kind when 'payment' then d.amount when 'recovery' then -d.amount else 0 end)
        from public.expense_disbursements d where d.expense_id=e.id and d.laundry_id=shop and d.branch_id=branch
        and d.kind in ('payment','recovery') and not exists(select from public.expense_disbursements undo where undo.original_id=d.id and undo.kind='correction')),0) outflow
     from public.expenses e left join nuvora_private.delivery_cost_links l on l.expense_id=e.id and l.branch_id=branch and l.laundry_id=shop
     where e.laundry_id=shop and e.branch_id=branch and not e.historical and e.currency='DOP'
       and (d1 is null or e.spent_on>=d1) and (d2 is null or e.spent_on<=d2)
       and (not coalesce((filters->>'linked')::boolean,false) or l.expense_id is not null)
       and (term='' or strpos(lower(e.number||' '||e.concept),term)>0)
     order by e.spent_on desc,e.id offset page_start limit 21) a),'[]');
 else raise invalid_parameter_value;end if;
end $$;

create function public.delivery_commerce(shop uuid,branch uuid,purpose text,filters jsonb default '{}',page_start integer default 0)
returns jsonb language sql security invoker set search_path='' as $$
 select nuvora_private.delivery_commerce(shop,branch,purpose,filters,page_start)
$$;
revoke all on function nuvora_private.delivery_rate_actor(uuid,uuid,boolean),nuvora_private.delivery_definition(uuid,uuid,text,jsonb),
 nuvora_private.delivery_offer(uuid,uuid,jsonb),nuvora_private.delivery_unlocked(uuid),nuvora_private.delivery_financial(uuid,uuid,uuid[]),
 public.delivery_commerce(uuid,uuid,text,jsonb,integer),nuvora_private.delivery_commerce(uuid,uuid,text,jsonb,integer)
 from public,anon,authenticated,service_role;
grant execute on function public.delivery_commerce(uuid,uuid,text,jsonb,integer),nuvora_private.delivery_commerce(uuid,uuid,text,jsonb,integer) to authenticated;
