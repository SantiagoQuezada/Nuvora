create table public.catalog_discounts (
  id uuid primary key default gen_random_uuid(),
  laundry_id uuid not null references public.laundries,
  code text not null,
  name text not null check(length(name) between 2 and 100),
  description text check(length(description)<=500),
  kind text not null check(kind in ('percent','fixed')),
  value numeric not null check(value>0 and value<=999999999999.99 and scale(value)<=2),
  maximum_amount numeric check(maximum_amount>0 and maximum_amount<=999999999999.99 and scale(maximum_amount)<=2),
  minimum_amount numeric not null default 0 check(minimum_amount between 0 and 999999999999.99 and scale(minimum_amount)<=2),
  starts_on date check(isfinite(starts_on)),
  ends_on date check(isfinite(ends_on)),
  needs_approval boolean not null default false,
  stackable boolean not null default false,
  active boolean not null default true,
  revision integer not null default 1,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  check(kind<>'percent' or value<=100),
  check(ends_on is null or starts_on is null or ends_on>=starts_on),
  unique(laundry_id,id),
  unique(laundry_id,code)
);

do $$
declare relation text; parent text;
begin
  for relation,parent in select * from (values
    ('services','services'),('categories','catalog_categories'),('branches','branches'),
    ('customers','customers'),('lists','catalog_price_lists')
  ) s(relation,parent) loop
    execute format('create table public.catalog_discount_%1$I (
      laundry_id uuid not null, discount_id uuid not null, target_id uuid not null,
      primary key(laundry_id,discount_id,target_id),
      foreign key(laundry_id,discount_id) references public.catalog_discounts(laundry_id,id),
      foreign key(laundry_id,target_id) references public.%2$I(laundry_id,id)
    )',relation,parent);
    execute format('create index on public.catalog_discount_%I(laundry_id,target_id)',relation);
  end loop;
end $$;

-- Keep draft selections and approval binding separate from the existing manual discount slots.
create table public.invoice_catalog_discounts (
  invoice_id uuid not null, laundry_id uuid not null, order_id uuid not null, discount_id uuid not null,
  applied_by uuid not null, authorized_by uuid, authorized_at timestamptz,
  approval_signature text, current_signature text,
  primary key(invoice_id,discount_id),
  foreign key(invoice_id,laundry_id,order_id) references public.invoices(id,laundry_id,order_id) on delete cascade,
  foreign key(laundry_id,discount_id) references public.catalog_discounts(laundry_id,id),
  check((authorized_by is null)=(approval_signature is null) and (authorized_by is null)=(authorized_at is null))
);
create index on public.invoice_catalog_discounts(laundry_id,discount_id);
alter table public.invoices add column configured_discounts jsonb;

create table public.catalog_discount_history (
  audit_id bigint primary key references public.audit_log(id),
  laundry_id uuid not null,
  discount_id uuid not null,
  previous jsonb,
  after_snapshot jsonb not null,
  foreign key(laundry_id,discount_id) references public.catalog_discounts(laundry_id,id)
);
create index on public.catalog_discount_history(laundry_id,discount_id,audit_id desc);

