create extension if not exists btree_gist with schema extensions;

alter table public.services add column available_everywhere boolean not null default true;
alter table public.order_items add column commercial_price jsonb;

create table public.catalog_service_branches (
  laundry_id uuid not null,
  service_id uuid not null,
  branch_id uuid not null,
  primary key(laundry_id,service_id,branch_id),
  foreign key(laundry_id,service_id) references public.services(laundry_id,id),
  foreign key(laundry_id,branch_id) references public.branches(laundry_id,id) on delete cascade
);
create table public.catalog_price_lists (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null references public.laundries,
  code text not null check(code ~ '^[A-Z0-9][A-Z0-9_-]{1,23}$'),
  name text not null check(char_length(name) between 2 and 100),
  description text check(char_length(description)<=500),
  active boolean not null default true,
  updated_at timestamptz not null default clock_timestamp(),
  unique(laundry_id,id),
  unique(laundry_id,code)
);
create table public.catalog_customer_lists (
  laundry_id uuid not null,
  customer_id uuid not null,
  list_id uuid not null,
  primary key(laundry_id,customer_id),
  foreign key(laundry_id,customer_id) references public.customers(laundry_id,id),
  foreign key(laundry_id,list_id) references public.catalog_price_lists(laundry_id,id)
);
create table public.catalog_price_rates (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null,
  list_id uuid,
  branch_id uuid,
  service_id uuid not null,
  price numeric not null check(price between 0 and 9999999999.99 and scale(price)<=2),
  valid_from date not null check(isfinite(valid_from)),
  valid_until date check(isfinite(valid_until)),
  active boolean not null default true,
  updated_at timestamptz not null default clock_timestamp(),
  foreign key(laundry_id,service_id) references public.services(laundry_id,id),
  foreign key(laundry_id,list_id) references public.catalog_price_lists(laundry_id,id),
  foreign key(laundry_id,branch_id) references public.branches(laundry_id,id) on delete cascade,
  check(list_id is not null or branch_id is not null),
  check(valid_until is null or valid_until>=valid_from)
);
-- Scope is never null. Two enabled rules cannot cover the same calendar day in that scope.
set local search_path=public,extensions;
alter table public.catalog_price_rates add constraint catalog_rate_no_overlap exclude using gist (
  laundry_id with =,service_id with =,
  (coalesce(list_id::text,'-')||':'||coalesce(branch_id::text,'-')) with =,
  daterange(valid_from,valid_until,'[]') with &&
) where (active);
reset search_path;
create index catalog_rates_service_idx on public.catalog_price_rates(laundry_id,service_id);
create index catalog_rates_list_idx on public.catalog_price_rates(laundry_id,list_id);
create index catalog_rates_branch_idx on public.catalog_price_rates(laundry_id,branch_id);
create index catalog_customer_list_idx on public.catalog_customer_lists(laundry_id,list_id);
create index catalog_availability_branch_idx on public.catalog_service_branches(laundry_id,branch_id);

create table public.catalog_price_history (
  audit_id bigint primary key references public.audit_log(id),
  laundry_id uuid not null,
  service_id uuid not null,
  previous_price numeric,
  new_price numeric,
  currency text not null,
  reason text not null check(char_length(reason) between 3 and 500),
  before_context jsonb,
  after_context jsonb,
  foreign key(laundry_id,service_id) references public.services(laundry_id,id)
);
create index catalog_price_history_shop_idx on public.catalog_price_history(laundry_id,audit_id desc);
create index catalog_price_history_service_idx on public.catalog_price_history(laundry_id,service_id);

do $$ declare name text;
begin
  foreach name in array array['catalog_service_branches','catalog_price_lists','catalog_customer_lists','catalog_price_rates','catalog_price_history']
  loop
    execute format('alter table public.%I enable row level security',name);
    execute format('revoke all on public.%I from public,anon,authenticated',name);
    execute format('grant select on public.%I to authenticated',name);
    execute format('create policy catalog_owner_read on public.%I for select to authenticated using(public.my_role(laundry_id)=''owner'')',name);
  end loop;
end $$;

