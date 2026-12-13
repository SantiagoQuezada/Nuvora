alter table public.catalog_discounts add column usage_mode text not null default 'manual'
  check(usage_mode in ('manual','campaign','both'));

-- Preserve the previous reservation for every discount that had been linked to a campaign.
update public.catalog_discounts d set usage_mode='campaign'
where exists(select 1 from public.catalog_promotions p where (p.laundry_id,p.discount_id)=(d.laundry_id,d.id));

alter table public.catalog_promotions add column target_unit_id uuid,
  add foreign key(laundry_id,target_unit_id) references public.catalog_units(laundry_id,id),
  add check(target_unit_id is null or minimum_quantity>0);
create index on public.catalog_promotions(laundry_id,target_unit_id);

create function nuvora_private.campaign_commercial_state(
  p public.catalog_promotions,d public.catalog_discounts,c public.catalog_coupons,uses bigint,coupon_uses bigint,evaluated_at timestamptz
) returns text language plpgsql stable set search_path='' as $$
declare
  local_time timestamp:=evaluated_at at time zone 'America/Santo_Domingo';
  local_day date:=local_time::date;
  campaign_day date:=local_day;
begin
  if p.status='finished' then return 'finished'; end if;
  if p.status<>'active' or (c.id is not null and not c.active) then return 'inactive'; end if;
  if not d.active then return 'discount_inactive'; end if;
  if d.usage_mode='manual' then return 'manual_only'; end if;
  if p.starts_at>p.ends_at and local_time::time<p.ends_at then campaign_day:=local_day-1; end if;
  if campaign_day<p.starts_on or local_day<d.starts_on or local_day<c.starts_on then return 'future'; end if;
  if campaign_day>p.ends_on or local_day>d.ends_on or local_day>c.ends_on then return 'expired'; end if;
  if uses>=p.total_limit or coupon_uses>=c.usage_limit then return 'exhausted'; end if;
  if not (extract(isodow from campaign_day)::smallint=any(p.weekdays)) or
    (p.starts_at is not null and not (case when p.starts_at<p.ends_at
      then local_time::time>=p.starts_at and local_time::time<p.ends_at
      else local_time::time>=p.starts_at or local_time::time<p.ends_at end)) then return 'off_hours'; end if;
  return 'active';
end $$;
revoke all on function nuvora_private.campaign_commercial_state(public.catalog_promotions,public.catalog_discounts,public.catalog_coupons,bigint,bigint,timestamptz)
  from public,anon,authenticated;

