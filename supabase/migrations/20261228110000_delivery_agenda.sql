-- Administrative agenda. Retain operational legs, proof-of-delivery and all historical rows.
alter table public.deliveries
 add column run_id uuid,
 add column window_end timestamptz,
 add column landmark text,
 add column instructions text,
 add column cancelled_at timestamptz,
 add column revision integer not null default 0,
 add constraint delivery_interval check(window_end is null or window_end>scheduled_at);
alter table public.deliveries drop constraint deliveries_laundry_id_order_id_direction_key;
create unique index delivery_one_leg on public.deliveries(laundry_id,order_id,direction) where cancelled_at is null;
create index delivery_pair on public.deliveries(run_id,direction) where run_id is not null;
create index delivery_open_seat on public.deliveries(laundry_id,branch_id,scheduled_at,id)
 where status='scheduled' and cancelled_at is null;

create table nuvora_private.delivery_events(
 seq bigint generated always as identity primary key, leg uuid not null references public.deliveries(id),
 happened timestamptz not null default clock_timestamp(), actor uuid references auth.users(id) on delete set null,
 responsible text, operation text not null, before_state text, after_state text not null,
 previous_driver uuid, next_driver uuid, before_name text, after_name text, old_start timestamptz,new_start timestamptz,
 old_end timestamptz,new_end timestamptz, reason text
);
create index delivery_event_leg on nuvora_private.delivery_events(leg,seq desc);
create table nuvora_private.delivery_commands(
 shop uuid, actor uuid, token uuid, branch uuid not null, signature bytea not null, result uuid,
 primary key(shop,actor,token)
);
alter table nuvora_private.delivery_events enable row level security;
alter table nuvora_private.delivery_commands enable row level security;
revoke all on nuvora_private.delivery_events,nuvora_private.delivery_commands from public,authenticated,anon,service_role;

-- Retire direct administrative writes. The two confirmation functions still operate with their existing guards.
revoke insert(laundry_id,branch_id,order_id,courier_id,direction,contact_name,phone,address,scheduled_at),
 update(courier_id,status,scheduled_at) on public.deliveries from authenticated;
drop policy delivery_create on public.deliveries;
drop policy delivery_update on public.deliveries;

create function nuvora_private.courier_ok(shop uuid,branch uuid,driver uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select from public.memberships m join public.membership_branches a using(laundry_id,user_id)
   join public.branches b on b.id=a.branch_id and b.laundry_id=m.laundry_id
   where m.laundry_id=$1 and a.branch_id=$2 and m.user_id=$3 and m.active and m.role='courier'
     and b.active and nuvora_private.account_ready(m.user_id))
$$;
create function nuvora_private.delivery_guard() returns trigger language plpgsql security definer set search_path='' as $$
declare workflow text; who public.staff_role:=public.my_role(new.laundry_id);
begin
 if who is null or not coalesce(nuvora_private.branch_access(new.laundry_id,new.branch_id),false) then raise insufficient_privilege; end if;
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
   if workflow is null or workflow in ('cancelled','completed') or
     (new.direction='dropoff' and workflow<>'ready') or
     (new.direction='pickup' and workflow<>'received') or
     (new.direction='dropoff' and exists(select from public.deliveries x where x.order_id=new.order_id and x.direction='pickup'
      and x.cancelled_at is null and x.status<>'delivered')) then raise exception 'La orden no permite este recorrido';end if;
 end if;
 return new;
end $$;
create trigger delivery_agenda_guard before insert or update on public.deliveries for each row execute function nuvora_private.delivery_guard();