do $$
declare relation text; prior text;
begin
  foreach relation in array array['catalog_discounts','catalog_discount_services','catalog_discount_categories','catalog_discount_branches',
    'catalog_discount_customers','catalog_discount_lists','invoice_catalog_discounts','catalog_discount_history'] loop
    execute format('alter table public.%I enable row level security',relation);
    execute format('revoke all on public.%I from public,anon,authenticated',relation);
  end loop;
  select pg_get_expr(conbin,conrelid) into strict prior from pg_constraint
    where conrelid='public.audit_log'::regclass and conname='audit_log_action_check';
  alter table public.audit_log drop constraint audit_log_action_check;
  execute format('alter table public.audit_log add constraint audit_log_action_check
    check ((%s) or action in (''catalog_discount_created'',''catalog_discount_changed'',''catalog_discount_enabled'',''catalog_discount_disabled''))',prior);
end $$;

create function nuvora_private.discount_scope(shop uuid, selected uuid) returns jsonb
language sql stable set search_path='' as $$
  select jsonb_build_object(
    'services',array(select target_id from public.catalog_discount_services where laundry_id=shop and discount_id=selected order by target_id),
    'categories',array(select target_id from public.catalog_discount_categories where laundry_id=shop and discount_id=selected order by target_id),
    'branches',array(select target_id from public.catalog_discount_branches where laundry_id=shop and discount_id=selected order by target_id),
    'customers',array(select target_id from public.catalog_discount_customers where laundry_id=shop and discount_id=selected order by target_id),
    'lists',array(select target_id from public.catalog_discount_lists where laundry_id=shop and discount_id=selected order by target_id))
$$;

create function nuvora_private.manage_catalog_discount(shop uuid, operation text, selected uuid, fields jsonb)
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
    insert into public.catalog_discounts(laundry_id,code,name,description,kind,value,maximum_amount,minimum_amount,starts_on,ends_on,needs_approval,stackable,active)
      values(shop,code_value,btrim(fields->>'name'),nullif(btrim(fields->>'description'),''),
        fields->>'kind',(fields->>'value')::numeric,(fields->>'maximum_amount')::numeric,coalesce((fields->>'minimum_amount')::numeric,0),
        (fields->>'starts_on')::date,(fields->>'ends_on')::date,(fields->>'needs_approval')::boolean,(fields->>'stackable')::boolean,(fields->>'active')::boolean)
      returning id into row_id;
    event:='catalog_discount_created';
  else
    update public.catalog_discounts set name=btrim(fields->>'name'),description=nullif(btrim(fields->>'description'),''),
      kind=fields->>'kind',value=(fields->>'value')::numeric,maximum_amount=(fields->>'maximum_amount')::numeric,
      minimum_amount=coalesce((fields->>'minimum_amount')::numeric,0),starts_on=(fields->>'starts_on')::date,ends_on=(fields->>'ends_on')::date,
      needs_approval=(fields->>'needs_approval')::boolean,stackable=(fields->>'stackable')::boolean,active=(fields->>'active')::boolean,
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

create function public.manage_catalog_discount(shop uuid, operation text, selected uuid, fields jsonb)
returns jsonb language sql security invoker set search_path='' as $$
  select nuvora_private.manage_catalog_discount(shop,operation,selected,fields)
$$;
revoke all on function nuvora_private.discount_scope(uuid,uuid),nuvora_private.manage_catalog_discount(uuid,text,uuid,jsonb),
  public.manage_catalog_discount(uuid,text,uuid,jsonb) from public,anon,authenticated;
grant execute on function nuvora_private.manage_catalog_discount(uuid,text,uuid,jsonb),public.manage_catalog_discount(uuid,text,uuid,jsonb) to authenticated;

create function nuvora_private.catalog_discount_lines(inv public.invoices, scope jsonb)
returns table(id uuid,line_position integer,gross_amount numeric)
language sql stable set search_path='' as $$
  select i.id,i.position,i.gross_amount from public.invoice_items i
  left join public.services s on s.laundry_id=i.laundry_id and s.id=i.service_id
  left join public.order_items o on o.order_id=i.order_id and o.position=i.order_position and o.laundry_id=i.laundry_id
  left join public.catalog_customer_lists c on c.laundry_id=inv.laundry_id and c.customer_id=inv.customer_id
  left join public.catalog_price_lists l on l.laundry_id=c.laundry_id and l.id=c.list_id and l.active
  where i.invoice_id=inv.id and
    (scope->'branches'='[]'::jsonb or (scope->'branches') ? inv.branch_id::text) and
    (scope->'customers'='[]'::jsonb or (scope->'customers') ? inv.customer_id::text) and
    (scope->'services'='[]'::jsonb or (scope->'services') ? i.service_id::text) and
    (scope->'categories'='[]'::jsonb or (scope->'categories') ? s.category_id::text) and
    (scope->'lists'='[]'::jsonb or (scope->'lists') ? coalesce(o.commercial_price->>'list_id',l.id::text))
$$;

create function nuvora_private.apply_catalog_discounts(inv public.invoices, discounts jsonb) returns jsonb
language plpgsql set search_path='' as $$
declare
  rule record;
  line record;
  context jsonb;
  signature text;
  selected_scope jsonb;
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
  incompatible boolean;
  asof date:=(statement_timestamp() at time zone 'America/Santo_Domingo')::date;
begin
  if not exists(select 1 from public.invoice_catalog_discounts where invoice_id=inv.id) then
    if inv.configured_discounts is not null then update public.invoices set configured_discounts=null where id=inv.id; end if;
    return discounts;
  end if;
  select jsonb_build_object('invoice',inv.id,'revision',inv.revision,'terms',jsonb_build_array(inv.payment_condition,inv.due_at),
    'manual',(select jsonb_agg(jsonb_build_array(m.id,m.kind,m.value,m.reason,m.applied_amount) order by m.id)
      from public.invoice_discounts m where m.invoice_id=inv.id),
    'rules',jsonb_agg(jsonb_build_array(d.id,d.revision) order by d.id)),
    bool_or(not d.stackable) and (count(*)>1 or exists(select 1 from public.invoice_discounts where invoice_id=inv.id))
  into context,incompatible
  from public.invoice_catalog_discounts x join public.catalog_discounts d on d.laundry_id=x.laundry_id and d.id=x.discount_id
  where x.invoice_id=inv.id;
  for rule in
    select d.*,x.applied_by,x.authorized_by,x.authorized_at,x.approval_signature
    from public.invoice_catalog_discounts x join public.catalog_discounts d on d.laundry_id=x.laundry_id and d.id=x.discount_id
    where x.invoice_id=inv.id order by d.code,d.id
  loop
    selected_scope:=nuvora_private.discount_scope(inv.laundry_id,rule.id);
    select array_agg(i.id order by i.line_position),sum(i.gross_amount),sum(i.gross_amount-(discounts->>i.id::text)::numeric)
      into eligible,gross,available from nuvora_private.catalog_discount_lines(inv,selected_scope) i;
    signature:=md5(jsonb_build_array(context,eligible,gross,available,inv.currency,rule.id)::text);
    approved:=rule.approval_signature is not distinct from signature and exists(
      select 1 from public.memberships m where m.laundry_id=inv.laundry_id and m.user_id=rule.authorized_by and m.active
        and nuvora_private.account_ready(m.user_id) and (m.role='owner' or (m.role='manager' and exists(
          select 1 from public.membership_branches a where (a.laundry_id,a.user_id,a.branch_id)=(m.laundry_id,m.user_id,inv.branch_id)
        )))
    );
    rule_state:=case when incompatible then 'incompatible'
      when not rule.active or asof<rule.starts_on or asof>rule.ends_on
        or gross is null or gross<rule.minimum_amount then 'ineligible'
      when rule.needs_approval and not approved then 'pending'
      else 'applied' end;
    amount:=0;
    if rule_state='applied' then
      amount:=least(available,case when rule.kind='fixed' then rule.value else round(available*rule.value/100,2) end,
        coalesce(rule.maximum_amount,available));
      if amount>0 then
        running:=0;
        allocated:=0;
        for line in select i.id,i.gross_amount-(discounts->>i.id::text)::numeric as balance from public.invoice_items i
          where i.invoice_id=inv.id and i.id=any(eligible) order by i.position loop
          running:=running+line.balance;
          portion:=round(amount*running/available,2)-allocated;
          allocated:=allocated+portion;
          discounts:=jsonb_set(discounts,array[line.id::text],to_jsonb((discounts->>line.id::text)::numeric+portion));
        end loop;
      end if;
    end if;
    update public.invoice_catalog_discounts set current_signature=signature where invoice_id=inv.id and discount_id=rule.id;
    snapshots:=snapshots||jsonb_build_array(jsonb_build_object(
      'id',rule.id,'code',rule.code,'name',rule.name,'kind',rule.kind,'value',rule.value,'amount',amount,
      'currency',inv.currency,'state',rule_state,'revision',rule.revision,'eligible_line_ids',eligible,
      'scope',(select jsonb_object_agg(key,value<>'[]'::jsonb) from jsonb_each(selected_scope)),
      'maximum',rule.maximum_amount,'minimum',rule.minimum_amount,'starts_on',rule.starts_on,'ends_on',rule.ends_on,
      'needs_approval',rule.needs_approval,'stackable',rule.stackable,'applied_by',rule.applied_by,
      'authorized_by',case when approved then rule.authorized_by end,'authorized_at',case when approved then rule.authorized_at end));
  end loop;
  update public.invoices set configured_discounts=snapshots where id=inv.id;
  return discounts;
end $$;

create function nuvora_private.eligible_catalog_discounts(inv public.invoices) returns jsonb
language sql stable set search_path='' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id',d.id,'code',d.code,'name',d.name,'kind',d.kind,'value',d.value,
    'needs_approval',d.needs_approval) order by d.name,d.code),'[]')
  from public.catalog_discounts d
  cross join lateral (
    select sum(i.gross_amount) gross from nuvora_private.catalog_discount_lines(inv,nuvora_private.discount_scope(inv.laundry_id,d.id)) i
  ) eligible
  where d.laundry_id=inv.laundry_id and d.active and eligible.gross is not null and eligible.gross>=d.minimum_amount
    and (d.starts_on is null or d.starts_on<=(statement_timestamp() at time zone 'America/Santo_Domingo')::date)
    and (d.ends_on is null or d.ends_on>=(statement_timestamp() at time zone 'America/Santo_Domingo')::date)
    and not exists(select 1 from public.invoice_catalog_discounts a where a.invoice_id=inv.id and a.discount_id=d.id)
    and (d.stackable or (
      not exists(select 1 from public.invoice_catalog_discounts a where a.invoice_id=inv.id) and
      not exists(select 1 from public.invoice_discounts m where m.invoice_id=inv.id)))
    and not exists(select 1 from public.invoice_catalog_discounts a join public.catalog_discounts selected
      on selected.laundry_id=a.laundry_id and selected.id=a.discount_id where a.invoice_id=inv.id and not selected.stackable)
