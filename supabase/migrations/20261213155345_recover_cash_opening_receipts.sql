-- Keep operational Caja permissions separate from recovery of a sender-owned receipt.
create or replace function nuvora_private.cash_read(shop uuid,branch uuid,section text,filters jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); actor_role public.staff_role:=public.my_role(shop);
  search text:=lower(btrim(coalesce(filters->>'search','')));
  register_filter text:=lower(btrim(coalesce(filters->>'register','')));
  responsible_filter text:=lower(btrim(coalesce(filters->>'responsible','')));
  filter_state text:=coalesce(filters->>'state',''); start_day date:=(filters->>'from')::date; end_day date:=(filters->>'to')::date;
  skipped integer:=coalesce((filters->>'offset')::integer,0);
  register_key uuid; register_branch uuid; output jsonb; request_key uuid; versioned boolean;
begin
  if section='opening' then
    -- A receipt belongs to the sender. Operational access only controls its detail.
    if actor is null or not nuvora_private.account_ready(actor) then raise insufficient_privilege; end if;
    versioned:=coalesce(filters->>'version'='2',false);
    if not versioned and (actor_role is null or actor_role not in ('owner','manager','cashier')
      or (branch is not null and not nuvora_private.branch_access(shop,branch))) then raise insufficient_privilege; end if;
    register_key:=(filters->>'id')::uuid;
    request_key:=(filters->>'request')::uuid;
    if register_key is null or request_key is null then raise exception 'La solicitud de apertura es inválida'; end if;

    select jsonb_build_object('status',s.status)||
      case when nuvora_private.cash_visible(shop,s.register_id,s.branch_id,actor_role)
        then jsonb_build_object('id',s.id,'number',s.number) else '{}'::jsonb end
    into output from public.cash_shifts s
    where s.laundry_id=shop and s.opened_by=actor and s.request_id=request_key and s.register_id=register_key;
    if found and (versioned or output ? 'id') then return output; end if;
    if not versioned then return null; end if;

    -- Absence now says nothing about a transaction still in flight.
    return jsonb_build_object('status','unknown','retryable',exists(
      select 1 from public.cash_registers r join public.branches b on (b.laundry_id,b.id)=(r.laundry_id,r.branch_id)
      where r.laundry_id=shop and r.id=register_key and r.active and b.active and actor_role in ('owner','cashier')
        and nuvora_private.cash_visible(shop,r.id,r.branch_id,actor_role)));
  end if;
  if actor is null or actor_role is null or actor_role not in ('owner','manager','cashier')
    or (branch is not null and not nuvora_private.branch_access(shop,branch)) then raise insufficient_privilege; end if;
  if jsonb_typeof(filters) is distinct from 'object' or skipped not between 0 and 120000
    or greatest(length(search),length(register_filter),length(responsible_filter))>100
    or filter_state not in ('','open','finished','available','inactive')
    or (start_day is not null and not isfinite(start_day)) or (end_day is not null and not isfinite(end_day))
    or end_day<start_day then raise exception 'Revisa los filtros de caja'; end if;
  if section='staff' then
    if actor_role<>'owner' then raise insufficient_privilege; end if;
    register_key:=(filters->>'id')::uuid;
    select r.branch_id into register_branch from public.cash_registers r where r.laundry_id=shop and r.id=register_key;
    if not found then raise insufficient_privilege; end if;
    select coalesce(jsonb_agg(jsonb_build_object('id',person.user_id,'name',nuvora_private.cash_member_name(shop,person.user_id),
      'assigned',person.assigned,'locked',person.locked,'enabled',person.enabled) order by person.staff_name,person.user_id),'[]')
    into output from (
      select m.user_id,m.staff_name,
        (a.user_id is not null) as assigned,(a.user_id is not null and s.id is not null) as locked,
        (m.role='cashier' and m.active and b.active and seat.user_id is not null and nuvora_private.account_ready(m.user_id)) as enabled
      from public.memberships m join public.branches b on b.laundry_id=m.laundry_id and b.id=register_branch
      left join public.membership_branches seat on (seat.laundry_id,seat.user_id,seat.branch_id)=(shop,m.user_id,register_branch)
      left join public.cash_register_staff a on (a.laundry_id,a.register_id,a.user_id)=(shop,register_key,m.user_id)
      left join public.cash_shifts s on (s.laundry_id,s.register_id,s.responsible_id,s.status)=(shop,register_key,m.user_id,'open')
      where m.laundry_id=shop
    ) person where person.enabled or person.locked;
    return output;
  end if;
  if section is null or section not in ('summary','registers','shifts','history') then raise exception 'Sección de caja inválida'; end if;

  with scoped as materialized (
    select r.id,r.number,r.name,r.description,r.branch_id,r.currency,r.active,r.revision,r.created_at,r.updated_at,
      b.name as branch_name,b.active as branch_active,
      exists(select 1 from public.cash_shifts s where s.laundry_id=shop and s.register_id=r.id) has_history,
      s.id as open_shift,s.opening_fund,s.currency as shift_currency,
      case when s.id is not null then 'open' when r.active and b.active then 'available' else 'inactive' end as state
    from public.cash_registers r join public.branches b on (b.laundry_id,b.id)=(r.laundry_id,r.branch_id)
    left join public.cash_shifts s on s.laundry_id=r.laundry_id and s.register_id=r.id and s.status='open'
    where r.laundry_id=shop and (branch is null or branch=r.branch_id)
      and nuvora_private.cash_visible(shop,r.id,r.branch_id,actor_role)
  ), register_matches as (
    select r.* from scoped r where section in ('summary','registers')
      and (filter_state='' or r.state=filter_state)
      and (filters->>'id' is null or r.id=(filters->>'id')::uuid)
      and (search='' or strpos(lower(r.name||' CAJ-'||lpad(r.number::text,greatest(4,length(r.number::text)),'0')),search)>0)
  ), register_page as (
    select r.* from register_matches r order by
      case when section='summary' then case r.state when 'open' then 0 when 'available' then 1 else 2 end else 0 end,
      r.name,r.id offset skipped limit 12
  ), shift_matches as (
    select s.id,s.number,s.status,s.opened_at,s.opening_fund,s.currency,s.notes,s.responsible_name,
      s.opened_by_name,s.finished_by_name,s.finished_at,s.finish_reason,coalesce(s.register_name_snapshot,r.name) as register_name,r.number as register_number,
      coalesce(s.branch_name_snapshot,r.branch_name) as branch_name,
      (s.register_name_snapshot is null) as legacy_names,
      (s.status='open' and not nuvora_private.cash_responsible_enabled(shop,s.branch_id,s.register_id,s.responsible_id)) as needs_supervision,
      s.status='open' and (actor_role<>'cashier' or s.responsible_id=actor) as can_finish
    from public.cash_shifts s join scoped r on r.id=s.register_id
    where s.laundry_id=shop and section in ('shifts','history') and nuvora_private.branch_access(shop,s.branch_id)
      and (section<>'shifts' or s.status='open') and (filter_state='' or s.status=filter_state)
      and (register_filter='' or strpos(lower(coalesce(s.register_name_snapshot,r.name)||' CAJ-'||lpad(r.number::text,greatest(4,length(r.number::text)),'0')),register_filter)>0)
      and (responsible_filter='' or strpos(lower(s.responsible_name),responsible_filter)>0)
      and (search='' or strpos(lower('TUR-'||lpad(s.number::text,greatest(5,length(s.number::text)),'0')||' '||s.responsible_name||' '||coalesce(s.register_name_snapshot,r.name)),search)>0)
      and (start_day is null or s.opened_at>=start_day::timestamp at time zone 'America/Santo_Domingo')
      and (end_day is null or s.opened_at<(end_day+1)::timestamp at time zone 'America/Santo_Domingo')
  ), shift_page as (
    select * from shift_matches order by opened_at desc,id desc offset skipped limit 12
  )
  select jsonb_build_object(
    'metrics',case when section='summary' then (select jsonb_build_object('registered',count(*),'active',count(*) filter(where active),
      'available',count(*) filter(where scoped.state='available'),'opened',count(open_shift),
      'funds',coalesce((select jsonb_agg(to_jsonb(f) order by f.currency) from (select shift_currency currency,sum(opening_fund) amount
        from scoped where open_shift is not null group by shift_currency) f),'[]')) from scoped) end,
    'total',case when section in ('summary','registers') then (select count(*) from register_matches) else (select count(*) from shift_matches) end,
    'registers',coalesce((select jsonb_agg(to_jsonb(r)-'opening_fund'-'shift_currency' order by
      case when section='summary' then case r.state when 'open' then 0 when 'available' then 1 else 2 end else 0 end,
      r.name,r.id) from register_page r),'[]'),
    'shifts',coalesce((select jsonb_agg(to_jsonb(s) order by s.opened_at desc,s.id desc) from shift_page s),'[]')
  ) into output;
  return output;
end $$;