create function nuvora_private.delivery_log() returns trigger language plpgsql security definer set search_path='' as $$
declare operation_name text; reason_text text:=nullif(current_setting('nuvora.delivery_reason',true),'');
begin
 operation_name:=case when tg_op='INSERT' then 'create' when new.cancelled_at is not null then 'cancel'
  when new.status='delivered' then 'confirm' when new.status='failed' then 'fail'
  when old.status='failed' then 'recover' when new.status='in_transit' then 'start'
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
create trigger delivery_agenda_log after insert or update on public.deliveries for each row execute function nuvora_private.delivery_log();
revoke all on function nuvora_private.courier_ok(uuid,uuid,uuid),nuvora_private.delivery_log(),nuvora_private.delivery_guard() from public,authenticated,anon,service_role;

create function nuvora_private.delivery_action(shop uuid,branch uuid,request_id uuid,command text,params jsonb)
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
   (staff='courier' and command not in ('start','fail')) or not coalesce(nuvora_private.branch_access(shop,branch),false)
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
 if saved.signature<>fingerprint then raise exception using errcode='P4091',message='Clave utilizada con otros datos'; end if;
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

create function public.delivery_action(shop uuid,branch uuid,request_id uuid,command text,params jsonb)
returns uuid language sql security invoker set search_path='' as $$
 select nuvora_private.delivery_action(shop,branch,request_id,command,params)
$$;

CREATE OR REPLACE FUNCTION nuvora_private.check_delivery()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if (select auth.uid()) is null then raise exception 'Sesión requerida'; end if;
  if tg_op='UPDATE' and (old.laundry_id,old.order_id,old.branch_id) is distinct from
    (new.laundry_id,new.order_id,new.branch_id) then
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
;
CREATE OR REPLACE FUNCTION nuvora_private.issue_delivery_code(p_laundry uuid, p_delivery uuid)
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
    and exists(select from public.orders o where o.id=order_id and o.laundry_id=p_laundry and o.status not in ('cancelled','completed')
     and ((direction='pickup' and o.status='received') or (direction='dropoff' and o.status='ready'
       and not exists(select from public.deliveries other where other.order_id=o.id and other.direction='pickup' and other.status<>'delivered' and other.cancelled_at is null))))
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
end $function$
;
CREATE OR REPLACE FUNCTION nuvora_private.workspace_delivery_page(shop uuid, branch uuid, states text[], page_start integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare staff public.staff_role:=public.my_role(shop); permitted uuid[]; response jsonb;
begin
  if staff is null or staff not in ('owner','manager','courier') or (branch is not null and not coalesce(nuvora_private.branch_access(shop,branch),false)) then
    raise insufficient_privilege using message='Sin permiso para consultar entregas';
  end if;
  if page_start is null or page_start<0 or states is null or cardinality(states)>4 or exists(select from unnest(states) state where state not in ('scheduled','in_transit','delivered','failed')) then
    raise exception 'Página de delivery inválida';
  end if;
  select coalesce(array_agg(b.id),array[]::uuid[]) into permitted from public.branches b where b.laundry_id=shop and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id);
  with matched as materialized (
    select d.id,d.scheduled_at from public.deliveries d where d.cancelled_at is null and d.laundry_id=shop and d.branch_id=any(permitted)
      and (staff<>'courier' or d.courier_id=auth.uid()) and (cardinality(states)=0 or d.status::text=any(states))
  ), page as (select id from matched order by scheduled_at desc,id limit 20 offset page_start)
  select jsonb_build_object('total',(select count(*) from matched),'rows',coalesce(jsonb_agg(jsonb_build_object('id',d.id,'branch_id',d.branch_id,'order_id',d.order_id,
    'courier_id',d.courier_id,'direction',d.direction,'contact_name',d.contact_name,'phone',d.phone,'address',d.address,'scheduled_at',d.scheduled_at,'status',d.status,'revision',d.revision,'window_end',d.window_end,
    'landmark',d.landmark,'instructions',d.instructions,
    'can_start',exists(select 1 from public.orders o where o.id=d.order_id and (d.direction='pickup' and o.status='received' or d.direction='dropoff' and o.status='ready'
       and not exists(select 1 from public.deliveries other where other.order_id=d.order_id and other.direction='pickup' and other.status<>'delivered' and other.cancelled_at is null)))) order by d.scheduled_at desc,d.id),'[]'::jsonb)) into response
  from public.deliveries d join page p on p.id=d.id where d.laundry_id=shop and d.branch_id=any(permitted);
  return response;
