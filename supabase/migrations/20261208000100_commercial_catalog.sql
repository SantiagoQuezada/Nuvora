create sequence nuvora_private.catalog_service_number;
create sequence nuvora_private.catalog_category_number;

create table public.catalog_categories (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null references public.laundries,
  code text not null default ('CAT-' || nextval('nuvora_private.catalog_category_number'::regclass)),
  name text not null check (char_length(btrim(name)) between 2 and 100),
  description text check (char_length(description)<=500),
  sort_order integer not null default 0 check (sort_order between 0 and 9999),
  active boolean not null default true,
  unique(laundry_id,id),
  unique(laundry_id,code)
);
create unique index catalog_categories_name_uidx on public.catalog_categories(laundry_id,lower(btrim(name)));
create table public.catalog_units (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null references public.laundries,
  name text not null check (char_length(btrim(name)) between 2 and 100),
  abbreviation text not null check (char_length(btrim(abbreviation)) between 1 and 16),
  decimal_places smallint not null check (decimal_places between 0 and 2),
  active boolean not null default true,
  unique(laundry_id,id)
);
create unique index catalog_units_name_uidx on public.catalog_units(laundry_id,lower(btrim(name)));
create unique index catalog_units_abbreviation_uidx on public.catalog_units(laundry_id,lower(btrim(abbreviation)));
alter table public.catalog_categories enable row level security;
alter table public.catalog_units enable row level security;
revoke all on public.catalog_categories,public.catalog_units from public,anon,authenticated;
grant select on public.catalog_categories,public.catalog_units to authenticated;
create policy catalog_categories_read on public.catalog_categories for select to authenticated
  using (public.my_role(laundry_id) in ('owner','manager','cashier','operator'));
create policy catalog_units_read on public.catalog_units for select to authenticated
  using (public.my_role(laundry_id) in ('owner','manager','cashier','operator'));

create function nuvora_private.seed_commercial_catalog(shop uuid) returns void language sql set search_path='' as $$
  insert into public.catalog_categories(laundry_id,name,sort_order)
  select shop,n,i from unnest(array['Básico','Especializado','Hogar','Tratamientos','Extras']) with ordinality as names(n,i);
  insert into public.catalog_units(laundry_id,name,abbreviation,decimal_places)
  values (shop,'Pieza','pieza',0),(shop,'Kilogramo','kg',2),(shop,'Par','par',0),(shop,'Carga','carga',0);
$$;
select nuvora_private.seed_commercial_catalog(id) from public.laundries;
create function nuvora_private.seed_new_laundry_catalog() returns trigger language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.seed_commercial_catalog(new.id);
  return new;
end $$;
revoke all on function nuvora_private.seed_commercial_catalog(uuid),nuvora_private.seed_new_laundry_catalog() from public,anon,authenticated;
create trigger seed_new_laundry_catalog after insert on public.laundries for each row execute function nuvora_private.seed_new_laundry_catalog();

alter table public.services
  add column code text not null default ('SRV-' || nextval('nuvora_private.catalog_service_number'::regclass)),
  add column category_id uuid,
  add column unit_id uuid,
  add column quantity_precision smallint not null default 0 check (quantity_precision between 0 and 2),
  add column initial_unit text,
  add column description text check (char_length(description)<=500),
  add column duration_minutes integer check (duration_minutes between 1 and 10080),
  add column instructions text check (char_length(instructions)<=1000),
  add column created_at timestamptz not null default now(),
  add column updated_at timestamptz not null default now(),
  add column catalog_search text generated always as (lower(code||' '||name)) stored;
update public.services s set category_id=c.id,unit_id=u.id,quantity_precision=u.decimal_places,initial_unit=s.unit
from public.catalog_categories c,public.catalog_units u
where c.laundry_id=s.laundry_id and c.name=s.category and u.laundry_id=s.laundry_id and u.abbreviation=s.unit;
alter table public.services
  drop constraint services_unit_check,drop constraint services_category_check,
  alter column category_id set not null,alter column unit_id set not null,alter column initial_unit set not null,
  add constraint services_catalog_code_key unique(laundry_id,code),
  add constraint services_catalog_category_fkey foreign key(laundry_id,category_id) references public.catalog_categories(laundry_id,id),
  add constraint services_catalog_unit_fkey foreign key(laundry_id,unit_id) references public.catalog_units(laundry_id,id),
  add constraint services_price_finite check (price<>'NaN'::numeric);
