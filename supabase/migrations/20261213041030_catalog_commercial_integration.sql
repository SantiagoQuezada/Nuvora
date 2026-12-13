-- Read-only commercial evaluation uses the same scoped lines, benefits and tax rounding as invoicing.
create function nuvora_private.commercial_lines(inv public.invoices, scope jsonb, preview jsonb)
returns table(id uuid,line_position integer,gross_amount numeric,commercial_context jsonb)
language sql stable set search_path='' as $$
  select l.* from nuvora_private.catalog_discount_line_context(inv,scope) l where preview is null
  union all
  select (l->>'id')::uuid,(l->>'position')::integer,(l->>'gross')::numeric,l->'context'
  from jsonb_array_elements(preview) l
  where (scope->'branches'='[]' or (scope->'branches') ? inv.branch_id::text)
    and (scope->'customers'='[]' or (scope->'customers') ? inv.customer_id::text)
    and (scope->'services'='[]' or (scope->'services') ? (l->'context'->>'service_id'))
    and (scope->'categories'='[]' or (scope->'categories') ? (l->'context'->>'category_id'))
    and (scope->'lists'='[]' or (scope->'lists') ? (l->'context'->>'assigned_list_id'))
$$;

create function nuvora_private.evaluate_campaign(inv public.invoices, promotion uuid, coupon uuid, balances jsonb, evaluated_at timestamptz, preview jsonb)
returns jsonb language plpgsql stable set search_path='' as $$
declare
  p public.catalog_promotions;
  c public.catalog_coupons;
  d public.catalog_discounts;
  business_time timestamp:=evaluated_at at time zone 'America/Santo_Domingo';
  local_day date:=business_time::date;
  commercial_state text;
  benefit numeric;
  scope jsonb;
  amount numeric;
  eligible_balance numeric;
  quantity numeric;
  used bigint;
  used_by_customer bigint;
  used_by_code bigint;
begin
  select * into p from public.catalog_promotions where laundry_id=inv.laundry_id and id=promotion;
  if not found or p.status<>'active' then return '{"error":"La campaña está inactiva"}'; end if;
  if coupon is not null then
    select * into c from public.catalog_coupons where laundry_id=inv.laundry_id and promotion_id=p.id and id=coupon;
    if not found then return '{"error":"El cupón no existe"}'; end if;
    if not c.active then return '{"error":"El cupón está inactivo"}'; end if;
    if local_day<c.starts_on then return '{"error":"El cupón todavía no está vigente"}'; end if;
    if local_day>c.ends_on then return '{"error":"El cupón está vencido"}'; end if;
    if c.customer_id is not null and c.customer_id<>inv.customer_id then return '{"error":"El cupón no es elegible para este cliente"}'; end if;
  end if;
  if (p.mode='coupon') is distinct from (coupon is not null) then return '{"error":"La modalidad de la campaña es incompatible"}'; end if;
  select * into strict d from public.catalog_discounts where laundry_id=inv.laundry_id and id=p.discount_id;
  commercial_state:=nuvora_private.campaign_commercial_state(p,d,c,0,0,evaluated_at);
  if commercial_state<>'active' then
    return jsonb_build_object('error',case commercial_state
      when 'manual_only' then 'El descuento asociado solo admite uso manual'
      when 'discount_inactive' then 'El descuento asociado está inactivo'
      when 'future' then 'La campaña o el descuento todavía no están vigentes'
      when 'expired' then 'La campaña o el descuento están vencidos'
      when 'off_hours' then 'La campaña está fuera de sus días u horas de vigencia'
      else 'La campaña no está disponible' end);
  end if;
  if p.first_purchase and exists(select 1 from public.invoices where laundry_id=inv.laundry_id and customer_id=inv.customer_id
    and id<>inv.id and status='issued') then return '{"error":"El beneficio está reservado a la primera compra del cliente"}'; end if;

  scope:=nuvora_private.discount_scope(inv.laundry_id,d.id);
  if (scope->'customers'<>'[]' and not ((scope->'customers') ? inv.customer_id::text)) then
    return '{"error":"El beneficio no es elegible para este cliente"}';
  end if;
  select sum(l.gross_amount),sum(l.gross_amount-coalesce((balances->>l.id::text)::numeric,0))
    into amount,eligible_balance from nuvora_private.commercial_lines(inv,scope,preview) l;
  if amount is null or amount<greatest(d.minimum_amount,p.minimum_amount) then
    return '{"error":"La compra no cumple los servicios, el alcance o el importe mínimo de la campaña"}';
  end if;
  if p.minimum_quantity>0 then
    if p.target_unit_id is null then
      select max(units.quantity) into quantity from (
        select sum((l.commercial_context->>'quantity')::numeric) quantity
        from nuvora_private.commercial_lines(inv,scope,preview) l
        group by lower(btrim(l.commercial_context->>'unit'))
      ) units;
    else
      select sum((l.commercial_context->>'quantity')::numeric) into quantity
      from nuvora_private.commercial_lines(inv,scope,preview) l
      where l.commercial_context->>'unit_id'=p.target_unit_id::text;
    end if;
    if coalesce(quantity,0)<p.minimum_quantity then return '{"error":"La compra no alcanza la cantidad mínima en una unidad compatible"}'; end if;
  end if;

  select count(*),count(*) filter(where r.customer_id=inv.customer_id),count(*) filter(where r.coupon_id=coupon)
    into used,used_by_customer,used_by_code from public.promotion_redemptions r
    where r.laundry_id=inv.laundry_id and r.promotion_id=p.id and r.reversed_at is null and r.invoice_id<>inv.id;
  if used>=p.total_limit or used_by_customer>=p.customer_limit or used_by_code>=c.usage_limit then
    return '{"error":"El cupón o la campaña han agotado los usos disponibles"}';
  end if;
  benefit:=nuvora_private.configured_discount_amount(d,greatest(0,eligible_balance));
  return jsonb_build_object('id',p.id,'code',p.code,'name',p.name,'revision',p.revision,'mode',p.mode,'priority',p.priority,
    'discount_id',p.discount_id,'discount_revision',d.revision,'coupon_id',c.id,'coupon_code',c.code,'coupon_revision',c.revision,
    'benefit',benefit,'no_balance',benefit=0,
    'conditions',jsonb_build_object('starts_on',p.starts_on,'ends_on',p.ends_on,'weekdays',p.weekdays,'starts_at',p.starts_at,'ends_at',p.ends_at,
      'minimum_amount',p.minimum_amount,'minimum_quantity',p.minimum_quantity,'target_unit_id',p.target_unit_id,'eligible_quantity',quantity,
      'target_unit_label',(select abbreviation from public.catalog_units where laundry_id=inv.laundry_id and id=p.target_unit_id),
      'first_purchase',p.first_purchase,'total_limit',p.total_limit,
      'customer_limit',p.customer_limit,'coupon_limit',c.usage_limit,'coupon_starts_on',c.starts_on,'coupon_ends_on',c.ends_on,'coupon_customer_id',c.customer_id));
