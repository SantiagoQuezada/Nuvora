-- Courier read model. Contact data belongs to the live assignment only.
create function nuvora_private.courier_agenda(shop uuid,branch uuid,filters jsonb,page_start int)
returns jsonb language plpgsql stable security definer set search_path='' set jit=off set plan_cache_mode='force_custom_plan' as $$
declare
 me uuid:=auth.uid(); staff_name text; seats uuid[]; payload jsonb;
 tab text:=coalesce(filters->>'tab','active'); kind text:=coalesce(filters->>'direction','');
 stage text:=coalesce(filters->>'status',''); chosen date:=nullif(filters->>'day','')::date;
 today date:=(now() at time zone 'America/Santo_Domingo')::date;
begin
 if public.my_role(shop) is distinct from 'courier' or me is null then raise insufficient_privilege;end if;
 if page_start is null or page_start not between 0 and 2000000 or jsonb_typeof(filters) is distinct from 'object'
   or tab not in ('active','today','next','history','issues')
   or stage not in ('','scheduled','in_transit','failed','delivered','late') or kind not in ('','pickup','dropoff') then
    raise invalid_parameter_value;
 end if;
 select m.staff_name into staff_name from public.memberships m where m.user_id=me and m.laundry_id=shop and m.active;
 select array_agg(b.id) into seats from public.branches b where b.laundry_id=shop and (branch is null or branch=b.id)
   and nuvora_private.courier_ok(shop,b.id,me) and nuvora_private.branch_access(shop,b.id);
 if seats is null then raise insufficient_privilege;end if;
 with mine as materialized (
   select d.id,d.status::text state,d.direction way,d.scheduled_at ts,
    d.status in ('scheduled','in_transit') and coalesce(d.window_end,d.scheduled_at)<now() late
   from public.deliveries d where d.laundry_id=shop and d.branch_id=any(seats)
     and d.cancelled_at is null and d.courier_id=me
 ), matched as materialized (
   select * from mine where (kind='' or way=kind) and (stage='' or state=stage or (stage='late' and late))
     and (chosen is null or (ts at time zone 'America/Santo_Domingo')::date=chosen)
     and case tab when 'active' then state in ('scheduled','in_transit')
       when 'today' then (ts at time zone 'America/Santo_Domingo')::date=today
       when 'next' then state='scheduled' and (ts at time zone 'America/Santo_Domingo')::date>today
       when 'issues' then state='failed' else state in ('failed','delivered') end
 ), portion as materialized (
    select * from matched order by (state='in_transit') desc,
     case when tab in ('history','issues') then ts end desc,ts,id limit 12 offset page_start
 ), cards as (
    select p.ts,p.state,p.id,jsonb_build_object('id',d.id,'branch_id',d.branch_id,'branchName',b.name,'number',o.order_number,
       'direction',p.way,'scheduled_at',p.ts,'window_end',d.window_end,'status',p.state,'revision',d.revision,'late',p.late,
       'can_start',p.state='scheduled' and ((p.way='pickup' and o.status='received') or
         (p.way='dropoff' and o.status='ready' and not exists(select from public.deliveries x where x.order_id=o.id
           and x.direction='pickup' and x.cancelled_at is null and x.status<>'delivered'))))
       ||case when p.state in ('scheduled','in_transit') then jsonb_build_object('contact_name',d.contact_name,'phone',d.phone,
         'address',d.address,'landmark',d.landmark,'instructions',d.instructions) else '{}'::jsonb end card
    from portion p join public.deliveries d on d.id=p.id join public.branches b on b.id=d.branch_id
    join public.orders o on (o.laundry_id,o.branch_id,o.id)=(shop,d.branch_id,d.order_id)
 )
 select jsonb_build_object('name',staff_name,'total',(select count(*) from matched),
   'counts',(select jsonb_build_object('scheduled',count(*) filter(where state='scheduled'),
    'in_transit',count(*) filter(where state='in_transit'),'delivered',count(*) filter(where state='delivered'),
    'late',count(*) filter(where late)) from mine),
   'rows',coalesce((select jsonb_agg(card order by (state='in_transit') desc,case when tab in ('history','issues') then ts end desc,ts,id) from cards),'[]')) into payload;
 return payload;
end $$;

create function public.courier_agenda(shop uuid,branch uuid,filters jsonb,page_start int)
returns jsonb language sql security invoker set search_path='' as $$
 select nuvora_private.courier_agenda(shop,branch,filters,page_start)
$$;

-- A receipt is bound to actor, request, assignment and version. Never persist the passcode.
create table nuvora_private.courier_receipts(
 shop uuid not null,actor uuid not null,token uuid not null,leg uuid not null,revision int not null,
 outcome text not null check(outcome in ('confirmed','expired','incorrect','limit','missing','unknown','changed','unconfirmed')),
 primary key(shop,actor,token)
);
alter table nuvora_private.courier_receipts enable row level security;
revoke all on nuvora_private.courier_receipts from public,authenticated,anon,service_role;

-- Same lock order as delivery_action: permission scope, order, leg, then code.
create function nuvora_private.courier_lock(shop uuid,leg uuid)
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
 perform from public.orders o where o.id=d.order_id and o.branch_id=d.branch_id and o.laundry_id=shop for update;
 if not found then raise insufficient_privilege;end if;
 select * into d from public.deliveries a where a.id=leg and a.laundry_id=shop and a.courier_id=me and a.cancelled_at is null
    and a.branch_id=d.branch_id and a.order_id=d.order_id for update;
 if not found then raise insufficient_privilege;end if;
 return d;