create or replace function nuvora_private.manage_catalog_discount(shop uuid, operation text, selected uuid, fields jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  old_row public.catalog_discounts;
  old_snapshot jsonb;
  new_snapshot jsonb;
  audit_key bigint;
  row_id uuid;
  code_value text;
  relation text;
  scope jsonb;
  event text;
  amount_key text;
begin
  if public.my_role(shop) is distinct from 'owner'::public.staff_role then
    raise insufficient_privilege using message='Solo el propietario administra los descuentos';
  end if;
  if operation='list' then
    return (select coalesce(jsonb_agg(to_jsonb(d)||jsonb_build_object('scope',nuvora_private.discount_scope(shop,d.id)) order by d.name,d.code),'[]')
      from public.catalog_discounts d where d.laundry_id=shop);
  end if;
  if operation is null or operation not in ('save','duplicate','toggle') or (selected is null and operation<>'save') then
    raise exception 'Acción de descuento inválida';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
  if selected is not null then
    select * into old_row from public.catalog_discounts where laundry_id=shop and id=selected for update;
    if not found then raise exception 'Descuento no disponible'; end if;
    if old_row.revision is distinct from (fields->>'revision')::integer then
      raise exception 'El descuento cambió. Actualiza la página antes de guardar';
    end if;
    old_snapshot:=to_jsonb(old_row)||jsonb_build_object('scope',nuvora_private.discount_scope(shop,selected));
  end if;
  if operation='toggle' then
    if old_row.active then event:='catalog_discount_disabled'; else event:='catalog_discount_enabled'; end if;
    update public.catalog_discounts set active=not active,revision=revision+1,updated_at=clock_timestamp() where id=selected;
    row_id:=selected;
  else
  if operation='duplicate' then
    scope:=nuvora_private.discount_scope(shop,selected);
    fields:=to_jsonb(old_row)||jsonb_build_object('name',left(old_row.name,92)||' (copia)','active',false);
    selected:=null;
  else
    scope:=fields->'scope';
  end if;
  foreach amount_key in array array['value','maximum_amount','minimum_amount'] loop
    if (amount_key='value' or fields->>amount_key is not null)
      and coalesce(fields->>amount_key,'') !~ '^[0-9]{1,12}(\.[0-9]{1,2})?$' then
      raise exception 'Los importes deben tener hasta dos decimales';
    end if;
  end loop;
  if jsonb_typeof(scope) is distinct from 'object' then raise exception 'Alcance de descuento inválido'; end if;
  if selected is null then
    select 'DSC-'||lpad((n+1)::text,greatest(5,length((n+1)::text)),'0') into code_value
    from (select coalesce(max(substring(code from 5)::bigint),0) n from public.catalog_discounts where laundry_id=shop) previous;
    insert into public.catalog_discounts(laundry_id,code,name,description,kind,value,maximum_amount,minimum_amount,starts_on,ends_on,needs_approval,stackable,active,usage_mode)
      values(shop,code_value,btrim(fields->>'name'),nullif(btrim(fields->>'description'),''),
        fields->>'kind',(fields->>'value')::numeric,(fields->>'maximum_amount')::numeric,coalesce((fields->>'minimum_amount')::numeric,0),
        (fields->>'starts_on')::date,(fields->>'ends_on')::date,(fields->>'needs_approval')::boolean,(fields->>'stackable')::boolean,(fields->>'active')::boolean,coalesce(fields->>'usage_mode','manual'))
      returning id into row_id;
    event:='catalog_discount_created';
  else
    update public.catalog_discounts set name=btrim(fields->>'name'),description=nullif(btrim(fields->>'description'),''),
      kind=fields->>'kind',value=(fields->>'value')::numeric,maximum_amount=(fields->>'maximum_amount')::numeric,
      minimum_amount=coalesce((fields->>'minimum_amount')::numeric,0),starts_on=(fields->>'starts_on')::date,ends_on=(fields->>'ends_on')::date,
      needs_approval=(fields->>'needs_approval')::boolean,stackable=(fields->>'stackable')::boolean,active=(fields->>'active')::boolean,
      usage_mode=coalesce(fields->>'usage_mode',old_row.usage_mode),
      revision=revision+1,updated_at=clock_timestamp() where id=selected returning id into row_id;
    event:='catalog_discount_changed';
  end if;
  foreach relation in array array['services','categories','branches','customers','lists'] loop
    if jsonb_typeof(scope->relation) is distinct from 'array' or jsonb_array_length(scope->relation)>500 then
      raise exception 'Selecciona hasta 500 registros por tipo de alcance';
    end if;
    execute format('delete from public.catalog_discount_%I where laundry_id=$1 and discount_id=$2',relation) using shop,row_id;
    execute format('insert into public.catalog_discount_%I(laundry_id,discount_id,target_id)
      select distinct $1,$2,value::uuid from jsonb_array_elements_text($3)',relation) using shop,row_id,scope->relation;
  end loop;
  end if;
  select to_jsonb(d)||jsonb_build_object('scope',nuvora_private.discount_scope(shop,row_id))
    into strict new_snapshot from public.catalog_discounts d where id=row_id;
  insert into public.audit_log(laundry_id,actor_id,action,entity_id) values(shop,auth.uid(),event,row_id) returning id into audit_key;
  insert into public.catalog_discount_history(audit_id,laundry_id,discount_id,previous,after_snapshot)
    values(audit_key,shop,row_id,case when event<>'catalog_discount_created' then old_snapshot end,new_snapshot);
  return to_jsonb(row_id);
exception when foreign_key_violation then
  raise exception 'El alcance contiene registros que no pertenecen a esta lavandería';
end $$;

create or replace function nuvora_private.manage_catalog_campaign(shop uuid, entity text, operation text, selected uuid, fields jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  p public.catalog_promotions;
  c public.catalog_coupons;
  campaign public.catalog_promotions;
  row_id uuid;
  code_value text;
  discount_key uuid;
  campaign_key uuid;
  from_day date;
  to_day date;
  days smallint[];
  unit_key uuid;
  unit_precision smallint;
  min_quantity numeric;
begin
  if public.my_role(shop) is distinct from 'owner'::public.staff_role then
    raise insufficient_privilege using message='Solo el propietario administra campañas y cupones';
  end if;
  if operation='list' then
    if entity='promotion' then
      return (select coalesce(jsonb_agg(to_jsonb(promo)||jsonb_build_object('uses',r.uses,'discounted',r.amount,
        'commercial_state',nuvora_private.campaign_commercial_state(promo,d,null,r.uses,0,clock_timestamp()),
        'discount_usage_mode',d.usage_mode,'discount_name',d.name,'discount_code',d.code,'discount_kind',d.kind,'discount_value',d.value,'discount_maximum',d.maximum_amount)
        order by promo.priority desc,promo.code),'[]') from public.catalog_promotions promo
        join public.catalog_discounts d on (d.laundry_id,d.id)=(shop,promo.discount_id)
        cross join lateral (select count(*) filter(where reversed_at is null) uses,coalesce(sum(amount) filter(where reversed_at is null),0) amount
          from public.promotion_redemptions where laundry_id=shop and promotion_id=promo.id) r where promo.laundry_id=shop);
    elsif entity='coupon' then
      return (select coalesce(jsonb_agg(to_jsonb(cp)||jsonb_build_object('uses',r.uses,'discounted',r.amount,
        'commercial_state',nuvora_private.campaign_commercial_state(promo,d,cp,r.campaign_uses,r.uses,clock_timestamp()),
        'promotion_name',promo.name,'promotion_status',promo.status,'campaign_start',promo.starts_on,'campaign_end',promo.ends_on,'campaign_limit',promo.total_limit,'campaign_uses',r.campaign_uses) order by cp.code),'[]')
        from public.catalog_coupons cp join public.catalog_promotions promo on (promo.laundry_id,promo.id)=(shop,cp.promotion_id)
        join public.catalog_discounts d on (d.laundry_id,d.id)=(shop,promo.discount_id)
        cross join lateral (select count(*) filter(where coupon_id=cp.id and reversed_at is null) uses,
          coalesce(sum(amount) filter(where coupon_id=cp.id and reversed_at is null),0) amount,
          count(*) filter(where reversed_at is null) campaign_uses
          from public.promotion_redemptions where laundry_id=shop and promotion_id=promo.id) r where cp.laundry_id=shop);
    end if;
  elsif operation='history' and entity in ('promotion','coupon') then
    return (select coalesce(jsonb_agg(to_jsonb(page) order by page.redeemed_at desc,page.invoice_id),'[]') from (
      select r.invoice_id,i.invoice_number,r.redeemed_at,r.reversed_at,r.amount,r.currency,r.snapshot->'promotion'->>'coupon_code' coupon_code
      from public.promotion_redemptions r join public.invoices i on i.id=r.invoice_id
      where r.laundry_id=shop and (case when entity='promotion' then r.promotion_id else r.coupon_id end)=selected
      order by r.redeemed_at desc,r.invoice_id limit 21 offset greatest(0,least(coalesce((fields->>'page')::int,0),100000))*20
    ) page);
  end if;
  if operation is null or operation not in ('save','duplicate','toggle','finish') then raise exception 'Acción comercial inválida'; end if;
  perform nuvora_private.lock_billing_ledger(shop);
  perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
  if entity='promotion' then
    if selected is not null then
      select * into p from public.catalog_promotions where laundry_id=shop and id=selected for update;
      if not found or p.revision is distinct from (fields->>'revision')::int then raise exception 'La campaña cambió. Actualiza la pantalla'; end if;
    elsif operation<>'save' then raise exception 'Selecciona una campaña';
    end if;
    if operation='duplicate' then
      fields:=to_jsonb(p)||jsonb_build_object('name',left(p.name,92)||' (copia)','status','inactive');
      selected:=null;
    elsif p.status='finished' then raise exception 'La campaña ya está finalizada';
    end if;
    if operation in ('toggle','finish') then
      update public.catalog_promotions set status=case when operation='finish' then 'finished' when p.status='active' then 'inactive' else 'active' end,
        revision=revision+1,updated_at=clock_timestamp() where id=selected returning id into row_id;
    else
      discount_key:=(fields->>'discount_id')::uuid;
      if not exists(select 1 from public.catalog_discounts where laundry_id=shop and id=discount_key) then raise exception 'Selecciona un descuento de la lavandería'; end if;
      if selected is not null and (discount_key is distinct from p.discount_id or (fields->>'mode') is distinct from p.mode) then
        raise exception 'Duplica la campaña para cambiar el descuento o la modalidad';
      end if;
      from_day:=(fields->>'starts_on')::date; to_day:=(fields->>'ends_on')::date;
      if exists(select 1 from public.catalog_coupons where laundry_id=shop and promotion_id=selected
        and (starts_on<from_day or ends_on>to_day)) then raise exception 'Ajusta antes las vigencias de los cupones de esta campaña'; end if;
      if jsonb_typeof(fields->'weekdays') is distinct from 'array' or jsonb_array_length(fields->'weekdays') not between 1 and 7 then
        raise exception 'Selecciona los días de vigencia';
      end if;
      select array_agg(distinct item::smallint order by item::smallint) into days from jsonb_array_elements_text(fields->'weekdays') item;
      unit_key:=case when fields ? 'target_unit_id' then (fields->>'target_unit_id')::uuid else p.target_unit_id end;
      min_quantity:=coalesce((fields->>'minimum_quantity')::numeric,0);
      if unit_key is not null then
        select decimal_places into unit_precision from public.catalog_units
          where laundry_id=shop and id=unit_key and (active or id=p.target_unit_id);
        if not found then raise exception 'Selecciona una unidad del Catálogo'; end if;
        if min_quantity<=0 or min_quantity<>round(min_quantity,unit_precision) then
          raise exception 'La cantidad mínima debe respetar la precisión de la unidad';
        end if;
      end if;
      insert into public.catalog_promotions(id,laundry_id,discount_id,name,description,mode,starts_on,ends_on,weekdays,starts_at,ends_at,
        minimum_amount,minimum_quantity,first_purchase,total_limit,customer_limit,priority,status,target_unit_id)
      values(coalesce(selected,gen_random_uuid()),shop,discount_key,btrim(fields->>'name'),nullif(btrim(fields->>'description'),''),
        fields->>'mode',from_day,to_day,days,(fields->>'starts_at')::time,(fields->>'ends_at')::time,
        coalesce((fields->>'minimum_amount')::numeric,0),min_quantity,coalesce((fields->>'first_purchase')::boolean,false),
        (fields->>'total_limit')::int,(fields->>'customer_limit')::int,coalesce((fields->>'priority')::int,0),
        case when fields->>'status'='active' then 'active' else 'inactive' end,unit_key)
      on conflict(id) do update set name=excluded.name,description=excluded.description,starts_on=excluded.starts_on,ends_on=excluded.ends_on,
        weekdays=excluded.weekdays,starts_at=excluded.starts_at,ends_at=excluded.ends_at,minimum_amount=excluded.minimum_amount,
        minimum_quantity=excluded.minimum_quantity,target_unit_id=excluded.target_unit_id,first_purchase=excluded.first_purchase,total_limit=excluded.total_limit,
        customer_limit=excluded.customer_limit,priority=excluded.priority,status=excluded.status,
        revision=catalog_promotions.revision+1,updated_at=clock_timestamp() returning id into row_id;
    end if;
  elsif entity='coupon' and operation in ('save','toggle') then
    if selected is not null then
      select * into c from public.catalog_coupons where laundry_id=shop and id=selected for update;
      if not found or c.revision is distinct from (fields->>'revision')::int then raise exception 'El cupón cambió. Actualiza la pantalla'; end if;
    end if;
    if operation='toggle' then
      if selected is null then raise exception 'Selecciona un cupón'; end if;
      update public.catalog_coupons set active=not active,revision=revision+1,updated_at=clock_timestamp() where id=selected returning id into row_id;
    else
      campaign_key:=(fields->>'promotion_id')::uuid;
      select * into campaign from public.catalog_promotions where laundry_id=shop and id=campaign_key and mode='coupon' and status<>'finished';
      if not found or (c.id is not null and c.promotion_id<>campaign_key) then raise exception 'Selecciona una campaña por cupón disponible'; end if;
      from_day:=(fields->>'starts_on')::date; to_day:=(fields->>'ends_on')::date;
      if from_day<campaign.starts_on or from_day>campaign.ends_on or to_day<campaign.starts_on or to_day>campaign.ends_on then
        raise exception 'La vigencia del cupón debe quedar dentro de la campaña';
      end if;
      code_value:=coalesce(c.code,nullif(upper(btrim(fields->>'code')),''),'CUP-'||upper(left(replace(gen_random_uuid()::text,'-',''),16)));
      if c.id is not null and nullif(upper(btrim(fields->>'code')),'') is distinct from c.code then
        raise exception 'El código de un cupón existente es permanente';
      end if;
      insert into public.catalog_coupons(id,laundry_id,promotion_id,customer_id,code,starts_on,ends_on,usage_limit,active)
      values(coalesce(selected,gen_random_uuid()),shop,campaign_key,(fields->>'customer_id')::uuid,code_value,from_day,to_day,
        (fields->>'usage_limit')::int,coalesce((fields->>'active')::boolean,true))
      on conflict(id) do update set customer_id=excluded.customer_id,starts_on=excluded.starts_on,ends_on=excluded.ends_on,
        usage_limit=excluded.usage_limit,active=excluded.active,revision=catalog_coupons.revision+1,updated_at=clock_timestamp()
      returning id into row_id;
    end if;
  else raise exception 'Operación comercial inválida';
  end if;
  perform nuvora_private.append_audit(shop,null,auth.uid(),case when entity='promotion' then 'promotion_changed' else 'coupon_changed' end,row_id);
  return to_jsonb(row_id);
exception when unique_violation then raise exception 'Ya existe un código igual en la lavandería';
end $$;

create or replace function nuvora_private.campaign_eligibility(inv public.invoices, promotion uuid, coupon uuid, balances jsonb, evaluated_at timestamptz)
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
    into amount,eligible_balance from nuvora_private.catalog_discount_lines(inv,scope) l;
  if amount is null or amount<greatest(d.minimum_amount,p.minimum_amount) then
    return '{"error":"La compra no cumple los servicios, el alcance o el importe mínimo de la campaña"}';
  end if;
  if p.minimum_quantity>0 then
    if p.target_unit_id is null then
      select max(units.quantity) into quantity from (
        select sum(i.quantity) quantity from nuvora_private.catalog_discount_lines(inv,scope) l
        join public.invoice_items i on i.id=l.id group by lower(btrim(i.unit_snapshot))
      ) units;
    else
      -- Only an explicitly captured historical unit identifies a line for a targeted promotion.
      select sum(i.quantity) into quantity from nuvora_private.catalog_discount_lines(inv,scope) l
        join public.invoice_items i on i.id=l.id
        join public.order_items o on (o.laundry_id,o.order_id,o.position)=(i.laundry_id,i.order_id,i.order_position)
        where o.commercial_price->>'unit_id'=p.target_unit_id::text;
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

create or replace function nuvora_private.checked_catalog_price(shop uuid, branch uuid, customer uuid, service public.services, line jsonb)
returns jsonb language plpgsql set search_path='' as $$
declare
  effective jsonb:=nuvora_private.catalog_price(shop,branch,customer,service.id,statement_timestamp());
begin
  if effective is null then raise exception 'Servicio no disponible en la sucursal'; end if;
  if line ?| array['price','unit_price','total'] then raise exception 'El servidor determina el precio de cada servicio'; end if;
  -- Older integrations can still use an unchanged base price during rollout.
  if (line ? 'quote_key' or effective->>'source'<>'base' or exists(
    select 1 from public.catalog_price_history h
    where h.laundry_id=shop and h.service_id=service.id and h.after_context->>'source'='base'
  )) and (line->>'quote_key') is distinct from
    nuvora_private.catalog_quote_key(service.id,effective,service.unit,service.quantity_precision) then
    raise exception using errcode='P4090',message='Actualizar cotización';
  end if;
  return effective||jsonb_build_object('category_id',service.category_id,'unit_id',service.unit_id,'assigned_list_id',
    (select c.list_id from public.catalog_customer_lists c where c.laundry_id=shop and c.customer_id=customer));
end $$;

create or replace function nuvora_private.catalog_discount_line_context(inv public.invoices, scope jsonb)
returns table(id uuid,line_position integer,gross_amount numeric, commercial_context jsonb)
language sql stable set search_path='' as $$
  select i.id,i.position,i.gross_amount,
    jsonb_build_object('service_id',i.service_id,'category_id',resolved.category_id,
      'category_source',case when o.commercial_price ? 'category_id' then 'order' else 'current_fallback' end,
      'assigned_list_id',resolved.assigned_list_id,'assignment_source',case
        when o.commercial_price ? 'assigned_list_id' then 'order'
        when o.commercial_price->>'list_id' is not null then 'historical_tariff'
        else 'current_fallback' end,
      'tariff_list_id',o.commercial_price->>'list_id','rate_id',o.commercial_price->>'rate_id',
      'price_source',o.commercial_price->>'source','unit_price',i.unit_price,
      'unit_id',o.commercial_price->>'unit_id','unit',i.unit_snapshot,'quantity',i.quantity)
  from public.invoice_items i
  left join public.services s on s.laundry_id=i.laundry_id and s.id=i.service_id
  left join public.order_items o on o.order_id=i.order_id and o.position=i.order_position and o.laundry_id=i.laundry_id
  left join public.catalog_customer_lists c on c.laundry_id=inv.laundry_id and c.customer_id=inv.customer_id
  cross join lateral (select
    case when o.commercial_price ? 'category_id' then o.commercial_price->>'category_id' else s.category_id::text end as category_id,
    case when o.commercial_price ? 'assigned_list_id' then o.commercial_price->>'assigned_list_id'
      else coalesce(o.commercial_price->>'list_id',c.list_id::text) end as assigned_list_id
  ) resolved
  where i.invoice_id=inv.id and
    (scope->'branches'='[]'::jsonb or (scope->'branches') ? inv.branch_id::text) and
    (scope->'customers'='[]'::jsonb or (scope->'customers') ? inv.customer_id::text) and
    (scope->'services'='[]'::jsonb or (scope->'services') ? i.service_id::text) and
    (scope->'categories'='[]'::jsonb or (scope->'categories') ? resolved.category_id) and
    (scope->'lists'='[]'::jsonb or (scope->'lists') ? resolved.assigned_list_id)
$$;

create function nuvora_private.sync_automatic_promotions(inv public.invoices, balances jsonb, evaluated_at timestamptz, ignored uuid[])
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
      select p.id,p.discount_id,d.stackable,e.value
      from public.catalog_promotions p join public.catalog_discounts d on (d.laundry_id,d.id)=(p.laundry_id,p.discount_id)
      cross join lateral (select nuvora_private.campaign_eligibility(inv,p.id,null,balances,evaluated_at) value) e
      where p.laundry_id=inv.laundry_id and p.mode='automatic' and p.status='active'
        and not exists(select 1 from public.invoice_promotion_exclusions x where x.invoice_id=inv.id and x.promotion_id=p.id)
        and not (e.value ? 'error') and (e.value->>'benefit')::numeric>0
      order by p.priority desc,(e.value->>'benefit')::numeric desc,p.code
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

create or replace function nuvora_private.change_draft_campaign(inv public.invoices, command text, payload jsonb, actor uuid)
returns uuid language plpgsql set search_path='' as $$
declare
  c public.catalog_coupons;
  p public.catalog_promotions;
  d public.catalog_discounts;
  result jsonb;
  explicit_balances jsonb;
  key uuid;
begin
  if command='draft_coupon_apply' then
    select * into c from public.catalog_coupons where laundry_id=inv.laundry_id and code=upper(btrim(payload->>'code'));
    if not found then raise exception 'El cupón no existe'; end if;
    select * into strict p from public.catalog_promotions where laundry_id=inv.laundry_id and id=c.promotion_id;
    select * into strict d from public.catalog_discounts where laundry_id=inv.laundry_id and id=p.discount_id;
    -- The preliminary review has repriced the draft. Remove automatic allocations because explicit choices take precedence.
    select jsonb_object_agg(i.id::text,greatest(0,i.discount_amount-coalesce((
      select sum((l->>'amount')::numeric) from public.invoices draft
      cross join lateral jsonb_array_elements(draft.configured_discounts) s
      cross join lateral jsonb_array_elements(s->'lines') l
      where draft.id=inv.id and s->'promotion'->>'mode'='automatic' and l->>'invoice_line_id'=i.id::text
    ),0))) into explicit_balances from public.invoice_items i where i.invoice_id=inv.id;
    result:=nuvora_private.campaign_eligibility(inv,p.id,c.id,explicit_balances,clock_timestamp());
    if result ? 'error' then raise exception '%',result->>'error'; end if;
    if exists(select 1 from public.invoice_catalog_discounts x where x.invoice_id=inv.id and x.discount_id=p.discount_id) then
      raise exception 'Este beneficio ya está seleccionado en el borrador';
    end if;
    if not (result->>'no_balance')::boolean and (exists(select 1 from public.invoice_catalog_discounts x join public.catalog_discounts existing on (existing.laundry_id,existing.id)=(x.laundry_id,x.discount_id)
      where x.invoice_id=inv.id and (x.promotion_id is null or x.coupon_id is not null) and (not existing.stackable or not d.stackable)
        and not exists(select 1 from public.invoices draft cross join lateral jsonb_array_elements(draft.configured_discounts) selected
          where draft.id=inv.id and selected->>'id'=x.discount_id::text and selected->>'state'='no_balance'))
      or (not d.stackable and exists(select 1 from public.invoice_discounts where invoice_id=inv.id and applied_amount>0))) then
      raise exception 'El cupón es incompatible con los descuentos seleccionados';
    end if;
    insert into public.invoice_catalog_discounts(invoice_id,laundry_id,order_id,discount_id,promotion_id,coupon_id,applied_by)
      values(inv.id,inv.laundry_id,inv.order_id,p.discount_id,p.id,c.id,actor);
    return c.id;
  end if;
  key:=(payload->>'promotion')::uuid;
  if command='draft_coupon_remove' then
    delete from public.invoice_catalog_discounts where invoice_id=inv.id and promotion_id=key and coupon_id is not null;
    if not found then raise exception 'El cupón ya no está aplicado'; end if;
  elsif command='draft_promotion_exclude' then
    if not exists(select 1 from public.invoice_catalog_discounts where invoice_id=inv.id and promotion_id=key and coupon_id is null) then
      raise exception 'La promoción automática ya no está aplicada';
    end if;
    insert into public.invoice_promotion_exclusions(invoice_id,laundry_id,order_id,promotion_id,excluded_by)
      values(inv.id,inv.laundry_id,inv.order_id,key,actor) on conflict do nothing;
  elsif command='draft_promotion_restore' then
    delete from public.invoice_promotion_exclusions where invoice_id=inv.id and promotion_id=key;
    if not found then raise exception 'La promoción ya no está excluida'; end if;
  else raise exception 'Acción comercial no disponible';
  end if;
  return key;
end $$;

create or replace function nuvora_private.apply_catalog_discounts(inv public.invoices, discounts jsonb) returns jsonb
language plpgsql set search_path='' as $$
declare
  rule record;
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
  if inv.configured_discounts is null
    and not exists(select 1 from public.invoice_catalog_discounts where invoice_id=inv.id)
    and not exists(select 1 from public.catalog_promotions where laundry_id=inv.laundry_id and mode='automatic' and status='active') then
    return discounts;
  end if;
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
  -- Rank automatics on the unpaid eligible lines after all explicit choices have been allocated.
  for phase in 1..2 loop
  if phase=2 then
    perform nuvora_private.sync_automatic_promotions(inv,discounts,evaluated_at,ignored_coupons);
  end if;
  for rule in
    select d.*,d as discount_record,x.applied_by,x.authorized_by,x.authorized_at,x.approval_signature,x.promotion_id,x.coupon_id,
      p.name as promotion_name,p.code as promotion_code,c.code as coupon_code
    from public.invoice_catalog_discounts x join public.catalog_discounts d on d.laundry_id=x.laundry_id and d.id=x.discount_id
    left join public.catalog_promotions p on (p.laundry_id,p.id)=(x.laundry_id,x.promotion_id)
    left join public.catalog_coupons c on (c.laundry_id,c.id)=(x.laundry_id,x.coupon_id)
    where x.invoice_id=inv.id and ((phase=2)=(x.promotion_id is not null and x.coupon_id is null))
    order by case when x.promotion_id is null then 0 when x.coupon_id is not null then 1 else 2 end,
      p.priority desc,case when x.promotion_id is not null then (nuvora_private.campaign_eligibility(inv,p.id,x.coupon_id,discounts,evaluated_at)->>'benefit')::numeric end desc nulls last,
      p.code,d.code,d.id
  loop
    selected_scope:=nuvora_private.discount_scope(inv.laundry_id,rule.id);
    promotion_details:=case when rule.promotion_id is not null
      then nuvora_private.campaign_eligibility(inv,rule.promotion_id,rule.coupon_id,discounts,evaluated_at)-'benefit' end;
    select array_agg(i.id order by i.line_position),sum(i.gross_amount),sum(i.gross_amount-(discounts->>i.id::text)::numeric),
      coalesce(jsonb_agg(i.commercial_context||jsonb_build_object('invoice_line_id',i.id,'position',i.line_position,
        'gross',i.gross_amount,'base_before_discount',i.gross_amount-(discounts->>i.id::text)::numeric) order by i.line_position),'[]')
      into eligible,gross,available,matched_lines from nuvora_private.catalog_discount_line_context(inv,selected_scope) i;
    potential:=nuvora_private.configured_discount_amount(rule.discount_record,greatest(0,coalesce(available,0)));
    if rule.promotion_id is not null and not (promotion_details ? 'error') and potential=0 then
      if rule.coupon_id is null then
        delete from public.invoice_catalog_discounts where invoice_id=inv.id and discount_id=rule.id;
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
        for line in select i.id,i.gross_amount-(discounts->>i.id::text)::numeric as balance from public.invoice_items i
          where i.invoice_id=inv.id and i.id=any(eligible) order by i.position loop
          running:=running+line.balance;
          portion:=round(amount*running/available,2)-allocated;
          allocated:=allocated+portion;
          allocation_by_line:=jsonb_set(allocation_by_line,array[line.id::text],to_jsonb(portion));
          discounts:=jsonb_set(discounts,array[line.id::text],to_jsonb((discounts->>line.id::text)::numeric+portion));
        end loop;
      end if;
    end if;
    update public.invoice_catalog_discounts set current_signature=signature,
      authorized_by=case when approved and rule_state='applied' then authorized_by end,
      authorized_at=case when approved and rule_state='applied' then authorized_at end,
      approval_signature=case when approved and rule_state='applied' then approval_signature end
    where invoice_id=inv.id and discount_id=rule.id;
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
  update public.invoices set configured_discounts=nullif(snapshots,'[]') where id=inv.id;
  return discounts;
end $$;

create or replace function nuvora_private.eligible_catalog_discounts(inv public.invoices) returns jsonb
language sql stable set search_path='' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',d.id,'code',d.code,'name',d.name,'kind',d.kind,'value',d.value,
    'needs_approval',d.needs_approval) order by d.name,d.code),'[]')
  from public.catalog_discounts d
  cross join lateral (
    select sum(i.gross_amount) gross from nuvora_private.catalog_discount_lines(inv,nuvora_private.discount_scope(inv.laundry_id,d.id)) i
  ) eligible
  where d.laundry_id=inv.laundry_id and d.active and eligible.gross is not null and eligible.gross>=d.minimum_amount
    and (d.starts_on is null or d.starts_on<=(clock_timestamp() at time zone 'America/Santo_Domingo')::date)
    and (d.ends_on is null or d.ends_on>=(clock_timestamp() at time zone 'America/Santo_Domingo')::date)
    and d.usage_mode in ('manual','both')
    and not exists(select 1 from public.invoice_catalog_discounts a where a.invoice_id=inv.id and a.discount_id=d.id)
    and (d.stackable or (
      not exists(select 1 from public.invoice_catalog_discounts a where a.invoice_id=inv.id and (a.promotion_id is null or a.coupon_id is not null)
        and not exists(select 1 from jsonb_array_elements(inv.configured_discounts) s where s->>'id'=a.discount_id::text and s->>'state'='no_balance')) and
      not exists(select 1 from public.invoice_discounts m where m.invoice_id=inv.id)))
    and not exists(select 1 from public.invoice_catalog_discounts a join public.catalog_discounts selected
      on selected.laundry_id=a.laundry_id and selected.id=a.discount_id where a.invoice_id=inv.id and (a.promotion_id is null or a.coupon_id is not null)
        and not exists(select 1 from jsonb_array_elements(inv.configured_discounts) s where s->>'id'=a.discount_id::text and s->>'state'='no_balance') and not selected.stackable)