create function nuvora_private.log_catalog_price(shop uuid, service uuid, entity uuid, old_price numeric, new_price numeric,
  reason text, old_context jsonb, new_context jsonb) returns void language plpgsql set search_path='' as $$
declare event_id bigint;
begin
  insert into public.audit_log(laundry_id,actor_id,action,entity_id)
    values(shop,auth.uid(),'service_price_changed',entity) returning id into event_id;
  insert into public.catalog_price_history(audit_id,laundry_id,service_id,previous_price,new_price,currency,reason,before_context,after_context)
    select event_id,shop,service,old_price,new_price,currency,reason,old_context,new_context from public.laundries where id=shop;
end $$;

create function nuvora_private.catalog_commercial_change(shop uuid, kind text, target uuid, fields jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  list_id_value uuid:=nullif(fields->>'list_id','')::uuid;
  branch_id_value uuid:=nullif(fields->>'branch_id','')::uuid;
  service_id_value uuid:=nullif(fields->>'service_id','')::uuid;
  allowed uuid[];
  general boolean;
  saved uuid;
  prior public.catalog_price_rates;
  rate public.catalog_price_rates;
  current_list public.catalog_price_lists;
  reason text:=btrim(fields->>'reason');
  enabled boolean:=(fields->>'active')::boolean;
begin
  if public.my_role(shop) is distinct from 'owner'::public.staff_role then
    raise insufficient_privilege using message='Solo el propietario puede modificar disponibilidad y tarifas';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('commercial_catalog:'||shop::text,0));
  if kind='availability' then
    general:=(fields->>'general')::boolean;
    select array_agg(distinct value::uuid) into allowed from jsonb_array_elements_text(fields->'branches');
    if general is null or (not general and coalesce(cardinality(allowed),0)=0) then raise exception 'Selecciona al menos una sucursal activa'; end if;
    if exists(select 1 from unnest(allowed) as a(id) where not exists(
      select 1 from public.branches b where b.laundry_id=shop and b.id=a.id and b.active)) then raise exception 'Sucursal no disponible'; end if;
    update public.services set available_everywhere=general
      where laundry_id=shop and id=target and updated_at=(fields->>'updated_at')::timestamptz;
    if not found then raise exception 'El servicio cambió. Actualiza la pantalla antes de guardar'; end if;
    delete from public.catalog_service_branches where laundry_id=shop and service_id=target;
    if not general then
      insert into public.catalog_service_branches(laundry_id,service_id,branch_id) select shop,target,unnest(allowed);
    end if;
    return target;
  end if;
  if kind='list' then
    if enabled is null then raise exception 'Selecciona el estado de la lista'; end if;
    if target is null then
      insert into public.catalog_price_lists(laundry_id,code,name,description,active)
        values(shop,upper(btrim(fields->>'code')),btrim(fields->>'name'),nullif(btrim(fields->>'description'),''),enabled) returning id into saved;
    else
      update public.catalog_price_lists set code=upper(btrim(fields->>'code')),name=btrim(fields->>'name'),
        description=nullif(btrim(fields->>'description'),''), active=enabled,updated_at=clock_timestamp()
        where laundry_id=shop and id=target and updated_at=(fields->>'updated_at')::timestamptz returning id into saved;
      if not found then raise exception 'La lista cambió. Actualiza la pantalla antes de guardar'; end if;
    end if;
    return saved;
  end if;
  if list_id_value is not null then
    select * into current_list from public.catalog_price_lists where laundry_id=shop and id=list_id_value;
    if not found then raise exception 'Lista no disponible'; end if;
  end if;
  if kind='assignment' then
    perform 1 from public.customers where laundry_id=shop and id=target and not archived for share;
    if not found then raise exception 'Cliente no disponible'; end if;
    if (select list_id from public.catalog_customer_lists where laundry_id=shop and customer_id=target)
      is distinct from nullif(fields->>'previous_list_id','')::uuid then
      raise exception 'La asignación cambió. Actualiza la pantalla antes de guardar';
    end if;
    if list_id_value is null then
      delete from public.catalog_customer_lists where laundry_id=shop and customer_id=target;
    else
      if not current_list.active then raise exception 'Activa la lista antes de asignarle clientes'; end if;
      insert into public.catalog_customer_lists(laundry_id,customer_id,list_id) values(shop,target,list_id_value)
        on conflict(laundry_id,customer_id) do update set list_id=excluded.list_id;
    end if;
    return target;
  end if;
  if kind is distinct from 'rate' then raise exception 'Acción comercial inválida'; end if;
  if reason is null or char_length(reason) not between 3 and 500 then raise exception 'Indica el motivo del cambio'; end if;
  if fields->>'price' is null or fields->>'price' !~ '^[0-9]{1,10}(\.[0-9]{1,2})?$' then raise exception 'El precio debe tener hasta dos decimales'; end if;
  if not exists(select 1 from public.services where laundry_id=shop and id=service_id_value) then raise exception 'Servicio no disponible'; end if;
  if list_id_value is null and branch_id_value is null then raise exception 'Selecciona la sucursal de esta tarifa'; end if;
  if enabled is null then raise exception 'Selecciona el estado de la tarifa'; end if;
  if target is not null then
    select * into prior from public.catalog_price_rates where laundry_id=shop and id=target and updated_at=(fields->>'updated_at')::timestamptz;
    if not found then raise exception 'La tarifa cambió. Actualiza la pantalla antes de guardar'; end if;
    if (prior.service_id,prior.list_id,prior.branch_id) is distinct from (service_id_value,list_id_value,branch_id_value) then
      raise exception 'Crea una tarifa nueva para cambiar su servicio o alcance';
    end if;
  end if;
  if branch_id_value is not null and not exists(
    select 1 from public.branches where laundry_id=shop and id=branch_id_value and (active or not enabled)) then raise exception 'Sucursal no disponible'; end if;
  if target is null then
    insert into public.catalog_price_rates(laundry_id,list_id,branch_id,service_id,price,valid_from,valid_until,active)
      values(shop,list_id_value,branch_id_value,service_id_value,(fields->>'price')::numeric,(fields->>'valid_from')::date,
        nullif(fields->>'valid_until','')::date,enabled) returning * into rate;
  else
    update public.catalog_price_rates set price=(fields->>'price')::numeric,valid_from=(fields->>'valid_from')::date,
      valid_until=nullif(fields->>'valid_until','')::date,active=enabled,updated_at=clock_timestamp()
      where id=target returning * into rate;
  end if;
  perform nuvora_private.log_catalog_price(shop,rate.service_id,rate.id,prior.price,rate.price,reason,
    case when prior.id is not null then to_jsonb(prior)||jsonb_build_object('list_code',current_list.code) end,
    to_jsonb(rate)||jsonb_build_object('list_code',current_list.code));
  return rate.id;
