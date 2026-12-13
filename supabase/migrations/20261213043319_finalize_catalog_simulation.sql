-- Keep the real invoice repricing entry point and pass one explicit instant for each simulation.
create function nuvora_private.evaluate_catalog_benefits(inv public.invoices, discounts jsonb, preview jsonb, selections jsonb, evaluated_at timestamptz) returns jsonb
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
  asof date:=(evaluated_at at time zone 'America/Santo_Domingo')::date;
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
      -- Excluded selections cannot reserve a discount or block unrelated promotions.
      -- An otherwise valid zero-balance coupon still reserves its own rule, as in a draft.
      select coalesce(array_agg((b->>'id')::uuid),'{}'),
        count(*) filter(where b->>'state' in ('applied','pending')),
        coalesce(bool_or(not (b->>'stackable')::boolean) filter(where b->>'state' in ('applied','pending')),false)
      into taken,explicit_count,explicit_exclusive
      from jsonb_array_elements(snapshots) b
      where b->>'state' in ('applied','pending','no_balance');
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

create or replace function nuvora_private.evaluate_catalog_benefits(inv public.invoices, discounts jsonb, preview jsonb, selections jsonb)
returns jsonb language sql set search_path='' as $$
  select nuvora_private.evaluate_catalog_benefits(inv,discounts,preview,selections,clock_timestamp())
$$;

revoke all on function nuvora_private.evaluate_catalog_benefits(public.invoices,jsonb,jsonb,jsonb,timestamptz)
  from public,anon,authenticated;

create or replace function nuvora_private.simulate_catalog(shop uuid, branch uuid, customer uuid, lines jsonb, discounts uuid[], coupons text[])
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
  if jsonb_typeof(lines) is distinct from 'array' or jsonb_array_length(lines) not between 1 and 30
    or coalesce(cardinality(discounts),0)>25 or coalesce(cardinality(coupons),0)>25 then
    raise exception 'Selecciona entre 1 y 30 líneas y hasta 25 beneficios de cada tipo';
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
    if not exists(select 1 from jsonb_array_elements(eligible) e where e->>'id'=chosen_discount.id::text) then
      notices:=notices||jsonb_build_array(jsonb_build_object('name',chosen_discount.name,'selection_excluded',true,
        'reason',case when chosen_discount.usage_mode='campaign' then 'El descuento solo se aplica mediante una promoción o un cupón'
          else 'No cumple la vigencia, el alcance o el mínimo' end));
      continue;
    end if;
    choices:=choices||jsonb_build_array(jsonb_build_object('discount_id',chosen_discount.id));
  end loop;
  for requested_code in select distinct upper(btrim(v)) from unnest(coupons) v order by 1 loop
    if requested_code is null or requested_code !~ '^[A-Z0-9][A-Z0-9_-]{2,31}$' then raise exception 'Código de cupón inválido'; end if;
    select c.* into coupon from public.catalog_coupons c where c.laundry_id=shop and c.code=requested_code;
    if not found then
      notices:=notices||jsonb_build_array(jsonb_build_object('name',requested_code,'selection_excluded',true,'reason','El cupón no existe'));
      continue;
    end if;
    select * into strict campaign from public.catalog_promotions p where p.laundry_id=shop and p.id=coupon.promotion_id;
    if exists(select 1 from jsonb_array_elements(choices) x where x->>'discount_id'=campaign.discount_id::text) then
      notices:=notices||jsonb_build_array(jsonb_build_object('name',requested_code,'selection_excluded',true,'reason','El beneficio ya está seleccionado'));
      continue;
    end if;
    result:=nuvora_private.evaluate_campaign(inv,campaign.id,coupon.id,zero_balances,evaluated_at,available_lines);
    if result ? 'error' then
      notices:=notices||jsonb_build_array(jsonb_build_object('name',requested_code,'selection_excluded',true,'reason',result->>'error'));
      continue;
    end if;
    choices:=choices||jsonb_build_array(jsonb_build_object('discount_id',campaign.discount_id,'promotion_id',campaign.id,'coupon_id',coupon.id));
  end loop;
  result:=nuvora_private.evaluate_catalog_benefits(inv,zero_balances,available_lines,choices,evaluated_at);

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