$$;

create or replace function nuvora_private.review_billing_draft(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  ord public.orders;
  inv public.invoices;
  item uuid := (payload->>'line')::uuid;
  actor uuid;
  quote jsonb;
  review_token text;
  discount_kind text := payload->>'kind';
  discount_value numeric;
  selection uuid;
  available jsonb;
  selected_state text;
  campaign_action boolean:=command in ('draft_coupon_apply','draft_coupon_remove','draft_promotion_exclude','draft_promotion_restore');
  commercial_action boolean:=command in ('draft_catalog_apply','draft_catalog_authorize','draft_catalog_remove') or campaign_action;
begin
  perform nuvora_private.billing_scope(shop,branch);
  perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
  actor:=nuvora_private.billing_actor(shop,branch,command='draft_discount' or commercial_action);
  perform pg_advisory_xact_lock_shared(hashtextextended('commercial_catalog:'||shop::text,0));
  select * into ord from public.orders
  where id=(payload->>'order')::uuid and laundry_id=shop and branch_id=$2 for update;
  if not found then raise exception 'Orden no disponible'; end if;
  select * into inv from public.invoices where id=(payload->>'invoice')::uuid and order_id=ord.id for update;
  if not found then raise exception 'Factura no disponible'; end if;
  if command='issue' and inv.status='issued' then return to_jsonb(inv.invoice_number); end if;
  if inv.status<>'draft' or ord.revision<>inv.revision or ord.status='cancelled' or ord.paid_at is not null then
    raise exception 'El borrador necesita revisión';
  end if;

  if command='draft_update_terms' then
    perform nuvora_private.assert_invoice_terms(shop,payload->>'condition',(payload->>'due')::date);
    update public.invoices set payment_condition=payload->>'condition',due_at=(payload->>'due')::date where id=inv.id;
    insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor)
      values(shop,$2,inv.id,'draft_terms_changed',actor);
  elsif command='issue' then
    perform nuvora_private.assert_invoice_terms(shop,inv.payment_condition,inv.due_at);
  end if;

  if commercial_action then
    selection:=(payload->>'discount')::uuid;
    perform nuvora_private.reprice_draft(inv.id);
    quote:=nuvora_private.catalog_review_quote(inv.id);
    if payload->>'review' is distinct from md5(inv.id::text||quote::text) then
      raise exception 'Los importes cambiaron. Revisa la factura antes de continuar.';
    end if;
    if campaign_action then
      selection:=nuvora_private.change_draft_campaign(inv,command,payload,actor);
    elsif command='draft_catalog_apply' then
      available:=nuvora_private.eligible_catalog_discounts(inv);
      if not exists(select 1 from jsonb_array_elements(available) a where a->>'id'=selection::text) then
        raise exception 'El descuento ya está aplicado o no es elegible para esta factura';
      end if;
      insert into public.invoice_catalog_discounts(invoice_id,laundry_id,order_id,discount_id,applied_by)
        values(inv.id,shop,ord.id,selection,actor);
    elsif command='draft_catalog_remove' then
      delete from public.invoice_catalog_discounts where invoice_id=inv.id and discount_id=selection and promotion_id is null;
      if not found then raise exception 'El descuento ya se quitó del borrador'; end if;
    else
      select item.value->>'state' into selected_state from jsonb_array_elements(quote->'configured') item
        where item.value->>'id'=selection::text;
      if selected_state is distinct from 'pending' then raise exception 'El descuento no tiene una autorización pendiente'; end if;
      update public.invoice_catalog_discounts set authorized_by=actor,authorized_at=clock_timestamp(),approval_signature=current_signature
        where invoice_id=inv.id and discount_id=selection;
      if not found then raise exception 'El descuento no está seleccionado'; end if;
    end if;
    insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor,context)
      values(shop,$2,inv.id,'draft_discount_changed',actor,jsonb_build_object('command',command,'discount',selection,'review',payload->>'review'));
  end if;

  if command='draft_discount' then
    if item is not null and not exists(select from public.invoice_items where invoice_id=inv.id and id=item) then
      raise exception 'Concepto no disponible';
    end if;
    if discount_kind='remove' then
      delete from public.invoice_discounts where invoice_id=inv.id and invoice_item_id is not distinct from item;
    else
      if discount_kind is null or discount_kind not in ('fixed','percent')
        or coalesce(length(trim(payload->>'reason')),0) not between 3 and 500 then
        raise exception 'Selecciona el tipo de descuento y escribe el motivo';
      end if;
      if exists(select 1 from public.invoice_catalog_discounts x join public.catalog_discounts d
        on (d.laundry_id,d.id)=(x.laundry_id,x.discount_id) where x.invoice_id=inv.id and (x.promotion_id is null or x.coupon_id is not null) and not d.stackable
          and not exists(select 1 from jsonb_array_elements(inv.configured_discounts) s where s->>'id'=x.discount_id::text and s->>'state'='no_balance')) then
        raise exception 'Quita el descuento no acumulable antes de agregar uno manual';
      end if;
      discount_value:=nuvora_private.billing_money(payload->>'value');
      insert into public.invoice_discounts(invoice_id,invoice_item_id,kind,value,applied_amount,reason,authorized_by)
      values(inv.id,item,discount_kind,discount_value,0,trim(payload->>'reason'),actor)
      on conflict(invoice_id,invoice_item_id) do update
      set kind=excluded.kind,value=excluded.value,reason=excluded.reason,authorized_by=excluded.authorized_by;
    end if;
    insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor)
    values(shop,$2,inv.id,'draft_discount_changed',actor);
  end if;

  perform nuvora_private.reprice_draft(inv.id);
  quote:=nuvora_private.catalog_review_quote(inv.id);
  review_token:=md5(inv.id::text||quote::text);
  if command='issue' then
    if payload->>'review' is distinct from review_token then raise exception 'Los importes cambiaron. Revisa la factura antes de emitir.'; end if;
    if exists(select 1 from jsonb_array_elements(quote->'configured') item where item.value->>'state' not in ('applied','no_balance')) then
      raise exception 'Autoriza o quita los descuentos pendientes antes de emitir';
    end if;
    return to_jsonb(nuvora_private.issue_invoice(shop,ord.id,inv.id,payload->>'review'));
  end if;
  if public.my_role(shop) in ('owner','manager') then
    select * into strict inv from public.invoices where id=inv.id;
    quote:=quote||jsonb_build_object('available_discounts',nuvora_private.eligible_catalog_discounts(inv),'excluded_promotions',
      (select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name) order by p.code),'[]')
       from public.invoice_promotion_exclusions x join public.catalog_promotions p on (p.laundry_id,p.id)=(x.laundry_id,x.promotion_id) where x.invoice_id=inv.id));
  end if;
  return quote||jsonb_build_object('review',review_token);
