alter table public.customers add column document_no text check(document_no ~ '^[A-Z0-9]{5,24}$'),
  add column district text check(char_length(district)<=100), add column archived boolean not null default false;
create unique index customers_document_unique on public.customers(laundry_id,document_no) where document_no is not null and not archived;
grant insert(document_no,district) on public.customers to authenticated;
grant update(name,phone,email,address,document_no,district,archived) on public.customers to authenticated;
create policy customers_edit on public.customers for update to authenticated
using (not archived and public.my_role(laundry_id) in ('owner','manager','operator'))
with check (public.my_role(laundry_id) in ('owner','manager','operator') and (not archived or public.my_role(laundry_id) in ('owner','manager')));
create function nuvora_private.check_customer_contact() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op='UPDATE' and new.archived and not old.archived then return new; end if;
 if new.phone is not null and (new.phone !~ '^[+0-9 ().-]+$' or length(regexp_replace(new.phone,'[^0-9]','','g')) not between 7 and 15) then
 raise exception 'Teléfono inválido'; end if;
 return new;
end $$;
create trigger customer_contact before insert or update of phone on public.customers for each row execute function nuvora_private.check_customer_contact();
create function public.client_directory(p_shop uuid) returns table(id uuid,name text,phone text,email text,address text,document_no text,district text,created_at timestamptz,orders_count bigint,spent numeric,last_order timestamptz)
language sql stable security invoker set search_path='' as $$
select c.id,c.name,c.phone,c.email,c.address,c.document_no,c.district,c.created_at,count(o.id),coalesce(sum(o.total) filter(where o.paid_at is not null),0),max(o.created_at)
from public.customers c left join public.orders o on o.laundry_id=c.laundry_id and o.customer_id=c.id where c.laundry_id=p_shop and not c.archived group by c.id
$$;
revoke all on function public.client_directory(uuid) from public,anon;
grant execute on function public.client_directory(uuid) to authenticated;
alter policy orders_create on public.orders with check (public.my_role(laundry_id) in ('owner','manager','operator') and exists(select 1 from public.customers c where c.id=customer_id and c.laundry_id=orders.laundry_id and not c.archived));
