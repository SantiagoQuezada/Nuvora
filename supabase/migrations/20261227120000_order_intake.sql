-- One mark per service line (piece or lot). Position zero identifies the order.
-- No customer, price or service is encoded. Retired numbers never return to the pool.
create table nuvora_private.intake_marks(
 code text primary key default lpad(((('x'||substr(replace(gen_random_uuid()::text,'-',''),1,14))::bit(56)::bigint))::text,18,'0'),
 order_id uuid not null references public.orders(id) on delete cascade,
 position integer check(position>=0), details jsonb not null default '{}',
 unique(order_id,position)
);
create table nuvora_private.intake_requests(
 actor uuid not null, shop uuid not null, request_id uuid not null,
 branch uuid not null, order_id uuid references public.orders(id),
 payload jsonb not null, primary key(actor,shop,request_id)
);
create table nuvora_private.order_steps(
 seq bigint generated always as identity primary key,
 order_id uuid not null references public.orders(id) on delete cascade,
 moment timestamptz not null default clock_timestamp(),
 action text not null, previous_state text, state text not null, responsible text
);
create index order_steps_by_ticket on nuvora_private.order_steps(order_id,seq);
alter table nuvora_private.intake_marks enable row level security;
alter table nuvora_private.intake_requests enable row level security;
alter table nuvora_private.order_steps enable row level security;
revoke all on nuvora_private.intake_marks,nuvora_private.intake_requests,nuvora_private.order_steps from public,anon,authenticated,service_role;

insert into nuvora_private.intake_marks(order_id,position) select id,0 from public.orders;
insert into nuvora_private.intake_marks(order_id,position) select order_id,position from public.order_items;

create function nuvora_private.observe_intake() returns trigger language plpgsql security definer set search_path='' as $$
begin
  if tg_table_name='order_items' then
    if tg_op='DELETE' then
      update nuvora_private.intake_marks set position=null,details='{}' where order_id=old.order_id and position=old.position;
    else
      insert into nuvora_private.intake_marks(order_id,position) values(new.order_id,new.position);
    end if;
    return null;
  end if;
  if tg_op='INSERT' then
    insert into nuvora_private.intake_marks(order_id,position) values(new.id,0);
  elsif old.status=new.status and old.revision=new.revision then return null;
  end if;
  insert into nuvora_private.order_steps(order_id,action,previous_state,state,responsible)
    values(new.id,case when tg_op='INSERT' then 'received' when old.status<>new.status then 'status' else 'edited' end,
      case when tg_op='UPDATE' then old.status::text end,new.status::text,
      (select m.staff_name from public.memberships m where m.laundry_id=new.laundry_id and m.user_id=auth.uid()));
  return null;
end $$;
revoke all on function nuvora_private.observe_intake() from public,anon,authenticated,service_role;
create trigger intake_events after insert or update of status,revision on public.orders for each row execute function nuvora_private.observe_intake();
create trigger intake_marks after insert or delete on public.order_items for each row execute function nuvora_private.observe_intake();

create function nuvora_private.receive_order(shop uuid,branch uuid,request_id uuid,person uuid,due timestamptz,
 priority text,notes text,lines jsonb,ticket uuid,expected integer,expected_state text)
returns uuid language plpgsql security definer set search_path='' as $$
declare
 actor uuid:=auth.uid();
 body jsonb:=jsonb_build_array(branch,person,extract(epoch from due),priority,notes,lines,ticket,expected,expected_state);
 saved nuvora_private.intake_requests%rowtype;
 target uuid; original jsonb; old_mark text; row_data jsonb; n integer:=0; metadata jsonb;