exception when exclusion_violation then
  raise exception 'La vigencia se superpone con otra tarifa activa para el mismo servicio y alcance';
end $$;

create function public.change_catalog_commercial(shop uuid, kind text, target uuid, fields jsonb)
returns uuid language sql security invoker set search_path='' as $$
  select nuvora_private.catalog_commercial_change(shop,kind,target,fields)
$$;

create function nuvora_private.catalog_price(shop uuid, branch uuid, customer uuid, service uuid, timestamp_value timestamptz)
returns jsonb language sql stable set search_path='' as $$
  select jsonb_build_object(
    'price',coalesce(r.price,s.price),
    'source',case when r.list_id is not null and r.branch_id is not null then 'customer_branch'
      when r.list_id is not null then 'customer_list' when r.branch_id is not null then 'branch' else 'base' end,
    'rate_id',r.id,'list_id',r.list_id,'list_code',r.list_code,'branch_id',r.branch_id,
    'valid_from',r.valid_from,'valid_until',r.valid_until,'currency',l.currency)
  from public.services s join public.laundries l on l.id=s.laundry_id
  left join lateral (
    select t.*,pl.code as list_code from public.catalog_price_rates t
    left join public.catalog_price_lists pl on pl.laundry_id=t.laundry_id and pl.id=t.list_id
    left join public.catalog_customer_lists m on m.laundry_id=t.laundry_id and m.list_id=t.list_id and m.customer_id=customer
    where t.laundry_id=shop and t.service_id=s.id and t.active and (t.branch_id is null or t.branch_id=branch)
      and (t.list_id is null or (pl.active and m.customer_id is not null))
      and daterange(t.valid_from,t.valid_until,'[]') @> (timestamp_value at time zone 'America/Santo_Domingo')::date
    order by (t.list_id is not null) desc,(t.branch_id is not null) desc
    limit 1
  ) r on true
  where s.laundry_id=shop and s.id=service and s.active and (
    s.available_everywhere or exists(select 1 from public.catalog_service_branches a where a.laundry_id=shop and a.service_id=s.id and a.branch_id=branch)
  )