end $$;

create or replace function nuvora_private.campaign_eligibility(inv public.invoices,promotion uuid,coupon uuid,balances jsonb,evaluated_at timestamptz)
returns jsonb language sql stable set search_path='' as $$
  select nuvora_private.evaluate_campaign(inv,promotion,coupon,balances,evaluated_at,null)
$$;

create function nuvora_private.ranked_campaigns(inv public.invoices, balances jsonb, evaluated_at timestamptz, preview jsonb)
returns table(id uuid,discount_id uuid,stackable boolean,priority integer,code text,value jsonb)
language sql stable set search_path='' as $$
  select p.id,p.discount_id,d.stackable,p.priority,p.code,
    nuvora_private.evaluate_campaign(inv,p.id,null,balances,evaluated_at,preview)
  from public.catalog_promotions p
  join public.catalog_discounts d on (d.laundry_id,d.id)=(p.laundry_id,p.discount_id)
  where p.laundry_id=inv.laundry_id and p.mode='automatic' and p.status='active'
    and not exists(select 1 from public.invoice_promotion_exclusions x where x.invoice_id=inv.id and x.promotion_id=p.id)
$$;

create or replace function nuvora_private.sync_automatic_promotions(inv public.invoices, balances jsonb, evaluated_at timestamptz, ignored uuid[])
returns void language plpgsql set search_path='' as $$
declare
  candidate record;
  kept uuid[]:='{}';
  exclusive boolean;
  selected_count integer;
begin
  select count(*),coalesce(bool_or(not d.stackable),false) into selected_count,exclusive
    from public.invoice_catalog_discounts x join public.catalog_discounts d on (d.laundry_id,d.id)=(x.laundry_id,x.discount_id)
    where x.invoice_id=inv.id and not (x.discount_id=any(ignored)) and (x.promotion_id is null or x.coupon_id is not null);
  selected_count:=selected_count+(select count(*) from public.invoice_discounts where invoice_id=inv.id and applied_amount>0);
  if not exclusive then
    for candidate in
      select p.id,p.discount_id,p.stackable,p.value
      from nuvora_private.ranked_campaigns(inv,balances,evaluated_at,null) p
      where not (p.value ? 'error') and (p.value->>'benefit')::numeric>0
      order by p.priority desc,(p.value->>'benefit')::numeric desc,p.code
    loop
      if (not candidate.stackable and selected_count>0) or exists(
        select 1 from public.invoice_catalog_discounts x where x.invoice_id=inv.id and x.discount_id=candidate.discount_id
          and (x.promotion_id is null or x.coupon_id is not null or x.promotion_id=any(kept))
      ) then continue; end if;
      insert into public.invoice_catalog_discounts(invoice_id,laundry_id,order_id,discount_id,promotion_id,applied_by)
      values(inv.id,inv.laundry_id,inv.order_id,candidate.discount_id,candidate.id,auth.uid())
      on conflict(invoice_id,discount_id) do update set promotion_id=excluded.promotion_id,applied_by=excluded.applied_by,
        authorized_by=null,authorized_at=null,approval_signature=null,current_signature=null
        where invoice_catalog_discounts.promotion_id is distinct from excluded.promotion_id;
      kept:=array_append(kept,candidate.id);
      selected_count:=selected_count+1;
      if not candidate.stackable then exit; end if;
    end loop;
  end if;
  delete from public.invoice_catalog_discounts x where x.invoice_id=inv.id and x.promotion_id is not null and x.coupon_id is null
    and not (x.promotion_id=any(kept));
end $$;

create function nuvora_private.evaluate_catalog_benefits(inv public.invoices, discounts jsonb, preview jsonb, selections jsonb) returns jsonb
language plpgsql set search_path='' as $$
declare
  rule record;
  simulated_choices jsonb:=coalesce(selections,'[]');
  selected_rules jsonb;
  automatic record;
  taken uuid[];
  explicit_count integer;
  explicit_exclusive boolean;
  promotion_details jsonb;
  evaluated_at timestamptz:=clock_timestamp();
  phase integer;
  ignored_coupons uuid[]:='{}';
  positive_count integer;
  exclusive boolean:=false;
  potential numeric;
  line record;
  context jsonb;
  signature text;
  selected_scope jsonb;
  matched_lines jsonb;
  matched_scope jsonb;
  allocation_by_line jsonb;
  eligible uuid[];
  gross numeric;
  available numeric;
  amount numeric;
  allocated numeric;
  running numeric;
  portion numeric;
  snapshots jsonb:='[]';
  rule_state text;
  approved boolean;
  asof date:=(clock_timestamp() at time zone 'America/Santo_Domingo')::date;