end $$;

create or replace function nuvora_private.issue_invoice(shop uuid,order_key uuid,iid uuid,p_review text)
returns text language plpgsql set search_path='' as $$
declare o public.orders; inv public.invoices; actor uuid; advances numeric; num text; quote jsonb;
begin
 perform nuvora_private.lock_billing_ledger(shop);
 perform pg_advisory_xact_lock(hashtextextended('billing-pricing:'||shop::text,0));
 perform pg_advisory_xact_lock_shared(hashtextextended('commercial_catalog:'||shop::text,0));
 select * into strict o from public.orders where id=order_key and laundry_id=shop for update;
 actor:=nuvora_private.billing_actor(shop,o.branch_id);
 select * into strict inv from public.invoices where id=iid and order_id=o.id for update;
 if inv.status='issued' then return inv.invoice_number; end if;
 if inv.status<>'draft' or o.status='cancelled' or o.paid_at is not null or o.revision<>inv.revision then raise exception 'El borrador necesita revisión'; end if;
 -- Freeze the authorizers' access until the invoice is committed.
 if exists(select 1 from public.invoice_catalog_discounts x where x.invoice_id=iid) then
   if p_review is null then raise exception 'Los importes cambiaron. Revisa la factura antes de emitir.'; end if;
   perform 1 from public.branches b where b.laundry_id=shop and b.id=inv.branch_id for share;
   perform 1 from auth.users u
   where u.id in (select x.authorized_by from public.invoice_catalog_discounts x where x.invoice_id=iid) order by u.id for share;
   perform 1 from public.memberships m
   where m.laundry_id=shop and m.user_id in (select x.authorized_by from public.invoice_catalog_discounts x where x.invoice_id=iid)
   order by m.user_id for share;
   perform 1 from public.membership_branches a
   where a.laundry_id=shop and a.branch_id=inv.branch_id
     and a.user_id in (select x.authorized_by from public.invoice_catalog_discounts x where x.invoice_id=iid)
   order by a.user_id for share;
 end if;
 perform nuvora_private.reprice_draft(iid);
 select * into strict inv from public.invoices where id=iid;
 if p_review is null and inv.configured_discounts is not null then
   raise exception 'Los importes cambiaron. Revisa la factura antes de emitir.';
 end if;
 if p_review is not null then
   quote:=nuvora_private.catalog_review_quote(iid);
   if p_review is distinct from md5(iid::text||quote::text) then
     raise exception 'Los importes cambiaron. Revisa la factura antes de emitir.';
   end if;
   if exists(select 1 from jsonb_array_elements(inv.configured_discounts) item where item->>'state' not in ('applied','no_balance')) then
     raise exception 'Autoriza o quita los descuentos pendientes antes de emitir';
   end if;
 end if;
 select coalesce(sum(nuvora_private.net_payment(p)),0) into advances from public.payments p where order_id=o.id and status='confirmed';
 if advances>inv.total then raise exception 'Resuelve el excedente del anticipo antes de emitir'; end if;
 num:=nuvora_private.billing_number(shop,'internal_invoice','FAC');
 update public.invoices set status='issued',invoice_number=num,issued_by=actor,issued_at=now(),updated_at=now(),
 customer_name_snapshot=c.name,customer_tax_id_snapshot=c.document_no,customer_address_snapshot=c.address,
 issuer_snapshot=jsonb_build_object('name',l.name,'legal_name',s.legal_name,'logo',s.invoice_logo,'branch',b.name,'tax_id',s.tax_id,'address',coalesce(b.address,s.address),'phone',coalesce(b.phone,s.phone),'email',s.email)
 from public.customers c,public.branches b,public.laundries l left join public.store_settings s on s.laundry_id=l.id
 where invoices.id=iid and c.id=o.customer_id and b.id=o.branch_id and l.id=shop;
 insert into public.payment_allocations(payment_id,invoice_id,laundry_id,branch_id,customer_id,currency,amount,applied_by)
 select p.id,iid,shop,o.branch_id,o.customer_id,p.currency,nuvora_private.net_payment(p),actor from public.payments p where p.order_id=o.id and p.status='confirmed' and nuvora_private.net_payment(p)>0;
 insert into public.billing_events(laundry_id,branch_id,entity_id,action,actor) values(shop,o.branch_id,iid,'invoice_issued',actor);
 return num;