end $function$
;
create function nuvora_private.delivery_view(shop uuid,branch uuid,purpose text,filters jsonb,page_start int)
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
       d.cancelled_at is not null cancelled,coalesce(d.run_id,d.id) service,d.run_id,
       coalesce(d.window_end,d.scheduled_at)<stamp and d.status in ('scheduled','in_transit') and d.cancelled_at is null late,
       case when d.cancelled_at is not null then 'cancelled' when d.status='delivered' then 'done'
         when d.status='failed' then 'failed' when o.status in ('cancelled','completed') then 'blocked'
         when d.direction='pickup' then case when o.status<>'received' then 'blocked' when d.status='scheduled' then 'pending' else 'collecting' end
         when d.status='in_transit' then 'distributing' when o.status='ready' then 'ready' else 'processing' end stage
   from public.deliveries d join public.orders o on (o.laundry_id,o.id,o.branch_id)=(d.laundry_id,d.order_id,d.branch_id)
    left join public.deliveries sibling on d.run_id=sibling.run_id and sibling.direction<>d.direction
    where d.laundry_id=shop and d.branch_id=any(scope_ids)
      and (sibling.id is null or (d.direction='pickup' and d.status<>'delivered')
        or (d.direction='dropoff' and sibling.status='delivered'))

     and (needle='' or strpos(lower(o.order_number),lower(needle))>0 or strpos(d.id::text,lower(needle))>0 or strpos(sibling.id::text,lower(needle))>0
       or strpos(coalesce(d.run_id,d.id)::text,lower(needle))>0 or exists(select from public.customers c where c.id=o.customer_id and c.laundry_id=shop and (strpos(lower(c.name),lower(needle))>0 or (length(digits)>=4 and strpos(regexp_replace(c.phone,'[^0-9]','','g'),digits)>0)))
       or o.id in (select k.order_id from nuvora_private.intake_marks k where k.code=needle and k.position is not null)
       or (length(digits)>=4 and (strpos(regexp_replace(d.phone,'[^0-9]','','g'),digits)>0)))
 ), scoped as materialized (
    select t.*,case when t.run_id is not null then 'both' else t.direction end modality from base t
    where (d1 is null or t.scheduled_at>=d1) and (d2 is null or t.scheduled_at<d2)
      and (operator_id is null or t.courier_id=operator_id) and (not coalesce((filters->>'late')::boolean,false) or t.late)
      and (not coalesce((filters->>'empty')::boolean,false) or (t.courier_id is null and t.stage not in ('done','cancelled')))
      and (mode='' or mode=case when t.run_id is not null then 'both' else t.direction end)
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
create function public.delivery_view(shop uuid,branch uuid,purpose text,filters jsonb,page_start integer)
returns jsonb language sql stable security invoker set search_path='' as $$
 select nuvora_private.delivery_view(shop,branch,purpose,filters,page_start)
$$;
revoke all on function public.delivery_view(uuid,uuid,text,jsonb,integer),nuvora_private.delivery_view(uuid,uuid,text,jsonb,integer) from public,anon,authenticated,service_role;
grant execute on function public.delivery_view(uuid,uuid,text,jsonb,integer),nuvora_private.delivery_view(uuid,uuid,text,jsonb,integer) to authenticated;
revoke all on function public.delivery_action(uuid,uuid,uuid,text,jsonb),nuvora_private.delivery_action(uuid,uuid,uuid,text,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.delivery_action(uuid,uuid,uuid,text,jsonb),nuvora_private.delivery_action(uuid,uuid,uuid,text,jsonb) to authenticated;