$$;

create function nuvora_private.catalog_quote_key(service uuid, price jsonb, unit_name text, decimals smallint)
returns text language sql immutable set search_path='' as $$
  select md5(jsonb_build_array(service,price,unit_name,decimals)::text)
$$;

create function nuvora_private.quote_catalog_order(shop uuid, branch uuid, customer uuid)
returns table(id uuid, price numeric, price_source text, quote_key text,name text,unit text,quantity_precision smallint,category text,sort_order integer)
language plpgsql security definer set search_path='' as $$
begin
  if coalesce(public.my_role(shop)::text,'') not in ('owner','manager','cashier') then raise insufficient_privilege; end if;
  if branch is null then
    select b.id into branch from public.branches b where b.laundry_id=shop and b.is_main and b.active;
  end if;
  if not exists(select 1 from public.branches b where b.laundry_id=shop and b.id=branch and b.active
    and nuvora_private.branch_access(shop,b.id)) then raise insufficient_privilege using message='Sucursal no autorizada'; end if;
  if not exists(select 1 from public.customers c where c.laundry_id=shop and c.id=customer and not c.archived) then
    raise exception 'Cliente no disponible';
  end if;
  perform pg_advisory_xact_lock_shared(hashtextextended('commercial_catalog:'||shop::text,0));
  return query select s.id,(q.effective->>'price')::numeric,q.effective->>'source',
    nuvora_private.catalog_quote_key(s.id,q.effective,s.unit,s.quantity_precision),s.name,s.unit,s.quantity_precision,s.category,c.sort_order
  from public.services s join public.catalog_categories c on c.laundry_id=s.laundry_id and c.id=s.category_id
    cross join lateral (select nuvora_private.catalog_price(shop,branch,customer,s.id,statement_timestamp()) as effective) q
  where s.laundry_id=shop and s.active and q.effective is not null order by s.id;
end $$;

create function public.quote_catalog_order(shop uuid, branch uuid, customer uuid)
returns table(id uuid, price numeric, price_source text, quote_key text,name text,unit text,quantity_precision smallint,category text,sort_order integer)
language sql security invoker set search_path='' as $$
  select * from nuvora_private.quote_catalog_order(shop,branch,customer)
$$;

create function nuvora_private.checked_catalog_price(shop uuid, branch uuid, customer uuid, service public.services, line jsonb)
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
  return effective;
end $$;

