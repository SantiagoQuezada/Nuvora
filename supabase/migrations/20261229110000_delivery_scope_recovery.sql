-- Preserve original identifiers. The run groups legs but does not determine their mode.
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
 ), page as (select * from selected order by scheduled_at,id limit 16 offset page_start),
 cards as (select v.scheduled_at,v.id,jsonb_build_object('id',v.service,'branch',b.name,'branch_id',v.branch_id,'main',v.id,
    'stage',v.stage,'late',v.late,'mode',v.modality,'person',c.name,'order_number',o.order_number,'order_id',o.id,'workflow',o.status,
    'legs',(select jsonb_agg(jsonb_build_object('id',r.id,'direction',r.direction,'contact',r.contact_name,'phone',r.phone,
       'address',r.address,'landmark',r.landmark,'instructions',r.instructions,'scheduled_at',r.scheduled_at,'window_end',r.window_end,
       'status',r.status,'cancelled',r.cancelled_at is not null,'completed_at',r.completed_at,'completed_by_name',r.completed_by_name,
       'revision',r.revision,'courier',r.courier_id,'driver',m.staff_name,'enabled',nuvora_private.courier_ok(shop,r.branch_id,r.courier_id))
       order by r.direction desc) from public.deliveries r left join public.memberships m on m.laundry_id=shop and r.courier_id=m.user_id
       where r.order_id=o.id and r.laundry_id=shop and r.branch_id=v.branch_id and (r.id=v.id or r.run_id=v.run_id)))
     card from page v join public.orders o on o.id=v.order_id join public.branches b on b.id=v.branch_id join public.customers c on c.id=o.customer_id)
 select jsonb_build_object('count',(select count(*) from selected),'metrics',(select jsonb_build_object('total',count(*),
   'active',count(*) filter(where stage not in ('done','cancelled','failed','blocked')),
   'route',count(*) filter(where status='in_transit'),'open',count(*) filter(where status='scheduled' and not cancelled),
   'done',count(*) filter(where stage='done'),'unassigned',count(*) filter(where courier_id is null and stage not in ('done','cancelled')),
   'late',count(*) filter(where late)) from scoped),
   'counts',(select jsonb_object_agg(stage,amount) from (select stage,count(*) amount from scoped group by stage) t),
   'rows',coalesce((select jsonb_agg(card order by scheduled_at,id) from cards),'[]')) into response;
 return response;
end $$;

create or replace function nuvora_private.delivery_action(shop uuid,branch uuid,request_id uuid,command text,params jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
 me uuid:=auth.uid(); staff public.staff_role; target uuid; fingerprint bytea:=sha256(convert_to(jsonb_build_array(branch,command,params)::text,'UTF8'));
 saved nuvora_private.delivery_commands%rowtype; ticket public.orders%rowtype; leg public.deliveries%rowtype;
 parts jsonb; entry jsonb; i int:=0; starts_at timestamptz; ends_at timestamptz; previous_end timestamptz;
 driver uuid; number text; reason text:=btrim(params->>'reason'); route text; action_id uuid; run_key uuid:=gen_random_uuid();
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
   if command='cancel' then
     perform from public.deliveries d where d.run_id=leg.run_id for update;
     if leg.status='in_transit' or exists(select from public.deliveries d where d.run_id=leg.run_id and d.status='in_transit') then raise invalid_parameter_value;end if;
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
 update nuvora_private.delivery_commands r set result=action_id where (r.shop,r.actor,r.token)=($1,me,$3);
 return action_id;
end $$;


-- Reassigning a failed visit is an assignment, not another failure.
create or replace function nuvora_private.delivery_log() returns trigger language plpgsql security definer set search_path='' as $$
declare operation_name text; reason_text text:=nullif(current_setting('nuvora.delivery_reason',true),'');
begin
 operation_name:=case when tg_op='INSERT' then 'create' when new.cancelled_at is not null then 'cancel'
  when new.status='delivered' then 'confirm' when new.status='failed' and old.status='in_transit' then 'fail'
  when old.status='failed' and new.status='scheduled' then 'recover' when new.status='in_transit' then 'start'
  when new.courier_id is distinct from old.courier_id then case when new.courier_id is null then 'remove' when old.courier_id is null then 'assign' else 'reassign' end
  else 'schedule' end;
 insert into nuvora_private.delivery_events(leg,actor,responsible,operation,before_state,after_state,previous_driver,next_driver,before_name,after_name,
   old_start,new_start,old_end,new_end,reason)
 select new.id,auth.uid(),m.staff_name,operation_name,old.status::text,case when new.cancelled_at is null then new.status::text else 'cancelled' end,
   old.courier_id,new.courier_id,old_driver.staff_name,new_driver.staff_name,old.scheduled_at,new.scheduled_at,old.window_end,new.window_end,
   case when operation_name not in ('create','confirm') then reason_text end
 from public.memberships m left join public.memberships old_driver on old_driver.laundry_id=m.laundry_id and old_driver.user_id=old.courier_id
 left join public.memberships new_driver on new_driver.laundry_id=m.laundry_id and new_driver.user_id=new.courier_id
 where m.laundry_id=new.laundry_id and m.user_id=auth.uid();
 if not found then raise insufficient_privilege;end if;
 return null;
end $$;