create index services_catalog_category_idx on public.services(laundry_id,category_id);
create index services_catalog_unit_idx on public.services(laundry_id,unit_id);
create index services_catalog_list_idx on public.services(laundry_id,name,id);
alter table public.order_items add column quantity_precision smallint check (quantity_precision between 0 and 2);

drop policy services_create on public.services;
drop policy services_update on public.services;
revoke insert(laundry_id,name,unit,price,category),update(active) on public.services from authenticated;

create function nuvora_private.sync_service_catalog() returns trigger language plpgsql set search_path='' as $$
declare
  category_row public.catalog_categories;
  unit_row public.catalog_units;
begin
  select * into category_row from public.catalog_categories where laundry_id=new.laundry_id and
    (id=new.category_id or (new.category_id is null and lower(name)=lower(new.category)));
  select * into unit_row from public.catalog_units where laundry_id=new.laundry_id and
    (id=new.unit_id or (new.unit_id is null and lower(abbreviation)=lower(new.unit)));
  if category_row.id is null or unit_row.id is null then raise exception 'Selecciona una categoría y una unidad de esta lavandería'; end if;
  if new.active and (not category_row.active or not unit_row.active) then
    raise exception 'Para activar el servicio, selecciona una categoría y una unidad activas';
  end if;
  new.category_id:=category_row.id;
  new.unit_id:=unit_row.id;
  new.category:=category_row.name;
  new.unit:=unit_row.abbreviation;
  new.quantity_precision:=unit_row.decimal_places;
  if tg_op='INSERT' then new.initial_unit:=unit_row.abbreviation;
  else new.initial_unit:=old.initial_unit; new.updated_at:=clock_timestamp(); end if;
  return new;
end $$;
revoke all on function nuvora_private.sync_service_catalog() from public,anon,authenticated;
create trigger sync_service_catalog before insert or update on public.services for each row execute function nuvora_private.sync_service_catalog();

do $audit$ declare previous text;
begin
  select pg_get_expr(conbin,conrelid) into strict previous from pg_constraint
  where conrelid='public.audit_log'::regclass and conname='audit_log_action_check';
  alter table public.audit_log drop constraint audit_log_action_check;
  execute format('alter table public.audit_log add constraint audit_log_action_check check ((%s) or action in (''service_created'',''service_edited'',''service_price_changed'',''service_enabled'',''service_disabled'',''catalog_category_changed'',''catalog_unit_changed''))',previous);
end $audit$;

create function nuvora_private.save_commercial_catalog(shop uuid,kind text,target uuid,operation text,fields jsonb)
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
        perform nuvora_private.append_audit(shop,null,auth.uid(),'service_price_changed',target);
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
create function public.save_commercial_catalog(shop uuid,kind text,target uuid,operation text,fields jsonb)
returns uuid language sql security invoker set search_path='' as $$
  select nuvora_private.save_commercial_catalog(shop,kind,target,operation,fields)
$$;
revoke all on function public.save_commercial_catalog(uuid,text,uuid,text,jsonb),
  nuvora_private.save_commercial_catalog(uuid,text,uuid,text,jsonb) from public,anon,authenticated;
grant execute on function public.save_commercial_catalog(uuid,text,uuid,text,jsonb),
  nuvora_private.save_commercial_catalog(uuid,text,uuid,text,jsonb) to authenticated;