$$;

revoke all on function nuvora_private.catalog_discount_lines(public.invoices,jsonb),
  nuvora_private.apply_catalog_discounts(public.invoices,jsonb),nuvora_private.eligible_catalog_discounts(public.invoices) from public,anon,authenticated;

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
 taxed as (select c.*,case when rate is null then 0 when included then price-round(price/(1+rate/100),2) else round(price*rate/100,2) end tax from calc c)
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

create function nuvora_private.catalog_review_quote(invoice_id uuid) returns jsonb
language sql stable set search_path='' as $$
  select jsonb_build_object('order',i.order_id,'revision',i.revision,'currency',i.currency,
    'condition',i.payment_condition,'due',i.due_at,
    'advances',coalesce((select sum(nuvora_private.net_payment(p)) from public.payments p
      where p.order_id=i.order_id and p.status='confirmed' and p.currency=i.currency),0),
    'subtotal',i.subtotal,'discount',i.discount_total,'tax',i.tax_total,'total',i.total,
    'lines',(select jsonb_agg(jsonb_build_object('id',l.id,'name',l.description_snapshot,'discount',l.discount_amount,
      'tax',l.tax_amount,'taxRate',t.tax_rate_snapshot,'taxCode',t.tax_code_snapshot,'included',t.included,'total',l.total)
      order by l.position) from public.invoice_items l left join public.invoice_item_taxes t on t.invoice_item_id=l.id where l.invoice_id=i.id),
    'discounts',(select coalesce(jsonb_agg(jsonb_build_object('line',d.invoice_item_id,'kind',d.kind,'value',d.value) order by d.id),'[]')
      from public.invoice_discounts d where d.invoice_id=i.id))
  || case when i.configured_discounts is null then '{}'::jsonb else jsonb_build_object('configured',i.configured_discounts) end
  from public.invoices i where i.id=invoice_id