begin
 if actor is null or request_id is null or not coalesce(public.my_role(shop) in ('owner','manager','cashier'),false)
    or not coalesce(nuvora_private.branch_access(shop,branch),false) then raise insufficient_privilege; end if;
 insert into nuvora_private.intake_requests(actor,shop,request_id,branch,payload)
   values(actor,shop,request_id,branch,body) on conflict on constraint intake_requests_pkey do nothing;
 select * into strict saved from nuvora_private.intake_requests r
   where (r.actor,r.shop,r.request_id)=(auth.uid(),receive_order.shop,receive_order.request_id) for update;
 if saved.payload<>body then raise exception using errcode='P4091',message='Solicitud diferente'; end if;
 if saved.order_id is not null then return saved.order_id; end if;
 if jsonb_typeof(lines) is distinct from 'array' or jsonb_array_length(lines) not between 1 and 30 then raise invalid_parameter_value;end if;
 if ticket is not null then
    perform from public.orders o where o.laundry_id=shop and o.branch_id=branch and o.id=ticket
      and o.revision=expected and o.status::text=expected_state for update;
    if not found then raise exception using errcode='P4092',message='Versión desactualizada'; end if;
    select jsonb_object_agg(position::text,code) into original from nuvora_private.intake_marks where order_id=ticket and position>0;
    perform public.edit_item_order(shop,ticket,expected,person,due,priority,notes,lines);
    target:=ticket;
 else
    target:=public.create_branch_order(shop,branch,person,due,priority,notes,lines);
 end if;
 for row_data in select value from jsonb_array_elements(lines) loop
   n:=n+1;
   metadata:=coalesce(row_data->'intake','{}'::jsonb);
   if jsonb_typeof(metadata)<>'object' or metadata-array['color','traits','condition','stains','damage','accessories','instructions','mode']<>'{}'::jsonb
     or exists(select from jsonb_each(metadata) x where jsonb_typeof(x.value)<>'string' or char_length(x.value#>>'{}')>case when x.key='color' then 50 else 160 end)
     or coalesce(metadata->>'mode','lot') not in ('lot','individual') then raise invalid_parameter_value; end if;
   if metadata->>'mode'='individual' and not exists(select from public.order_items i where i.order_id=target and i.position=n
      and i.quantity=1 and coalesce(i.quantity_precision,0)=0 and lower(i.unit) in ('pieza','piezas','prenda','unidad','ud'))
      then raise invalid_parameter_value;end if;
   old_mark:=original->>(row_data->>'original_position');
   if old_mark is not null then
     -- The catalog editor rebuilds lines. Keep the identity of each retained line.
     delete from nuvora_private.intake_marks where order_id=target and position=n;
     update nuvora_private.intake_marks set position=n,details=metadata where code=old_mark and order_id=target and position is null;
   else
     update nuvora_private.intake_marks set details=metadata where order_id=target and position=n;
   end if;
   if not found then raise exception 'Identificación incompleta'; end if;
 end loop;
 update nuvora_private.intake_requests r set order_id=target where (r.actor,r.shop,r.request_id)=(auth.uid(),receive_order.shop,receive_order.request_id);
 return target;
end $$;

create function public.receive_order(shop uuid,branch uuid,request_id uuid,person uuid,due timestamptz,
 priority text,notes text,lines jsonb,ticket uuid,expected integer,expected_state text)
returns uuid language sql security invoker set search_path='' as $$
 select nuvora_private.receive_order(shop,branch,request_id,person,due,priority,notes,lines,ticket,expected,expected_state)
$$;

-- Same RLS and status/financial triggers as a direct status change. No replay can advance two steps.
create function nuvora_private.advance_order(shop uuid,branch uuid,ticket uuid,expected integer,previous text,target public.order_status)
returns void language plpgsql security invoker set search_path='' as $$
begin
 update public.orders o set status=target where o.laundry_id=shop and o.branch_id=branch and o.id=ticket and o.status::text=previous and o.revision=expected;
 if not found then raise exception using errcode='P4092',message='Revisa la versión y el acceso a la orden';end if;
end $$;
create function public.advance_order(shop uuid,branch uuid,ticket uuid,expected integer,previous text,target public.order_status)
returns void language sql security invoker set search_path='' as $$
 select nuvora_private.advance_order(shop,branch,ticket,expected,previous,target)
$$;

-- An absent result is unknown: a transaction may still be in flight.
create function nuvora_private.find_order_request(shop uuid,branch uuid,request_id uuid)
returns uuid language sql stable security definer set search_path='' as $$
 select o.id from nuvora_private.intake_requests r join public.orders o on o.id=r.order_id and o.branch_id=r.branch and o.laundry_id=r.shop
 where r.actor=auth.uid() and r.shop=$1 and r.branch=$2 and r.request_id=$3
 and public.my_role($1) in ('owner','manager','cashier') and nuvora_private.branch_access($1,$2)
$$;
create function public.find_order_request(shop uuid,branch uuid,request_id uuid)
returns uuid language sql stable security invoker set search_path='' as $$
 select nuvora_private.find_order_request(shop,branch,request_id)
$$;

-- Preserve workspace_order_page and its established commercial status projection.
CREATE OR REPLACE FUNCTION nuvora_private.order_board(shop uuid, branch uuid, search text, order_state text, first_day date, last_day date, financial_state text, document_state text, page_start integer, operational text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare finance_enabled boolean; ids uuid[]; permitted uuid[]; matched_total bigint; result jsonb;
begin
  if page_start is null or page_start<0 or length(coalesce(search,''))>120 or
     (first_day is not null and last_day is not null and first_day>last_day) then
    raise exception 'Filtros de órdenes inválidos';
  end if;
  -- This existing RPC also validates the caller's role and selected branch.
  finance_enabled:=(public.order_financial_statuses(shop,branch,array[]::uuid[])->>'enabled')::boolean;
  select coalesce(array_agg(b.id),array[]::uuid[]) into permitted from public.branches b
  where b.laundry_id=shop and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id);
  if operational not in ('','urgent','soon','late','active') then raise invalid_parameter_value;end if;
  with candidates as materialized (
    select o.id,o.created_at from public.orders o
    where o.laundry_id=shop and o.branch_id=any(permitted)
      and (coalesce(operational,'')='' or
        (operational='urgent' and o.priority='urgent' and o.status not in ('completed','cancelled')) or
        (operational='active' and o.status in ('received','washing')) or
        (operational='late' and o.status not in ('cancelled','completed') and o.due_at<now()) or
        (operational='soon' and o.status not in ('cancelled','completed') and o.due_at between now() and now()+interval '24 hours'))
      -- These states require an issued invoice. Prune before commercial batches;
      -- the existing financial projection still decides the actual status.
      and (not finance_enabled or coalesce(financial_state,'') not in ('partial','unpaid','settled','compensated','no_charge') or o.id in (
        select bill.order_id from public.invoices bill where bill.laundry_id=shop and bill.branch_id=any(permitted) and bill.status='issued'))
      and (coalesce(order_state,'')='' or o.status::text=order_state)
      and (first_day is null or o.created_at>=first_day::timestamp at time zone 'America/Santo_Domingo')
      and (last_day is null or o.created_at<(last_day+1)::timestamp at time zone 'America/Santo_Domingo')
      and (coalesce(trim(search),'')='' or strpos(lower(o.order_number),lower(trim(search)))>0 or o.id in (select tag.order_id from nuvora_private.intake_marks tag where tag.position is not null and tag.code=trim(search))
        or strpos(o.id::text,lower(trim(search)))>0
        or exists(select from public.customers c where c.id=o.customer_id and c.laundry_id=o.laundry_id and (
          strpos(translate(lower(c.name),'áéíóúüñ','aeiouun'),translate(lower(trim(search)),'áéíóúüñ','aeiouun'))>0 or
          (regexp_replace(lower(trim(search)),'[^a-z0-9]','','g')<>'' and (strpos(regexp_replace(lower(coalesce(c.phone,'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0 or
          strpos(regexp_replace(lower(coalesce((case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end),'')),'[^a-z0-9]','','g'),regexp_replace(lower(trim(search)),'[^a-z0-9]','','g'))>0)))))
  ), numbered as (
    select id,(row_number() over(order by created_at desc,id)-1)/250 batch from candidates
    where finance_enabled and (coalesce(financial_state,'')<>'' or coalesce(document_state,'')<>'')
  ), finance_batches as (
    select array_agg(id) ids from numbered group by batch
  ), matching_finance as (
    select (f->>'id')::uuid id from finance_batches b cross join lateral jsonb_array_elements(public.order_financial_statuses(shop,branch,b.ids)->'rows') f
    where (coalesce(financial_state,'')='' or f->>'financial_status'=financial_state)
      and (coalesce(document_state,'')='' or coalesce(f->>'document_status','none')=document_state)
  ), matched as materialized (
    select c.* from candidates c where (coalesce(financial_state,'')='' and coalesce(document_state,'')='') or exists(select from matching_finance f where f.id=c.id)
  ), page as (
    select id,created_at from matched order by created_at desc,id limit 25 offset page_start
  )
  select coalesce((select array_agg(id order by created_at desc,id) from page),array[]::uuid[]),(select count(*) from matched) into ids,matched_total;
  select jsonb_build_object('total',matched_total,'counts',coalesce((select jsonb_object_agg(t.state,t.amount) from (
      select o.status::text state,count(*) amount from public.orders o where o.laundry_id=shop and o.branch_id=any(permitted) group by o.status) t),'{}'::jsonb),
    'operations',(select jsonb_build_object('urgent',count(*) filter(where x.priority='urgent'),
       'late',count(*) filter(where x.due_at<now()),'soon',count(*) filter(where x.due_at between now() and now()+interval '24 hours'))
       from public.orders x where x.laundry_id=shop and x.branch_id=any(permitted) and x.status not in ('completed','cancelled')),
    'orders',coalesce(jsonb_agg(to_jsonb(o)||jsonb_build_object(
      'reference',(select m.code from nuvora_private.intake_marks m where m.order_id=o.id and m.position=0),
      'steps',coalesce((select jsonb_agg(jsonb_build_object('action',s.action,'state',s.state,'previous',s.previous_state,'responsible',s.responsible,'at',s.moment) order by seq)
        from nuvora_private.order_steps s where s.order_id=o.id),'[]'),
      'order_items',coalesce((select jsonb_agg(to_jsonb(i)||jsonb_build_object('receipt_code',k.code,'intake',k.details) order by i.position)
      from public.order_items i left join nuvora_private.intake_marks k on k.order_id=i.order_id and k.position=i.position where i.order_id=o.id and i.laundry_id=shop),'[]'::jsonb)) order by o.created_at desc,o.id),'[]'::jsonb),
    'customers',coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'phone',c.phone,'document_no',(case when (select public.my_role(shop)) in ('owner','manager','cashier') then c.document_no end),'archived',c.archived)) from public.customers c where c.laundry_id=shop and exists(select from public.orders p where p.id=any(ids) and p.customer_id=c.id)),'[]'::jsonb),
    'services',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'price',s.price,'unit',s.unit,'active',s.active)) from public.services s where s.laundry_id=shop and exists(select from public.orders p where p.id=any(ids) and p.service_id=s.id)),'[]'::jsonb),
    'finance',public.order_financial_statuses(shop,branch,ids)) into result
  from public.orders o where o.laundry_id=shop and o.branch_id=any(permitted) and o.id=any(ids);
  return result;