begin
  if preview is null and inv.configured_discounts is null
    and not exists(select 1 from public.invoice_catalog_discounts where invoice_id=inv.id)
    and not exists(select 1 from public.catalog_promotions where laundry_id=inv.laundry_id and mode='automatic' and status='active') then
    return jsonb_build_object('discounts',discounts,'benefits','[]'::jsonb);
  end if;
  if preview is null then
  select count(*) into positive_count from public.invoice_discounts where invoice_id=inv.id and applied_amount>0;
  select jsonb_build_object('invoice',inv.id,'revision',inv.revision,'terms',jsonb_build_array(inv.payment_condition,inv.due_at),
    'advances',(select jsonb_agg(jsonb_build_array(p.id,p.status,nuvora_private.net_payment(p)) order by p.id)
      from public.payments p where p.order_id=inv.order_id and p.currency=inv.currency),
    'tax',(select jsonb_agg(jsonb_build_array(i.id,r.classification,r.included,to_jsonb(t)) order by i.position)
      from public.invoice_items i left join public.service_tax_rules r using(laundry_id,service_id)
      left join public.taxes t on t.id=r.tax_id where i.invoice_id=inv.id),
    'manual',(select jsonb_agg(jsonb_build_array(m.id,m.kind,m.value,m.reason,m.applied_amount,m.authorized_by) order by m.id)
      from public.invoice_discounts m where m.invoice_id=inv.id),
    'rules',jsonb_agg(jsonb_build_array(d.id,d.revision,x.promotion_id,p.revision,x.coupon_id,c.revision) order by d.id))
  into context
  from public.invoice_catalog_discounts x join public.catalog_discounts d on d.laundry_id=x.laundry_id and d.id=x.discount_id
  left join public.catalog_promotions p on (p.laundry_id,p.id)=(x.laundry_id,x.promotion_id)
  left join public.catalog_coupons c on c.id=x.coupon_id and c.laundry_id=x.laundry_id
  where x.invoice_id=inv.id and (x.promotion_id is null or x.coupon_id is not null);
  else
    positive_count:=0;
  end if;
  -- Rank automatics on the unpaid eligible lines after all explicit choices have been allocated.
  for phase in 1..2 loop
  if phase=2 then
    if preview is null then
      perform nuvora_private.sync_automatic_promotions(inv,discounts,evaluated_at,ignored_coupons);
    else
      select coalesce(array_agg(d.id),'{}'),count(*) filter(where not (d.id=any(ignored_coupons))),
        coalesce(bool_or(not d.stackable) filter(where not (d.id=any(ignored_coupons))),false)
      into taken,explicit_count,explicit_exclusive
      from jsonb_to_recordset(simulated_choices) x(discount_id uuid)
      join public.catalog_discounts d on d.laundry_id=inv.laundry_id and d.id=x.discount_id;
      selected_rules:='[]';
      if not explicit_exclusive then
        for automatic in select * from nuvora_private.ranked_campaigns(inv,discounts,evaluated_at,preview) p
          where not (p.value ? 'error') and (p.value->>'benefit')::numeric>0
          order by p.priority desc,(p.value->>'benefit')::numeric desc,p.code
        loop
          if automatic.discount_id=any(taken) or (not automatic.stackable and explicit_count>0) then continue; end if;
          selected_rules:=selected_rules||jsonb_build_array(jsonb_build_object('discount_id',automatic.discount_id,'promotion_id',automatic.id));
          taken:=array_append(taken,automatic.discount_id);
          explicit_count:=explicit_count+1;
          if not automatic.stackable then exit; end if;
        end loop;
      end if;
    end if;
  else
    selected_rules:=simulated_choices;
  end if;
  for rule in
    select d.*,d as discount_record,x.applied_by,x.authorized_by,x.authorized_at,x.approval_signature,x.promotion_id,x.coupon_id,
      p.name as promotion_name,p.code as promotion_code,c.code as coupon_code
    from (
      select r.laundry_id,r.discount_id,r.promotion_id,r.coupon_id,r.applied_by,r.authorized_by,r.authorized_at,r.approval_signature
      from public.invoice_catalog_discounts r where preview is null and r.invoice_id=inv.id
      union all
      select inv.laundry_id,r.discount_id,r.promotion_id,r.coupon_id,null,null,null,null
      from jsonb_to_recordset(selected_rules) r(discount_id uuid,promotion_id uuid,coupon_id uuid) where preview is not null
    ) x join public.catalog_discounts d on d.laundry_id=inv.laundry_id and d.id=x.discount_id
    left join public.catalog_promotions p on (p.laundry_id,p.id)=(x.laundry_id,x.promotion_id)
    left join public.catalog_coupons c on (c.laundry_id,c.id)=(x.laundry_id,x.coupon_id)
    where ((phase=2)=(x.promotion_id is not null and x.coupon_id is null))
    order by case when x.promotion_id is null then 0 when x.coupon_id is not null then 1 else 2 end,
      p.priority desc,case when x.promotion_id is not null then (nuvora_private.evaluate_campaign(inv,p.id,x.coupon_id,discounts,evaluated_at,preview)->>'benefit')::numeric end desc nulls last,
      p.code,d.code,d.id
  loop
    selected_scope:=nuvora_private.discount_scope(inv.laundry_id,rule.id);
    promotion_details:=case when rule.promotion_id is not null
      then nuvora_private.evaluate_campaign(inv,rule.promotion_id,rule.coupon_id,discounts,evaluated_at,preview)-'benefit' end;
    select array_agg(i.id order by i.line_position),sum(i.gross_amount),sum(i.gross_amount-(discounts->>i.id::text)::numeric),
      coalesce(jsonb_agg(i.commercial_context||jsonb_build_object('invoice_line_id',i.id,'position',i.line_position,
        'gross',i.gross_amount,'base_before_discount',i.gross_amount-(discounts->>i.id::text)::numeric) order by i.line_position),'[]')
      into eligible,gross,available,matched_lines from nuvora_private.commercial_lines(inv,selected_scope,preview) i;
    potential:=nuvora_private.configured_discount_amount(rule.discount_record,greatest(0,coalesce(available,0)));
    if rule.promotion_id is not null and not (promotion_details ? 'error') and potential=0 then
      if rule.coupon_id is null then
        if preview is null then
          delete from public.invoice_catalog_discounts where invoice_id=inv.id and discount_id=rule.id;
        end if;
        continue;
      end if;
      ignored_coupons:=array_append(ignored_coupons,rule.id);
    end if;
    signature:=md5(jsonb_build_array(context,matched_lines,inv.currency,rule.id,promotion_details,
      case when phase=2 then snapshots end)::text);
    -- Only store the IDs that matched this invoice. The versioned catalog audit retains the full rule.
    select jsonb_build_object(
      'branches',case when eligible is not null and selected_scope->'branches'<>'[]' then jsonb_build_array(inv.branch_id) else '[]'::jsonb end,
      'customers',case when eligible is not null and selected_scope->'customers'<>'[]' then jsonb_build_array(inv.customer_id) else '[]'::jsonb end,
      'services',case when selected_scope->'services'='[]' then '[]'::jsonb else coalesce(jsonb_agg(distinct m->>'service_id'),'[]') end,
      'categories',case when selected_scope->'categories'='[]' then '[]'::jsonb else coalesce(jsonb_agg(distinct m->>'category_id'),'[]') end,
      'lists',case when selected_scope->'lists'='[]' then '[]'::jsonb else coalesce(jsonb_agg(distinct m->>'assigned_list_id'),'[]') end)
      into matched_scope from jsonb_array_elements(matched_lines) m;
    allocation_by_line:='{}'::jsonb;
    approved:=rule.approval_signature is not distinct from signature and exists(
      select 1 from public.memberships m where m.laundry_id=inv.laundry_id and m.user_id=rule.authorized_by and m.active
        and nuvora_private.account_ready(m.user_id) and (m.role='owner' or (m.role='manager' and exists(
          select 1 from public.membership_branches a join public.branches b on (b.laundry_id,b.id)=(a.laundry_id,a.branch_id)
          where (a.laundry_id,a.user_id,a.branch_id)=(m.laundry_id,m.user_id,inv.branch_id) and b.active
        )))
    ) and not exists(select 1 from public.audit_log a where a.laundry_id=inv.laundry_id
      and a.occurred_at>rule.authorized_at and (
        (a.entity_id=rule.authorized_by and (a.action='staff_disabled' or (a.action='access_removed' and a.branch_id=inv.branch_id)))
        or (a.entity_id=inv.branch_id and a.action='branch_disabled')
      ));
    rule_state:=case when promotion_details ? 'error' then 'ineligible'
      when rule.promotion_id is null and rule.usage_mode='campaign' then 'ineligible'
      when not rule.active or asof<rule.starts_on or asof>rule.ends_on
        or gross is null or gross<rule.minimum_amount then 'ineligible'
      when rule.coupon_id is not null and potential=0 then 'no_balance'
      when potential>0 and (exclusive or (not rule.stackable and positive_count>0)) then 'incompatible'
      when rule.needs_approval and not approved then 'pending'
      else 'applied' end;
    if potential>0 and rule_state in ('applied','pending') then
      positive_count:=positive_count+1;
      exclusive:=exclusive or not rule.stackable;
    end if;
    amount:=0;
    if rule_state='applied' then
      amount:=potential;
      if amount>0 then
        running:=0;
        allocated:=0;
        for line in select i.id,i.gross_amount-(discounts->>i.id::text)::numeric as balance
          from nuvora_private.commercial_lines(inv,selected_scope,preview) i order by i.line_position loop
          running:=running+line.balance;
          portion:=round(amount*running/available,2)-allocated;
          allocated:=allocated+portion;
          allocation_by_line:=jsonb_set(allocation_by_line,array[line.id::text],to_jsonb(portion));
          discounts:=jsonb_set(discounts,array[line.id::text],to_jsonb((discounts->>line.id::text)::numeric+portion));
        end loop;
      end if;
    end if;
    if preview is null then
      update public.invoice_catalog_discounts set current_signature=signature,
      authorized_by=case when approved and rule_state='applied' then authorized_by end,
      authorized_at=case when approved and rule_state='applied' then authorized_at end,
      approval_signature=case when approved and rule_state='applied' then approval_signature end
      where invoice_id=inv.id and discount_id=rule.id;
    end if;
    select coalesce(jsonb_agg(m||jsonb_build_object('amount',coalesce((allocation_by_line->>(m->>'invoice_line_id'))::numeric,0))
      order by (m->>'position')::int),'[]') into matched_lines from jsonb_array_elements(matched_lines) m;
    snapshots:=snapshots||jsonb_build_array(jsonb_build_object(
      'id',rule.id,'code',rule.code,'name',rule.name,'kind',rule.kind,'value',rule.value,'amount',amount,
      'currency',inv.currency,'state',rule_state,'revision',rule.revision,'eligible_line_ids',eligible,
      'scope',(select jsonb_object_agg(key,value<>'[]'::jsonb) from jsonb_each(selected_scope)),
      'restrictions',matched_scope,'lines',matched_lines,
      'promotion',case when rule.promotion_id is not null then coalesce(promotion_details,'{}')||jsonb_build_object(
        'id',rule.promotion_id,'name',rule.promotion_name,'code',rule.promotion_code,'coupon_id',rule.coupon_id,'coupon_code',rule.coupon_code) end,
      'maximum',rule.maximum_amount,'minimum',rule.minimum_amount,'starts_on',rule.starts_on,'ends_on',rule.ends_on,
      'needs_approval',rule.needs_approval,'stackable',rule.stackable,'applied_by',rule.applied_by,
      'authorized_by',case when approved and rule_state='applied' then rule.authorized_by end,'authorized_at',case when approved and rule_state='applied' then rule.authorized_at end));
  end loop;
  end loop;
  if preview is null then
    update public.invoices set configured_discounts=nullif(snapshots,'[]') where id=inv.id;
  end if;
  return jsonb_build_object('discounts',discounts,'benefits',snapshots);