$$;
revoke all on function nuvora_private.catalog_review_quote(uuid) from public,anon,authenticated;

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
  commercial_action boolean:=command in ('draft_catalog_apply','draft_catalog_authorize','draft_catalog_remove');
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
    if command='draft_catalog_apply' then
      available:=nuvora_private.eligible_catalog_discounts(inv);
      if not exists(select 1 from jsonb_array_elements(available) a where a->>'id'=selection::text) then
        raise exception 'El descuento ya está aplicado o no es elegible para esta factura';
      end if;
      insert into public.invoice_catalog_discounts(invoice_id,laundry_id,order_id,discount_id,applied_by)
        values(inv.id,shop,ord.id,selection,actor);
    elsif command='draft_catalog_remove' then
      delete from public.invoice_catalog_discounts where invoice_id=inv.id and discount_id=selection;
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
        on (d.laundry_id,d.id)=(x.laundry_id,x.discount_id) where x.invoice_id=inv.id and not d.stackable) then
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
    if exists(select 1 from jsonb_array_elements(quote->'configured') item where item.value->>'state'<>'applied') then
      raise exception 'Autoriza o quita los descuentos pendientes antes de emitir';
    end if;
    return to_jsonb(nuvora_private.issue_invoice(shop,ord.id,inv.id));
  end if;
  if public.my_role(shop) in ('owner','manager') then
    quote:=quote||jsonb_build_object('available_discounts',nuvora_private.eligible_catalog_discounts(inv));
  end if;
  return quote||jsonb_build_object('review',review_token);