end $function$
;

create function public.order_board(shop uuid, branch uuid, search text, order_state text, first_day date, last_day date,
 financial_state text, document_state text, page_start integer, operational text)
returns jsonb language sql stable security invoker set search_path='' as $$
 select nuvora_private.order_board(shop,branch,search,order_state,first_day,last_day,financial_state,document_state,page_start,operational)
$$;
revoke all on function nuvora_private.receive_order(uuid,uuid,uuid,uuid,timestamptz,text,text,jsonb,uuid,integer,text),public.receive_order(uuid,uuid,uuid,uuid,timestamptz,text,text,jsonb,uuid,integer,text) from public,anon,authenticated,service_role;
grant execute on function nuvora_private.receive_order(uuid,uuid,uuid,uuid,timestamptz,text,text,jsonb,uuid,integer,text),public.receive_order(uuid,uuid,uuid,uuid,timestamptz,text,text,jsonb,uuid,integer,text) to authenticated;
revoke all on function nuvora_private.order_board(uuid,uuid,text,text,date,date,text,text,integer,text),public.order_board(uuid,uuid,text,text,date,date,text,text,integer,text) from public,anon,authenticated,service_role;
grant execute on function nuvora_private.order_board(uuid,uuid,text,text,date,date,text,text,integer,text),public.order_board(uuid,uuid,text,text,date,date,text,text,integer,text) to authenticated;
revoke all on function nuvora_private.find_order_request(uuid,uuid,uuid),public.find_order_request(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function nuvora_private.find_order_request(uuid,uuid,uuid),public.find_order_request(uuid,uuid,uuid) to authenticated;
revoke all on function nuvora_private.advance_order(uuid,uuid,uuid,integer,text,public.order_status),public.advance_order(uuid,uuid,uuid,integer,text,public.order_status) from public,anon,authenticated,service_role;
grant execute on function nuvora_private.advance_order(uuid,uuid,uuid,integer,text,public.order_status),public.advance_order(uuid,uuid,uuid,integer,text,public.order_status) to authenticated;
