-- Shared directory, scoped commercial activity. Historical orders and ledgers stay untouched.
alter table public.customers
  add column location_hint text check (length(location_hint)<=240),
  add column service_notes text check (length(service_notes)<=500),
  add column contact_phone text,
  add column record_revision bigint not null default 0;

create index customers_directory_name on public.customers(laundry_id,name,id);
create index customers_directory_created on public.customers(laundry_id,created_at desc,id);
create index customers_directory_phone on public.customers(laundry_id,(regexp_replace(phone,'[^0-9]','','g'))) where phone is not null;
create index customers_directory_email on public.customers(laundry_id,lower(email)) where email is not null;
create index orders_customer_activity on public.orders(laundry_id,customer_id,branch_id,created_at desc);

create function nuvora_private.customer_revision() returns trigger language plpgsql set search_path='' as $$
begin
  new.record_revision:=old.record_revision+1;
  return new;
end $$;
revoke all on function nuvora_private.customer_revision() from public,anon,authenticated;
create trigger customer_revision before update on public.customers for each row execute function nuvora_private.customer_revision();

create function nuvora_private.customer_page(shop uuid,branch uuid,search text,page_start integer,
  state_filter text,sort_by text,with_stats boolean)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare response jsonb; term text:=translate(lower(btrim(coalesce(search,''))),'áéíóúüñ','aeiouun');
  digits text:=regexp_replace(term,'[^0-9]','','g');
  doc text:=regexp_replace(term,'[ -]','','g');
  permitted uuid[];
begin
  if coalesce(public.my_role(shop)::text,'') not in ('owner','manager','cashier','operator') then
    raise insufficient_privilege;
  end if;
  select array_agg(b.id) into permitted from public.branches b where b.laundry_id=shop
    and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id);
  if permitted is null then raise insufficient_privilege; end if;
  if page_start is null or page_start<0 or length(search)>120 or state_filter is null
    or state_filter not in ('active','archived','all') or sort_by is null or sort_by not in ('name','recent','last','orders') then
    raise exception 'Filtros de clientes inválidos';
  end if;
  with activity as materialized (
    select o.customer_id,count(*) as cnt,max(o.created_at) as last_order
    from public.orders o where o.laundry_id=shop and o.branch_id=any(permitted)
      and (with_stats or sort_by in ('last','orders')) group by o.customer_id
  ), matching as materialized (
    select c.id,c.name,c.created_at,a.last_order,a.cnt
    from public.customers c left join activity a on a.customer_id=c.id
    where c.laundry_id=shop and (state_filter='all' or c.archived=(state_filter='archived'))
    and (term='' or strpos(translate(lower(c.name),'áéíóúüñ','aeiouun'),term)>0
      or strpos(lower(c.email),term)>0 or (doc<>'' and strpos(lower(c.document_no),doc)>0)
      or (digits<>'' and term ~ '^[0-9+ ().-]+$' and
        (strpos(regexp_replace(c.phone,'[^0-9]','','g'),digits)>0 or strpos(c.contact_phone,digits)>0)))
  ), page as (
    select id,row_number() over w as pos from matching
    window w as (order by case when sort_by='recent' then created_at end desc,
      case when sort_by='last' then last_order end desc nulls last,
      case when sort_by='orders' then coalesce(cnt,0) end desc,name,id)
    order by pos limit 25 offset page_start
  )
  select jsonb_build_object('total',(select count(*) from matching),
    'stats',case when with_stats then (select jsonb_build_object(
      'customers',count(*),'archived',count(*) filter(where c.archived),
      'orders',coalesce(sum(a.cnt),0),'active',count(*) filter(where a.last_order>=
      date_trunc('month',now() at time zone 'America/Santo_Domingo') at time zone 'America/Santo_Domingo'))
      from public.customers c left join activity a on a.customer_id=c.id where c.laundry_id=shop) end,
    'rows',coalesce(jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'phone',c.phone,
      'email',c.email,'district',c.district,'created_at',c.created_at,'archived',c.archived,'record_revision',c.record_revision,
      'orders_count',coalesce(a.cnt,0),'last_order',a.last_order) order by p.pos),'[]'::jsonb)) into response
  from page p join public.customers c on c.id=p.id
  left join lateral (select count(*) cnt,max(o.created_at) last_order from public.orders o
    where o.laundry_id=shop and o.branch_id=any(permitted) and o.customer_id=c.id) a on true;
  return response;