revoke all on function nuvora_private.log_catalog_price(uuid,uuid,uuid,numeric,numeric,text,jsonb,jsonb),
  nuvora_private.catalog_price(uuid,uuid,uuid,uuid,timestamptz),nuvora_private.catalog_quote_key(uuid,jsonb,text,smallint),
  nuvora_private.checked_catalog_price(uuid,uuid,uuid,public.services,jsonb),
  nuvora_private.catalog_commercial_change(uuid,text,uuid,jsonb),public.change_catalog_commercial(uuid,text,uuid,jsonb),
  nuvora_private.quote_catalog_order(uuid,uuid,uuid),public.quote_catalog_order(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function nuvora_private.catalog_commercial_change(uuid,text,uuid,jsonb),public.change_catalog_commercial(uuid,text,uuid,jsonb),
  nuvora_private.quote_catalog_order(uuid,uuid,uuid),public.quote_catalog_order(uuid,uuid,uuid) to authenticated;

create or replace function nuvora_private.save_commercial_catalog(shop uuid,kind text,target uuid,operation text,fields jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  service_row public.services;
  saved_service public.services;
  category_row public.catalog_categories;
  unit_row public.catalog_units;
  new_id uuid;
  active_dependencies integer;
  price_text text:=fields->>'price';
  label text:=btrim(fields->>'name');
  enabled boolean:=(fields->>'active')::boolean;
begin
  if public.my_role(shop) is distinct from 'owner'::public.staff_role then raise insufficient_privilege using message='Solo el propietario puede administrar el catálogo'; end if;
  if operation is null or operation not in ('save','toggle','duplicate') or (operation<>'save' and target is null)
    or (operation='toggle' and enabled is null) then raise exception 'Acción de catálogo inválida'; end if;
  perform pg_advisory_xact_lock(hashtextextended('commercial_catalog:'||shop::text,0));

  if kind='services' then
    if target is not null then
      select * into service_row from public.services where laundry_id=shop and id=target for update;
      if not found then raise exception 'Servicio no disponible'; end if;
    end if;
    if operation='duplicate' then
      insert into public.services(laundry_id,name,category_id,unit_id,price,active,description,duration_minutes,instructions)
      values(shop,left(service_row.name,92)||' (copia)',service_row.category_id,service_row.unit_id,service_row.price,
        service_row.active,service_row.description,service_row.duration_minutes,service_row.instructions)
      returning * into saved_service;
    elsif operation='toggle' then
      if service_row.active=enabled then return target; end if;
      update public.services set active=enabled where id=target returning * into saved_service;
    else
      if price_text is null or price_text !~ '^[0-9]{1,10}(\.[0-9]{1,2})?$' then raise exception 'El precio debe tener hasta dos decimales'; end if;
      if fields->>'category_id' is null or fields->>'unit_id' is null then raise exception 'Selecciona una categoría y una unidad'; end if;
      if target is null then
        insert into public.services(laundry_id,name,category_id,unit_id,price,description,duration_minutes,instructions)
        values(shop,label,(fields->>'category_id')::uuid,(fields->>'unit_id')::uuid,price_text::numeric,
          nullif(btrim(fields->>'description'),''),(fields->>'duration_minutes')::integer,nullif(btrim(fields->>'instructions'),''))
        returning * into saved_service;
      else
        if fields ? 'updated_at' and service_row.updated_at is distinct from (fields->>'updated_at')::timestamptz then
          raise exception 'El servicio cambió. Actualiza la pantalla antes de guardar';
        end if;
        if service_row.price<>price_text::numeric and fields ? 'updated_at'
          and coalesce(char_length(btrim(fields->>'price_reason')),0) not between 3 and 500 then
          raise exception 'Indica el motivo del cambio de precio';
        end if;
        update public.services set name=label,category_id=(fields->>'category_id')::uuid,unit_id=(fields->>'unit_id')::uuid,
          price=price_text::numeric,description=nullif(btrim(fields->>'description'),''),
          duration_minutes=(fields->>'duration_minutes')::integer,instructions=nullif(btrim(fields->>'instructions'),'')
        where id=target returning * into saved_service;
      end if;
    end if;
    if target is null or operation='duplicate' then
      perform nuvora_private.append_audit(shop,null,auth.uid(),'service_created',saved_service.id);
    elsif operation='toggle' then
      perform nuvora_private.append_audit(shop,null,auth.uid(),case when enabled then 'service_enabled' else 'service_disabled' end,target);
    else
      perform nuvora_private.append_audit(shop,null,auth.uid(),'service_edited',target);
      if service_row.price<>saved_service.price then
        perform nuvora_private.log_catalog_price(shop,target,target,service_row.price,saved_service.price,
          coalesce(nullif(btrim(fields->>'price_reason'),''),'Actualización del precio base'),
          jsonb_build_object('source','base'),jsonb_build_object('source','base','valid_from',(statement_timestamp() at time zone 'America/Santo_Domingo')::date));
      end if;
    end if;
    return saved_service.id;
  end if;

  if operation='duplicate' then raise exception 'Solo se pueden duplicar servicios'; end if;
  if kind='categories' then
    if target is not null then
      select * into category_row from public.catalog_categories where laundry_id=shop and id=target for update;
      if not found then raise exception 'Categoría no disponible'; end if;
    end if;
    if operation='toggle' then
      select count(*) into active_dependencies from public.services where laundry_id=shop and category_id=target and active;
      if not enabled and active_dependencies>0 then
        raise exception 'Esta categoría tiene % servicio(s) activo(s). Reasígnalos o desactívalos primero.',active_dependencies;
      end if;
      update public.catalog_categories set active=enabled where id=target returning id into new_id;
    elsif target is null then
      insert into public.catalog_categories(laundry_id,name,description,sort_order)
      values(shop,label,nullif(btrim(fields->>'description'),''),(fields->>'sort_order')::integer) returning id into new_id;
    else
      update public.catalog_categories set name=label,description=nullif(btrim(fields->>'description'),''),
        sort_order=(fields->>'sort_order')::integer where id=target returning id into new_id;
      if category_row.name<>label then update public.services set category=label where laundry_id=shop and category_id=target; end if;
    end if;
    perform nuvora_private.append_audit(shop,null,auth.uid(),'catalog_category_changed',new_id);
  elsif kind='units' then
    if target is not null then
      select * into unit_row from public.catalog_units where laundry_id=shop and id=target for update;
      if not found then raise exception 'Unidad no disponible'; end if;
    end if;
    if operation='toggle' then
      select count(*) into active_dependencies from public.services where laundry_id=shop and unit_id=target and active;
      if not enabled and active_dependencies>0 then
        raise exception 'Esta unidad tiene % servicio(s) activo(s). Reasígnalos o desactívalos primero.',active_dependencies;
      end if;
      update public.catalog_units set active=enabled where id=target returning id into new_id;
    elsif target is null then
      insert into public.catalog_units(laundry_id,name,abbreviation,decimal_places)
      values(shop,label,btrim(fields->>'abbreviation'),(fields->>'decimal_places')::smallint) returning id into new_id;
    else
      update public.catalog_units set name=label,abbreviation=btrim(fields->>'abbreviation'),
        decimal_places=(fields->>'decimal_places')::smallint where id=target returning id into new_id;
      if (unit_row.abbreviation,unit_row.decimal_places) is distinct from (btrim(fields->>'abbreviation'),(fields->>'decimal_places')::smallint) then
        update public.services set unit=btrim(fields->>'abbreviation') where laundry_id=shop and unit_id=target;
      end if;
    end if;
    perform nuvora_private.append_audit(shop,null,auth.uid(),'catalog_unit_changed',new_id);
  else raise exception 'Sección de catálogo inválida'; end if;
  return new_id;
exception when unique_violation then
  raise exception 'Ya existe un nombre o una abreviatura en esta lavandería' using errcode='23505';
end $$;

create or replace function nuvora_private.create_branch_order(p_shop uuid,p_branch uuid,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  v_id uuid;
  v_line jsonb;
  v_items jsonb := '[]';
  v_service public.services%rowtype;
  v_quantity numeric;
  v_total numeric := 0;
  effective jsonb;
begin
  if public.my_role(p_shop) is null or public.my_role(p_shop) not in ('owner','manager','cashier') then raise exception 'Permiso denegado'; end if;
  if p_branch is null then
    select id into p_branch from public.branches where laundry_id=p_shop and is_main and active;
  end if;
  perform 1 from public.branches where laundry_id=p_shop and id=p_branch and active and nuvora_private.branch_access(p_shop,p_branch) for share;
  if not found then raise exception 'Sucursal no autorizada'; end if;
  perform pg_advisory_xact_lock_shared(hashtextextended('commercial_catalog:'||p_shop::text,0));
  if p_due is null or p_due < now() or p_priority is null or p_priority not in ('normal','urgent') or coalesce(char_length(p_notes),0)>600
    or jsonb_typeof(p_lines) is distinct from 'array' then raise exception 'Datos de orden inválidos'; end if;
  if jsonb_array_length(p_lines) not between 1 and 30 then raise exception 'Selecciona de 1 a 30 líneas'; end if;
  perform 1 from public.customers where id=p_customer and laundry_id=p_shop and not archived for share;
  if not found then raise exception 'Cliente no disponible'; end if;
  for v_line in select * from jsonb_array_elements(p_lines) loop
    select * into v_service from public.services where id=(v_line->>'service_id')::uuid and laundry_id=p_shop and active for share;
    if not found then raise exception 'Servicio no disponible'; end if;
    if jsonb_typeof(v_line->'quantity') is distinct from 'number' then raise exception 'Cantidad inválida'; end if;
    v_quantity := (v_line->>'quantity')::numeric;
    if v_quantity not between 0.01 and 9999 or v_quantity<>round(v_quantity,v_service.quantity_precision) or coalesce(char_length(v_line->>'article'),0)>120 then
      raise exception 'Cantidad o artículo inválido';
    end if;
    effective:=nuvora_private.checked_catalog_price(p_shop,p_branch,p_customer,v_service,v_line);
    v_service.price:=(effective->>'price')::numeric;
    v_items := v_items || jsonb_build_array(jsonb_build_object('service_id',v_service.id,'name',v_service.name,'unit',v_service.unit,
      'quantity',v_quantity,'precision',v_service.quantity_precision,'price',v_service.price,'commercial',effective,'article',nullif(btrim(v_line->>'article'),'')));
    v_total := v_total + round(v_quantity*v_service.price,2);
  end loop;
  insert into public.orders(laundry_id,branch_id,customer_id,service_id,quantity,due_at,priority,notes,items_total)
    values(p_shop,p_branch,p_customer,(v_items->0->>'service_id')::uuid,(v_items->0->>'quantity')::numeric,p_due,p_priority,nullif(btrim(p_notes),''),v_total)
    returning id into v_id;
  insert into public.order_items(order_id,laundry_id,position,service_id,service_name,unit,quantity,unit_price,article,quantity_precision,commercial_price)
    select v_id,p_shop,idx,(item->>'service_id')::uuid,item->>'name',item->>'unit',(item->>'quantity')::numeric,(item->>'price')::numeric,item->>'article',(item->>'precision')::smallint,item->'commercial'
    from jsonb_array_elements(v_items) with ordinality as x(item,idx);
  return v_id;
end $$;

create or replace function nuvora_private.edit_item_order(p_shop uuid,p_order uuid,p_revision integer,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns void language plpgsql security definer set search_path='' as $$
declare
  ticket public.orders%rowtype;
  draft_id uuid;
  service public.services%rowtype;
  original public.order_items%rowtype;
  line jsonb;
  snapshots jsonb:='[]';
  quantity_value numeric;
  amount numeric:=0;
  effective jsonb;
  original_positions integer[]:='{}';
  original_position integer;
begin
  if coalesce(public.my_role(p_shop)::text,'') not in ('owner','manager','cashier') then raise exception 'Permiso denegado'; end if;
  select * into strict ticket from public.orders where laundry_id=p_shop and id=p_order and nuvora_private.branch_access(laundry_id,branch_id) for update;
  if ticket.paid_at is not null or ticket.status in ('completed','cancelled') or ticket.revision is distinct from p_revision then raise exception 'Orden cerrada o modificada'; end if;
  if p_due is null or (p_due is distinct from ticket.due_at and p_due<now()) or p_priority is null or p_priority not in ('normal','urgent') or char_length(p_notes)>600
    or jsonb_typeof(p_lines) is distinct from 'array' then raise exception 'Datos inválidos'; end if;
  if jsonb_array_length(p_lines) not between 1 and 30 then raise exception 'Selecciona entre 1 y 30 servicios'; end if;
  perform 1 from public.customers where id=p_customer and laundry_id=p_shop and not archived for share;
  if not found then raise exception 'Cliente no disponible'; end if;
  if p_customer<>ticket.customer_id and exists(select 1 from public.deliveries where order_id=p_order and laundry_id=p_shop) then raise exception 'La orden tiene delivery asociado'; end if;
  perform pg_advisory_xact_lock_shared(hashtextextended('commercial_catalog:'||p_shop::text,0));
  for line in select * from jsonb_array_elements(p_lines) loop
    effective:=null;
    if line ?| array['price','unit_price','total'] then raise exception 'El servidor determina el precio de cada servicio'; end if;
    select * into strict service from public.services where id=(line->>'service_id')::uuid and laundry_id=p_shop for share;
    if line->>'original_position' is not null then
      if p_customer<>ticket.customer_id and line->'retain_original_prices' is distinct from 'true'::jsonb then
        raise exception 'Confirma que deseas conservar las tarifas originales para el nuevo cliente';
      end if;
      original_position:=(line->>'original_position')::int;
      if original_position=any(original_positions) then raise exception 'Línea original duplicada'; end if;
      original_positions:=array_append(original_positions,original_position);
      select * into original from public.order_items where order_id=p_order and laundry_id=p_shop and position=original_position and service_id=service.id;
      if found then
        effective:=original.commercial_price;
        service.price:=original.unit_price;service.name:=original.service_name;service.unit:=original.unit;
        service.quantity_precision:=coalesce(original.quantity_precision,case when original.unit='kg' then 2 else 0 end);
      elsif ticket.items_total is null and service.id=ticket.service_id and line->>'original_position'='1' then service.price:=ticket.unit_price;service.name:=coalesce(ticket.service_name,service.name);
        service.unit:=service.initial_unit;service.quantity_precision:=case when service.initial_unit='kg' then 2 else 0 end;
      else raise exception 'Línea original inválida'; end if;
    else
      perform 1 from public.branches where laundry_id=p_shop and id=ticket.branch_id and active for share;
      if not found then raise exception 'Sucursal no disponible para añadir servicios'; end if;
      effective:=nuvora_private.checked_catalog_price(p_shop,ticket.branch_id,p_customer,service,line);
      service.price:=(effective->>'price')::numeric;
    end if;
    if jsonb_typeof(line->'quantity') is distinct from 'number' then raise exception 'Cantidad inválida'; end if;
    quantity_value:=(line->>'quantity')::numeric;
    if quantity_value not between 0.01 and 9999 or quantity_value<>round(quantity_value,service.quantity_precision) or char_length(line->>'article')>120 then raise exception 'Cantidad o artículo inválido'; end if;
    amount:=amount+round(quantity_value*service.price,2);
    snapshots:=snapshots||jsonb_build_array(jsonb_build_object('service_id',service.id,'service_name',service.name,'unit',service.unit,'quantity',quantity_value,'precision',service.quantity_precision,'unit_price',service.price,'commercial',effective,'article',nullif(btrim(line->>'article'),'')));
  end loop;
  if exists(select from public.invoices where order_id=p_order and status='issued')
    or exists(select from public.payments where order_id=p_order and status='confirmed') then
    raise exception 'La orden tiene movimientos financieros';
  end if;
  select id into draft_id from public.invoices where order_id=p_order and status='draft';
  if draft_id is not null then
    perform nuvora_private.discard_invoice_draft(p_order,draft_id,'Edición de la orden');
  end if;
  delete from public.order_items where order_id=p_order and laundry_id=p_shop;
  insert into public.order_items(order_id,laundry_id,position,service_id,service_name,unit,quantity,unit_price,article,quantity_precision,commercial_price)
    select p_order,p_shop,i,(v->>'service_id')::uuid,v->>'service_name',v->>'unit',(v->>'quantity')::numeric,(v->>'unit_price')::numeric,v->>'article',(v->>'precision')::smallint,nullif(v->'commercial','null'::jsonb) from jsonb_array_elements(snapshots) with ordinality as x(v,i);
  update public.orders set customer_id=p_customer,due_at=p_due,priority=p_priority,notes=nullif(btrim(p_notes),''),
    service_id=(snapshots->0->>'service_id')::uuid,service_name=snapshots->0->>'service_name',unit_price=(snapshots->0->>'unit_price')::numeric,
    quantity=(snapshots->0->>'quantity')::numeric,items_total=amount,revision=revision+1 where laundry_id=p_shop and id=p_order;
end $$;