end $$;

create or replace function nuvora_private.apply_catalog_discounts(inv public.invoices, discounts jsonb)
returns jsonb language sql set search_path='' as $$
  select nuvora_private.evaluate_catalog_benefits(inv,discounts,null,null)->'discounts'
$$;

create function nuvora_private.commercial_tax(price numeric, rate numeric, included boolean)
returns numeric language sql immutable set search_path='' as $$
  select case when rate is null then 0 when included then price-round(price/(1+rate/100),2)
    else round(price*rate/100,2) end
$$;

create or replace function nuvora_private.reprice_draft(iid uuid) returns void language plpgsql set search_path='' as $$
declare inv public.invoices; g public.invoice_discounts;base numeric;general numeric;discounts jsonb;asof date:=(now() at time zone 'America/Santo_Domingo')::date;
begin
 select * into strict inv from public.invoices where id=iid and status='draft' for update;
 update public.invoice_discounts d set applied_amount=case when kind='fixed' then value else round(i.gross_amount*value/100,2) end
 from public.invoice_items i where d.invoice_id=iid and d.invoice_item_id=i.id;
 if exists(select from public.invoice_discounts d join public.invoice_items i on i.id=d.invoice_item_id
 where d.invoice_id=iid and (d.applied_amount>i.gross_amount or (d.kind='percent' and d.value>100))) then raise exception 'Descuento de línea excesivo'; end if;
 select sum(i.gross_amount-coalesce(d.applied_amount,0)) into base from public.invoice_items i left join public.invoice_discounts d on d.invoice_item_id=i.id where i.invoice_id=iid;
 select * into g from public.invoice_discounts where invoice_id=iid and invoice_item_id is null;
 general:=case when g.id is null then 0 when g.kind='fixed' then g.value else round(base*g.value/100,2) end;
 if general>base or (g.kind='percent' and g.value>100) then raise exception 'Descuento general excesivo'; end if;
 update public.invoice_discounts set applied_amount=general where id=g.id;
 with amounts as (
   select i.id,i.position,coalesce(d.applied_amount,0) ld,i.gross_amount-coalesce(d.applied_amount,0) remaining
   from public.invoice_items i left join public.invoice_discounts d on d.invoice_item_id=i.id where i.invoice_id=iid
 ), cumulative as (select a.*,sum(remaining) over(order by position) running from amounts a)
 select jsonb_object_agg(id::text,ld+coalesce(round(general*running/nullif(base,0),2)-round(general*(running-remaining)/nullif(base,0),2),0))
 into discounts from cumulative;
 discounts:=nuvora_private.apply_catalog_discounts(inv,discounts);
 if exists(select from public.invoice_items i join public.service_tax_rules r using(laundry_id,service_id) join public.taxes t on t.id=r.tax_id
 where i.invoice_id=iid and (not t.active or asof<t.effective_from or asof>t.effective_to)) then raise exception 'Impuesto fuera de vigencia'; end if;
 delete from public.invoice_item_taxes t using public.invoice_items i where t.invoice_item_id=i.id and i.invoice_id=iid;
 with split as (select i.*,(discounts->>i.id::text)::numeric discount from public.invoice_items i where i.invoice_id=iid),
 calc as (select s.*,coalesce(r.included,false) included,r.classification,t.rate,s.gross_amount-s.discount price
 from split s left join public.service_tax_rules r using(laundry_id,service_id) left join public.taxes t on t.id=r.tax_id),
 taxed as (select c.*,nuvora_private.commercial_tax(price,rate,included) tax from calc c)
 update public.invoice_items i set discount_amount=t.discount,tax_amount=t.tax,embedded_tax=case when t.included then t.tax else 0 end,
 taxable_amount=case when t.rate is null then 0 when t.included then t.price-t.tax else t.price end,
 total=t.price+case when t.included then 0 else t.tax end from taxed t where i.id=t.id;
 insert into public.invoice_item_taxes select i.id,t.id,coalesce(r.classification,'unconfigured'),t.code,t.name,t.rate,
 coalesce(r.included,false),i.taxable_amount,i.tax_amount from public.invoice_items i left join public.service_tax_rules r using(laundry_id,service_id)
 left join public.taxes t on t.id=r.tax_id where i.invoice_id=iid;
 update public.invoices set subtotal=s.subtotal,discount_total=s.discount,tax_total=s.tax,total=s.total,updated_at=now()
 from (select sum(gross_amount-embedded_tax) subtotal,sum(discount_amount) discount,sum(tax_amount) tax,sum(total) total from public.invoice_items where invoice_id=iid) s
 where id=iid;