end $$;

create function nuvora_private.customer_profile(shop uuid,branch uuid,person uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare staff text:=public.my_role(shop)::text; info jsonb; ledger jsonb; permitted uuid[];
begin
  if coalesce(staff,'') not in ('owner','manager','cashier','operator') then raise insufficient_privilege; end if;
  select array_agg(b.id) into permitted from public.branches b where b.laundry_id=shop
    and (branch is null or b.id=branch) and nuvora_private.branch_access(shop,b.id);
  if permitted is null then raise insufficient_privilege; end if;
  select jsonb_build_object('id',c.id,'name',c.name,'phone',c.phone,'contact_phone',c.contact_phone,
    'email',c.email,'address',c.address,'location_hint',c.location_hint,'district',c.district,'service_notes',c.service_notes,
    'document_type',c.document_type,'document_no',case when staff<>'operator' then c.document_no end,
    'record_revision',c.record_revision,'archived',c.archived,'created_at',c.created_at)
  into info from public.customers c where c.id=person and c.laundry_id=shop;
  if info is null then raise insufficient_privilege; end if;
  if staff in ('owner','manager','cashier') and exists(select from nuvora_private.billing_enabled where laundry_id=shop) then
    with movements as (
      select currency,
        sum(case kind when 'invoice' then amount when 'credit_note' then -amount else 0 end) billed,
        sum(case kind when 'payment' then amount when 'payment_void' then -amount when 'refund' then -amount else 0 end) collected
      from nuvora_private.financial_movements where laundry_id=shop and customer_id=person and branch_id=any(permitted) group by currency
    ), debts as (
      select currency,sum(balance) pending from nuvora_private.receivable_balances
      where laundry_id=shop and customer_id=person and branch_id=any(permitted) group by currency
    ), funds as (
      select * from public.customer_available_balances(shop,branch,person)
    )
    select coalesce(jsonb_agg(jsonb_build_object('currency',currency,'billed',coalesce(billed,0),
      'collected',coalesce(collected,0),'pending',coalesce(pending,0),'free',coalesce(free,0),
      'reserved',coalesce(reserved,0)) order by currency),'[]'::jsonb)
    into ledger from movements full join debts using(currency) full join funds using(currency);
  end if;
  select info||jsonb_build_object('finance',ledger,'orders_count',count(*),'last_order',max(o.created_at)) into info
    from public.orders o where o.laundry_id=shop and o.customer_id=person and o.branch_id=any(permitted);
  return info;
end $$;

create function nuvora_private.customer_change(shop uuid,branch uuid,person uuid,expected bigint,operation text,fields jsonb,confirmed boolean)
returns uuid language plpgsql security definer set search_path='' as $$
declare
  staff text:=public.my_role(shop)::text;
  previous public.customers%rowtype;
  label text:=regexp_replace(btrim(fields->>'name'),'[[:space:]]+',' ','g');
  primary_phone text:=nullif(regexp_replace(fields->>'phone','[^0-9]','','g'),'');
  extra text:=nullif(regexp_replace(fields->>'contact_phone','[^0-9]','','g'),'');
  mail text:=nullif(lower(btrim(fields->>'email')),'');
  kind text:=fields->>'document_type';
  document text:=nullif(upper(regexp_replace(fields->>'document_no','[ -]','','g')),'');
  street text:=nullif(btrim(fields->>'address'),'');
  sector text:=nullif(btrim(fields->>'district'),'');
  hint text:=nullif(btrim(fields->>'location_hint'),'');
  notes text:=nullif(btrim(fields->>'service_notes'),'');
begin
  if coalesce(staff,'') not in ('owner','manager','cashier')
    or not exists(select from public.branches b where b.laundry_id=shop and (branch is null or b.id=branch)
      and nuvora_private.branch_access(shop,b.id)) then raise insufficient_privilege; end if;
  if operation is null or operation not in ('create','edit','archive','restore')
    or (operation='create')<>(person is null) then raise invalid_parameter_value; end if;
  if operation in ('archive','restore') and staff not in ('owner','manager') then raise insufficient_privilege; end if;
  if person is not null then
    select * into previous from public.customers c where c.id=person and c.laundry_id=shop for update;
    if not found or previous.record_revision is distinct from expected or previous.archived<>(operation='restore') then
      raise exception 'Ficha desactualizada' using errcode='P4090';
    end if;
    if operation in ('archive','restore') then
      update public.customers set archived=(operation='archive') where id=person and laundry_id=shop;
      return person;
    end if;
  end if;
  if label is null or length(label) not between 2 and 120 or label !~ '[A-Za-zÁÉÍÓÚÑáéíóúñüÜ]'
    or length(street)>300 or length(sector)>100 or length(hint)>240 or length(notes)>500
    or length(mail)>254 or mail !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
    or kind is null or kind not in ('cedula','passport')
    or (document is not null and (document is distinct from previous.document_no or kind<>previous.document_type)
      and case when kind='cedula' then document !~ '^[0-9]{11}$' else document !~ '^[A-Z0-9]{5,24}$' end)
    or (extra is not null and primary_phone is null) or extra=primary_phone
    or exists(select from unnest(array[fields->>'phone',fields->>'contact_phone']) v
      where btrim(v)<>'' and (v !~ '^[+0-9 ().-]+$' or length(regexp_replace(v,'[^0-9]','','g')) not between 7 and 15))
    then raise invalid_parameter_value using message='Comprueba los datos del cliente'; end if;
  if not coalesce(confirmed,false) and exists(select from public.customers c where c.laundry_id=shop
    and c.id is distinct from person and (lower(c.name)=lower(label)
      or (mail is not null and lower(c.email)=mail)
      or regexp_replace(c.phone,'[^0-9]','','g') in (primary_phone,extra)
      or c.contact_phone in (primary_phone,extra))) then
    raise exception 'Posible coincidencia de cliente' using errcode='P4091';
  end if;
  if person is null then
    insert into public.customers(laundry_id,name,phone,contact_phone,email,address,district,location_hint,service_notes,document_type,document_no)
      values(shop,label,primary_phone,extra,mail,street,sector,hint,notes,kind,document) returning id into person;
  else
    update public.customers set name=label,phone=primary_phone,contact_phone=extra,email=mail,address=street,district=sector,
      location_hint=hint,service_notes=notes,document_type=kind,document_no=document where laundry_id=shop and id=person;
  end if;
  return person;
end $$;

create function public.customer_page(shop uuid,branch uuid,search text,page_start integer,state_filter text,sort_by text,with_stats boolean)
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.customer_page(shop,branch,search,page_start,state_filter,sort_by,with_stats)
$$;
revoke all on function public.customer_page(uuid,uuid,text,integer,text,text,boolean),nuvora_private.customer_page(uuid,uuid,text,integer,text,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.customer_page(uuid,uuid,text,integer,text,text,boolean),nuvora_private.customer_page(uuid,uuid,text,integer,text,text,boolean) to authenticated;

create function public.customer_profile(shop uuid,branch uuid,person uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
  select nuvora_private.customer_profile(shop,branch,person)
$$;
revoke all on function public.customer_profile(uuid,uuid,uuid),nuvora_private.customer_profile(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.customer_profile(uuid,uuid,uuid),nuvora_private.customer_profile(uuid,uuid,uuid) to authenticated;

create function public.customer_change(shop uuid,branch uuid,person uuid,expected bigint,operation text,fields jsonb,confirmed boolean)
returns uuid language sql volatile security invoker set search_path='' as $$
  select nuvora_private.customer_change(shop,branch,person,expected,operation,fields,confirmed)
$$;
revoke all on function public.customer_change(uuid,uuid,uuid,bigint,text,jsonb,boolean),nuvora_private.customer_change(uuid,uuid,uuid,bigint,text,jsonb,boolean) from public,anon,authenticated,service_role;
grant execute on function public.customer_change(uuid,uuid,uuid,bigint,text,jsonb,boolean),nuvora_private.customer_change(uuid,uuid,uuid,bigint,text,jsonb,boolean) to authenticated;