end $$;

create or replace function nuvora_private.complete_delivery(p_laundry uuid,p_delivery uuid,p_code text) returns boolean
language plpgsql security definer set search_path='' as $$
declare token nuvora_private.delivery_codes%rowtype;
begin
  if p_code is null or p_code !~ '^[0-9]{8}$' or public.my_role(p_laundry) is distinct from 'courier' then return false; end if;
  begin
    perform nuvora_private.courier_lock(p_laundry,p_delivery);
  exception when insufficient_privilege then return false;end;
  perform 1 from public.deliveries where id=p_delivery and laundry_id=p_laundry and courier_id=auth.uid()
    and status='in_transit' for update;
  if not found then return false; end if;
  select * into token from nuvora_private.delivery_codes where delivery_id=p_delivery
    and expires_at>clock_timestamp() and attempts<5 and not verified for update;
  if not found then return false; end if;
  if token.encoded is distinct from nuvora_private.delivery_digest(p_delivery,token.salt,p_code) then
    update nuvora_private.delivery_codes set attempts=attempts+1 where delivery_id=p_delivery;
    insert into nuvora_private.delivery_audit(laundry_id,delivery_id,actor_id,action)
      values(p_laundry,p_delivery,auth.uid(),'confirmation_rejected');
    return false;
  end if;
  update nuvora_private.delivery_codes set verified=true where delivery_id=p_delivery;
  update public.deliveries set status='delivered' where id=p_delivery;
  delete from nuvora_private.delivery_codes where delivery_id=p_delivery;
  insert into nuvora_private.delivery_audit(laundry_id,delivery_id,actor_id,action)
    values(p_laundry,p_delivery,auth.uid(),'confirmed');
  return true;
end $$;

create function nuvora_private.courier_confirm(shop uuid,branch uuid,leg uuid,expected integer,token uuid,passcode text default null)
returns text language plpgsql security definer set search_path='' as $$
declare me uuid:=auth.uid(); d public.deliveries; saved nuvora_private.courier_receipts;
 code_row nuvora_private.delivery_codes; result_code text;
begin
 if token is null or expected is null or expected<0 or branch is null then raise invalid_parameter_value;end if;
 d:=nuvora_private.courier_lock(shop,leg);
 if d.branch_id is distinct from branch then raise insufficient_privilege;end if;
 insert into nuvora_private.courier_receipts values(shop,me,token,leg,expected,'unknown') on conflict do nothing;
 select * into strict saved from nuvora_private.courier_receipts r where (r.shop,r.actor,r.token)=($1,me,$5) for update;
 if (saved.leg,saved.revision) is distinct from (leg,expected) then raise invalid_parameter_value;end if;
 if saved.outcome<>'unknown' then return saved.outcome;end if;
 -- A probe fences an unreceived submission. No code comparison and no attempt.
 if passcode is null then result_code:='unconfirmed';
 elsif d.revision<>expected or d.status<>'in_transit' then result_code:='changed';
 elsif passcode !~ '^[0-9]{8}$' then raise invalid_parameter_value;
 else
   select * into code_row from nuvora_private.delivery_codes where delivery_id=leg for update;
   if not found then result_code:='missing';
   elsif code_row.expires_at<=clock_timestamp() then result_code:='expired';
   elsif code_row.attempts>=5 then result_code:='limit';
   elsif nuvora_private.complete_delivery(shop,leg,passcode) then result_code:='confirmed';
   elsif code_row.expires_at<=clock_timestamp() then result_code:='expired';
   elsif code_row.attempts>=4 then result_code:='limit';
   else result_code:='incorrect';end if;
 end if;
 update nuvora_private.courier_receipts r set outcome=result_code where (r.shop,r.actor,r.token)=($1,me,$5);
 return result_code;
end $$;

create function public.courier_confirm(shop uuid,branch uuid,leg uuid,expected integer,token uuid,passcode text default null)
returns text language sql security invoker set search_path='' as $$
 select nuvora_private.courier_confirm(shop,branch,leg,expected,token,passcode)
$$;
revoke all on function nuvora_private.courier_lock(uuid,uuid) from public,anon,authenticated,service_role;
revoke all on function public.courier_agenda(uuid,uuid,jsonb,integer),nuvora_private.courier_agenda(uuid,uuid,jsonb,integer) from public,anon,authenticated,service_role;
grant execute on function public.courier_agenda(uuid,uuid,jsonb,integer),nuvora_private.courier_agenda(uuid,uuid,jsonb,integer) to authenticated;
revoke all on function public.courier_confirm(uuid,uuid,uuid,integer,uuid,text),nuvora_private.courier_confirm(uuid,uuid,uuid,integer,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.courier_confirm(uuid,uuid,uuid,integer,uuid,text),nuvora_private.courier_confirm(uuid,uuid,uuid,integer,uuid,text) to authenticated;

-- The historical RPC and direct RLS must not bypass the reduced history.
alter policy delivery_read on public.deliveries using (
 nuvora_private.branch_access(laundry_id,branch_id) and
 (public.my_role(laundry_id) in ('owner','manager') or (public.my_role(laundry_id)='courier'
    and courier_id=(select auth.uid()) and status in ('scheduled','in_transit') and cancelled_at is null))
);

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
      and (staff<>'courier' or (d.courier_id=auth.uid() and d.status in ('scheduled','in_transit') and nuvora_private.courier_ok(shop,d.branch_id,auth.uid()))) and (cardinality(states)=0 or d.status::text=any(states))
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