end $$;

create function nuvora_private.simulate_catalog(shop uuid, branch uuid, customer uuid, lines jsonb, discounts uuid[], coupons text[])
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  inv public.invoices;
  service public.services;
  effective jsonb;
  item jsonb;
  quantity numeric;
  pos integer:=0;
  available_lines jsonb:='[]';
  unavailable_lines jsonb:='[]';
  choices jsonb:='[]';
  notices jsonb:='[]';
  zero_balances jsonb:='{}';
  chosen_discount public.catalog_discounts;
  coupon public.catalog_coupons;
  campaign public.catalog_promotions;
  requested_id uuid;
  requested_code text;
  assigned_list uuid;
  result jsonb;
  eligible jsonb;
  branch_name text;
  customer_name text;
  outputs jsonb;
  totals jsonb;
  evaluated_at timestamptz:=statement_timestamp();
  local_day date:=(evaluated_at at time zone 'America/Santo_Domingo')::date;
begin
  if auth.uid() is null or public.my_role(shop) is distinct from 'owner' then
    raise insufficient_privilege using message='La simulación está disponible para el propietario';
  end if;
  select b.name into branch_name from public.branches b
    where b.laundry_id=shop and b.id=branch and b.active and nuvora_private.branch_access(shop,b.id);
  if not found then raise insufficient_privilege using message='Sucursal no disponible'; end if;
  select c.name into customer_name from public.customers c
    where c.laundry_id=shop and c.id=customer and not c.archived;
  if not found then raise exception 'Cliente no disponible'; end if;
  if jsonb_typeof(lines) is distinct from 'array' or jsonb_array_length(lines) not between 1 and 50
    or coalesce(cardinality(discounts),0)>25 or coalesce(cardinality(coupons),0)>25 then
    raise exception 'Selecciona entre 1 y 50 líneas y hasta 25 beneficios de cada tipo';
  end if;
  inv.id:='00000000-0000-0000-0000-000000000000';
  inv.laundry_id:=shop;
  inv.branch_id:=branch;
  inv.customer_id:=customer;
  select currency into strict inv.currency from public.laundries where id=shop;
  select list_id into assigned_list from public.catalog_customer_lists where laundry_id=shop and customer_id=customer;
  for item in select value from jsonb_array_elements(lines) loop
    pos:=pos+1;
    if jsonb_typeof(item) is distinct from 'object' or jsonb_typeof(item->'quantity') is distinct from 'number'
      or item->>'service_id' is null then raise exception 'Servicio o cantidad inválidos'; end if;
    quantity:=(item->>'quantity')::numeric;
    select * into service from public.services where laundry_id=shop and id=(item->>'service_id')::uuid;
    if not found then raise exception 'Servicio no disponible'; end if;
    if quantity not between 0.01 and 9999 or quantity<>round(quantity,service.quantity_precision) then
      raise exception 'Cantidad inválida para %',service.name;
    end if;
    effective:=nuvora_private.catalog_price(shop,branch,customer,service.id,evaluated_at);
    if effective is null then
      unavailable_lines:=unavailable_lines||jsonb_build_array(jsonb_build_object('position',pos,'name',service.name,
        'reason',case when not service.active then 'El servicio está inactivo' else 'El servicio no está habilitado en esta sucursal' end));
      continue;
    end if;
    requested_id:=('00000000-0000-0000-0000-'||lpad(pos::text,12,'0'))::uuid;
    zero_balances:=jsonb_set(zero_balances,array[requested_id::text],'0'::jsonb);
    available_lines:=available_lines||jsonb_build_array(jsonb_build_object('id',requested_id,'position',pos,'name',service.name,
      'gross',round(quantity*(effective->>'price')::numeric,2),'base_price',service.price,'source',effective->>'source',
      'list_code',effective->>'list_code','context',jsonb_build_object('service_id',service.id,'category_id',service.category_id,
        'assigned_list_id',assigned_list,'unit_id',service.unit_id,'unit',service.unit,'quantity',quantity,'unit_price',effective->'price')));
  end loop;
  if unavailable_lines<>'[]' then return jsonb_build_object('unavailable',unavailable_lines); end if;

  select coalesce(jsonb_agg(jsonb_build_object('id',d.id,'name',d.name,'code',d.code,'needs_approval',d.needs_approval)
    order by d.name,d.code),'[]') into eligible
  from public.catalog_discounts d
  cross join lateral (select sum(l.gross_amount) gross
    from nuvora_private.commercial_lines(inv,nuvora_private.discount_scope(shop,d.id),available_lines) l) scope
  where d.laundry_id=shop and d.active and d.usage_mode in ('manual','both') and scope.gross>=d.minimum_amount
    and (d.starts_on is null or d.starts_on<=local_day) and (d.ends_on is null or d.ends_on>=local_day);

  for requested_id in select distinct unnest(discounts) loop
    select * into chosen_discount from public.catalog_discounts where laundry_id=shop and id=requested_id;
    if not found then raise exception 'Descuento no disponible'; end if;
    choices:=choices||jsonb_build_array(jsonb_build_object('discount_id',chosen_discount.id));
  end loop;
  for requested_code in select distinct upper(btrim(v)) from unnest(coupons) v order by 1 loop
    if requested_code is null or requested_code !~ '^[A-Z0-9][A-Z0-9_-]{2,31}$' then raise exception 'Código de cupón inválido'; end if;
    select c.* into coupon from public.catalog_coupons c where c.laundry_id=shop and c.code=requested_code;
    if not found then
      notices:=notices||jsonb_build_array(jsonb_build_object('name',requested_code,'reason','El cupón no existe'));
      continue;
    end if;
    select * into strict campaign from public.catalog_promotions p where p.laundry_id=shop and p.id=coupon.promotion_id;
    if exists(select 1 from jsonb_array_elements(choices) x where x->>'discount_id'=campaign.discount_id::text) then
      notices:=notices||jsonb_build_array(jsonb_build_object('name',requested_code,'reason','El beneficio ya está seleccionado'));
      continue;
    end if;
    result:=nuvora_private.evaluate_campaign(inv,campaign.id,coupon.id,zero_balances,evaluated_at,available_lines);
    if result ? 'error' then
      notices:=notices||jsonb_build_array(jsonb_build_object('name',requested_code,'reason',result->>'error'));
      continue;
    end if;
    choices:=choices||jsonb_build_array(jsonb_build_object('discount_id',campaign.discount_id,'promotion_id',campaign.id,'coupon_id',coupon.id));
  end loop;
  result:=nuvora_private.evaluate_catalog_benefits(inv,zero_balances,available_lines,choices);

  select notices||coalesce(jsonb_agg(jsonb_build_object('name',promotion.name,'reason',
    coalesce(p.value->>'error',case when (p.value->>'benefit')::numeric=0 then 'No queda saldo elegible'
      else 'El beneficio es incompatible o ya se aplicó una condición con prioridad' end))
    order by p.priority desc,p.code),'[]')
  into notices
  from nuvora_private.ranked_campaigns(inv,result->'discounts',evaluated_at,available_lines) p
  join public.catalog_promotions promotion on (promotion.laundry_id,promotion.id)=(shop,p.id)
  where p.id::text not in (select b->'promotion'->>'id' from jsonb_array_elements(result->'benefits') b where b->'promotion'->>'id' is not null)
    and (promotion.minimum_quantity>0 or promotion.first_purchase or exists(
      select 1 from nuvora_private.commercial_lines(inv,nuvora_private.discount_scope(shop,p.discount_id),available_lines)));

  if exists(select 1 from jsonb_array_elements(available_lines) l
    join public.service_tax_rules r on (r.laundry_id,r.service_id)=(shop,(l->'context'->>'service_id')::uuid)
    join public.taxes t on t.id=r.tax_id
    where not t.active or local_day<t.effective_from or local_day>t.effective_to) then
    raise exception 'Impuesto fuera de vigencia';
  end if;
  with priced as (
    select l,(l->>'gross')::numeric gross,(result->'discounts'->>(l->>'id'))::numeric discount,
      coalesce(r.included,false) included,t.rate,t.name tax_name
    from jsonb_array_elements(available_lines) l
    left join public.service_tax_rules r on (r.laundry_id,r.service_id)=(shop,(l->'context'->>'service_id')::uuid)
    left join public.taxes t on t.id=r.tax_id
  ), taxed as (
    select *,nuvora_private.commercial_tax(gross-discount,rate,included) tax from priced
  )
  select jsonb_agg((l-'id'-'context')||jsonb_build_object('unit',l->'context'->'unit','quantity',l->'context'->'quantity',
    'unit_price',l->'context'->'unit_price','discount',discount,'tax',tax,'tax_name',tax_name,'tax_rate',rate,'included',included,
    'total',gross-discount+case when included then 0 else tax end) order by (l->>'position')::integer),
    jsonb_build_object('subtotal',sum(gross-case when included then tax else 0 end),'discount',sum(discount),
      'tax',sum(tax),'total',sum(gross-discount+case when included then 0 else tax end))
  into outputs,totals from taxed;

  return jsonb_build_object('lines',outputs,'totals',totals,'currency',inv.currency,'branch',branch_name,'customer',customer_name,
    'eligible',eligible,'notices',notices,'benefits',(
      select coalesce(jsonb_agg(jsonb_build_object('code',b->'code','name',b->'name','revision',b->'revision','state',b->'state',
        'amount',b->'amount','promotion',b->'promotion'->>'name','coupon',b->'promotion'->>'coupon_code',
        'reason',coalesce(b->'promotion'->>'error',case b->>'state' when 'ineligible' then 'No cumple la vigencia, el alcance o el mínimo' when 'incompatible' then 'No se acumula con los beneficios seleccionados' when 'pending' then 'Requiere autorización en Facturación' when 'no_balance' then 'No queda saldo elegible' end),'allocations',(
          select coalesce(jsonb_agg(jsonb_build_object('position',l->'position','amount',l->'amount')),'[]') from jsonb_array_elements(b->'lines') l
        ))),'[]') from jsonb_array_elements(result->'benefits') b
    ));
