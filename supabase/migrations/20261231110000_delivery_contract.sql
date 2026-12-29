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
 if not exists(select from public.orders o where (o.laundry_id,o.branch_id,o.id,o.customer_id)=(shop,branch,(p->>'order')::uuid,(p->>'customer')::uuid) and o.status not in ('cancelled','completed') and o.paid_at is null) then raise insufficient_privilege; end if;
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

create or replace function nuvora_private.delivery_commerce(shop uuid,branch uuid,purpose text,filters jsonb,page_start integer)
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
   documents as materialized (
    select i.id,nuvora_private.billing_applied(i.id) paid,i.total-nuvora_private.invoice_credits(i.id) due
    from document_ids u join public.invoices i on i.id=u.invoice_id
   ), totals as (
    select count(*) count,coalesce(sum(l.estimated::numeric) filter(where l.revoked_at is null),0) programmed,
     coalesce(sum(l.total),0) invoiced,coalesce(sum(l.discount_amount),0) discount,
     coalesce(sum(l.tax_amount),0) tax,coalesce(sum(a.amount),0) credited,
     coalesce(sum(l.estimated::numeric) filter(where l.revoked_at is not null),0) cancelled,
     coalesce(sum(l.total-coalesce(a.amount,0)) filter(where i.paid>0 and i.paid>=i.due),0) settled,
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