end $$;

-- The billing API currently exposes credit notes and payment voids. Formal invoice annulment
-- is not exposed there. Keep the trigger ready for an authorized invoice status transition.
create or replace function nuvora_private.record_promotion_redemption() returns trigger
language plpgsql security definer set search_path='' as $$
declare item jsonb; campaign jsonb; validation jsonb; captured jsonb:='[]'; redeemed timestamptz:=clock_timestamp();
begin
  if new.status='voided' then
    update public.promotion_redemptions set reversed_at=redeemed where invoice_id=new.id and reversed_at is null;
    return new;
  end if;
  if new.status<>'issued' or new.configured_discounts is null then return new; end if;
  for item in select value from jsonb_array_elements(new.configured_discounts) loop
    campaign:=item->'promotion';
    if campaign->>'id' is not null and not (item->>'state'='no_balance' and (item->>'amount')::numeric=0) then
      if item->>'state' is distinct from 'applied' then raise exception 'Revisa las promociones pendientes antes de emitir'; end if;
      validation:=nuvora_private.campaign_eligibility(new,(campaign->>'id')::uuid,(campaign->>'coupon_id')::uuid,null,redeemed);
      if validation ? 'error' or validation->>'revision' is distinct from campaign->>'revision'
        or validation->>'coupon_revision' is distinct from campaign->>'coupon_revision' then
        raise exception 'Los importes cambiaron. Revisa la factura antes de emitir.';
      end if;
      if (item->>'amount')::numeric>0 then
        item:=item||jsonb_build_object('redeemed_at',redeemed);
        insert into public.promotion_redemptions(invoice_id,laundry_id,order_id,customer_id,promotion_id,coupon_id,amount,currency,redeemed_at,snapshot)
        values(new.id,new.laundry_id,new.order_id,new.customer_id,(campaign->>'id')::uuid,(campaign->>'coupon_id')::uuid,
          (item->>'amount')::numeric,new.currency,redeemed,item);
      end if;
    end if;
    captured:=captured||jsonb_build_array(item);
  end loop;
  new.configured_discounts:=captured;
  return new;
end $$;

revoke all on function nuvora_private.sync_automatic_promotions(public.invoices,jsonb,timestamptz,uuid[]) from public,anon,authenticated;
drop function nuvora_private.sync_automatic_promotions(public.invoices,jsonb,timestamptz);