end $$;

create function public.simulate_catalog(shop uuid, branch uuid, customer uuid, lines jsonb, discounts uuid[], coupons text[])
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.simulate_catalog(shop,branch,customer,lines,discounts,coupons)
$$;

revoke all on function nuvora_private.commercial_lines(public.invoices,jsonb,jsonb),
  nuvora_private.evaluate_campaign(public.invoices,uuid,uuid,jsonb,timestamptz,jsonb),
  nuvora_private.ranked_campaigns(public.invoices,jsonb,timestamptz,jsonb),
  nuvora_private.evaluate_catalog_benefits(public.invoices,jsonb,jsonb,jsonb),
  nuvora_private.commercial_tax(numeric,numeric,boolean),
  nuvora_private.simulate_catalog(uuid,uuid,uuid,jsonb,uuid[],text[]),
  public.simulate_catalog(uuid,uuid,uuid,jsonb,uuid[],text[]) from public,anon,authenticated;
grant execute on function nuvora_private.simulate_catalog(uuid,uuid,uuid,jsonb,uuid[],text[]),
  public.simulate_catalog(uuid,uuid,uuid,jsonb,uuid[],text[]) to authenticated;
create function nuvora_private.catalog_service_detail(shop uuid, service uuid, history_offset integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  entry public.services;
  day date:=(statement_timestamp() at time zone 'America/Santo_Domingo')::date;
  result jsonb;
begin
  if auth.uid() is null or public.my_role(shop) is distinct from 'owner' then raise insufficient_privilege; end if;
  if history_offset is null or history_offset<0 then raise exception 'Página inválida'; end if;
  select * into entry from public.services s where s.laundry_id=shop and s.id=service;
  if not found then raise exception 'Servicio no disponible'; end if;
  with related_discounts as materialized (
    select d.id,d.code,d.name,d.usage_mode,d.active,d.starts_on,d.ends_on,d.needs_approval,d.minimum_amount,scope.value
    from public.catalog_discounts d
    cross join lateral (select nuvora_private.discount_scope(shop,d.id) value) scope
    where d.laundry_id=shop
      and (scope.value->'services'='[]' or (scope.value->'services') ? service::text)
      and (scope.value->'categories'='[]' or (scope.value->'categories') ? entry.category_id::text)
  ), applicable_rates as materialized (
    select r.price,r.valid_from,r.valid_until,coalesce(b.name,'Todas las sucursales') branch,l.name list,
      case when r.valid_from>day then 'Futura' else 'Vigente' end status
    from public.catalog_price_rates r
    left join public.branches b on (b.laundry_id,b.id)=(shop,r.branch_id)
    left join public.catalog_price_lists l on (l.laundry_id,l.id)=(shop,r.list_id)
    where r.laundry_id=shop and r.service_id=service and r.active and (r.valid_until is null or r.valid_until>=day)
      and (b.id is null or b.active) and (l.id is null or l.active)
  ), events as (
    select h.audit_id,h.previous_price,h.new_price,h.reason,a.occurred_at
    from public.catalog_price_history h join public.audit_log a on a.id=h.audit_id
    where h.laundry_id=shop and h.service_id=service
    union all
    select a.id,null,null,case a.action when 'service_created' then 'Servicio creado'
      when 'service_enabled' then 'Servicio activado' when 'service_disabled' then 'Servicio desactivado'
      else 'Datos del servicio actualizados' end,a.occurred_at
    from public.audit_log a where a.laundry_id=shop and a.entity_id=service
      and a.action in ('service_created','service_edited','service_enabled','service_disabled')
  ), changes as (
    select * from events order by audit_id desc offset history_offset limit 11
  )
  select jsonb_build_object(
    'branches',coalesce((select jsonb_agg(b.name order by b.name) from public.branches b where b.laundry_id=shop and b.active and (
      entry.available_everywhere or exists(select 1 from public.catalog_service_branches x
        where x.laundry_id=shop and x.service_id=service and x.branch_id=b.id))),'[]'),
    'rates',coalesce((select jsonb_agg(to_jsonb(r) order by r.valid_from,r.branch,r.list) from applicable_rates r),'[]'),
    'lists',coalesce((select jsonb_agg(list order by list) from (
      select r.list from applicable_rates r where r.list is not null
      union
      select l.name from public.catalog_price_lists l join related_discounts d on (d.value->'lists') ? l.id::text where l.laundry_id=shop
    ) names),'[]'),
    'discounts',coalesce((select jsonb_agg(jsonb_build_object('code',d.code,'name',d.name,'mode',d.usage_mode,
      'status',case when not d.active then 'Inactivo' when d.starts_on>day then 'Futuro' when d.ends_on<day then 'Vencido' else 'Vigente' end,
      'restrictions',array_remove(array[
        case when d.value->'services'<>'[]' then 'Servicios' end,case when d.value->'categories'<>'[]' then 'Categorías' end,
        case when d.value->'branches'<>'[]' then 'Sucursales' end,case when d.value->'customers'<>'[]' then 'Clientes' end,
        case when d.value->'lists'<>'[]' then 'Listas de precios' end,case when d.minimum_amount>0 then 'Compra mínima' end,
        case when d.needs_approval then 'Autorización' end],null)) order by d.name,d.code) from related_discounts d),'[]'),
    'campaigns',coalesce((select jsonb_agg(jsonb_build_object('code',p.code,'name',p.name,'mode',p.mode,'starts_on',p.starts_on,
      'ends_on',p.ends_on,'status',case when p.status='finished' then 'Finalizada' when p.status<>'active' or not d.active or d.usage_mode='manual' then 'Inactiva'
      when greatest(p.starts_on,d.starts_on)>day then 'Futura' when least(p.ends_on,d.ends_on)<day then 'Vencida' else 'En periodo de vigencia' end,
      'conditions',array_remove(array[case when p.first_purchase then 'Primera compra' end,
        case when p.minimum_quantity>0 then 'Cantidad mínima' end,case when p.minimum_amount>0 then 'Compra mínima' end,
        case when p.total_limit is not null or p.customer_limit is not null then 'Límite de usos' end,
        case when p.starts_at is not null or cardinality(p.weekdays)<7 then 'Días u horario' end,
        case when p.mode='coupon' then 'Requiere cupón' end],null)) order by p.priority desc,p.code)
      from public.catalog_promotions p join related_discounts d on d.id=p.discount_id where p.laundry_id=shop),'[]'),
    'history',coalesce((select jsonb_agg(to_jsonb(c)-'audit_id' order by c.audit_id desc) from changes c),'[]')
  ) into result;
  return result;
end $$;

create function public.catalog_service_detail(shop uuid, service uuid, history_offset integer)
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.catalog_service_detail(shop,service,history_offset)
$$;

revoke all on function nuvora_private.catalog_service_detail(uuid,uuid,integer),
  public.catalog_service_detail(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function nuvora_private.catalog_service_detail(uuid,uuid,integer),
  public.catalog_service_detail(uuid,uuid,integer) to authenticated;