create or replace function nuvora_private.create_branch_order(p_shop uuid,p_branch uuid,p_customer uuid,p_due timestamptz,p_priority text,p_notes text,p_lines jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  v_id uuid;
  v_line jsonb;
  v_items jsonb := '[]';
  v_service public.services%rowtype;
  v_quantity numeric;
  v_total numeric := 0;
begin
  if public.my_role(p_shop) is null or public.my_role(p_shop) not in ('owner','manager','cashier') then raise exception 'Permiso denegado'; end if;
  if p_branch is not null and not exists(select 1 from public.branches where laundry_id=p_shop and id=p_branch and active and nuvora_private.branch_access(p_shop,p_branch)) then raise exception 'Sucursal no autorizada'; end if;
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
    v_items := v_items || jsonb_build_array(jsonb_build_object('service_id',v_service.id,'name',v_service.name,'unit',v_service.unit,
      'quantity',v_quantity,'precision',v_service.quantity_precision,'price',v_service.price,'article',nullif(btrim(v_line->>'article'),'')));
    v_total := v_total + round(v_quantity*v_service.price,2);
  end loop;
  insert into public.orders(laundry_id,branch_id,customer_id,service_id,quantity,due_at,priority,notes,items_total)
    values(p_shop,p_branch,p_customer,(v_items->0->>'service_id')::uuid,(v_items->0->>'quantity')::numeric,p_due,p_priority,nullif(btrim(p_notes),''),v_total)
    returning id into v_id;
  insert into public.order_items(order_id,laundry_id,position,service_id,service_name,unit,quantity,unit_price,article,quantity_precision)
    select v_id,p_shop,idx,(item->>'service_id')::uuid,item->>'name',item->>'unit',(item->>'quantity')::numeric,(item->>'price')::numeric,item->>'article',(item->>'precision')::smallint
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
  for line in select * from jsonb_array_elements(p_lines) loop
    select * into strict service from public.services where id=(line->>'service_id')::uuid and laundry_id=p_shop for share;
    if line->>'original_position' is not null then
      select * into original from public.order_items where order_id=p_order and laundry_id=p_shop and position=(line->>'original_position')::int and service_id=service.id;
      if found then service.price:=original.unit_price;service.name:=original.service_name;service.unit:=original.unit;
        service.quantity_precision:=coalesce(original.quantity_precision,case when original.unit='kg' then 2 else 0 end);
      elsif ticket.items_total is null and service.id=ticket.service_id and line->>'original_position'='1' then service.price:=ticket.unit_price;service.name:=coalesce(ticket.service_name,service.name);
        service.unit:=service.initial_unit;service.quantity_precision:=case when service.initial_unit='kg' then 2 else 0 end;
      else raise exception 'Línea original inválida'; end if;
    elsif not service.active then raise exception 'Servicio inactivo'; end if;
    if jsonb_typeof(line->'quantity') is distinct from 'number' then raise exception 'Cantidad inválida'; end if;
    quantity_value:=(line->>'quantity')::numeric;
    if quantity_value not between 0.01 and 9999 or quantity_value<>round(quantity_value,service.quantity_precision) or char_length(line->>'article')>120 then raise exception 'Cantidad o artículo inválido'; end if;
    amount:=amount+round(quantity_value*service.price,2);
    snapshots:=snapshots||jsonb_build_array(jsonb_build_object('service_id',service.id,'service_name',service.name,'unit',service.unit,'quantity',quantity_value,'precision',service.quantity_precision,'unit_price',service.price,'article',nullif(btrim(line->>'article'),'')));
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
  insert into public.order_items(order_id,laundry_id,position,service_id,service_name,unit,quantity,unit_price,article,quantity_precision)
    select p_order,p_shop,i,(v->>'service_id')::uuid,v->>'service_name',v->>'unit',(v->>'quantity')::numeric,(v->>'unit_price')::numeric,v->>'article',(v->>'precision')::smallint from jsonb_array_elements(snapshots) with ordinality as x(v,i);
  update public.orders set customer_id=p_customer,due_at=p_due,priority=p_priority,notes=nullif(btrim(p_notes),''),
    service_id=(snapshots->0->>'service_id')::uuid,service_name=snapshots->0->>'service_name',unit_price=(snapshots->0->>'unit_price')::numeric,
    quantity=(snapshots->0->>'quantity')::numeric,items_total=amount,revision=revision+1 where laundry_id=p_shop and id=p_order;
end $$;