end $$;

create or replace function nuvora_private.dispatch_billing(shop uuid, branch uuid, command text, payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  perform nuvora_private.billing_scope(shop,branch);
  if command in ('collect','collect_batch','apply_funds','draft','draft_discard','draft_review','draft_discount',
    'draft_update_terms','issue','credit_line','credit_batch','refund_item','void_payment','tax_save','collection_status','collection_close') then
    perform nuvora_private.lock_billing_ledger(shop);
  end if;
  if command in ('collect','collect_batch') and exists(
    select from nuvora_private.closed_collection_attempts
    where laundry_id=shop and request_key=(payload->>'key')::uuid
  ) then raise exception 'Esta operación se cerró sin registrar un cobro' using errcode='NV003'; end if;
  return case
    when command in ('sales_metrics','sales_history','sales_due','sales_advance') then nuvora_private.sales_billing(shop,branch,command,payload)
    when command in ('collection_status','collection_close') then nuvora_private.recover_collection(shop,branch,command,payload)
    when command in ('collect_batch','apply_funds') then nuvora_private.allocate_billing_batch(shop,branch,command,payload)
    when command in ('batch_targets','funds') then nuvora_private.billing_batch_options(shop,branch,command,payload)
    when command='orders' then nuvora_private.billing_orders_with_status(shop,branch,payload)
    when command='collect' then nuvora_private.collect_reviewed_order(shop,branch,payload)
    when command in ('tax_access','tax_services','tax_save') then nuvora_private.configure_service_tax(shop,branch,command,payload)
    when command in ('draft','draft_discard') then nuvora_private.change_invoice_draft(shop,branch,command,payload)
    when command in ('draft_review','draft_discount','draft_update_terms','draft_catalog_apply','draft_catalog_authorize','draft_catalog_remove','issue') then nuvora_private.review_billing_draft(shop,branch,command,payload)
    when command='credit_batch' then to_jsonb(nuvora_private.issue_credit_batch(shop,branch,payload))
    when command in ('refund_item','void_payment') then nuvora_private.confirm_payment_correction(shop,branch,command,payload)
    when command in ('credit_notes','credit_document','refund_documents','refund_document')
      then nuvora_private.correction_documents(shop,branch,command,payload)
    when command in ('correction_access','credit_options','payment_options','credit_line')
      then nuvora_private.billing_corrections(shop,branch,command,payload)
    else nuvora_private.bill_operations(shop,branch,command,payload)
  end;
end $$;
