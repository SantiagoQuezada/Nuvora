-- A stable RPC evaluates a single MVCC snapshot. It never writes audit entries
-- or balances. Each finding retains the ledger and document IDs needed to audit it.
create or replace function nuvora_private.cash_reconciliation(shop uuid, filters jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare
  staff public.staff_role:=public.my_role(shop); sender uuid:=auth.uid();
  branch_key uuid:=(filters->>'branch')::uuid; register_key uuid:=(filters->>'register')::uuid;
  shift_key uuid:=(filters->>'shift')::uuid; target uuid:=(filters->>'id')::uuid;
  turn_number bigint:=(filters->>'turn_number')::bigint;
  curr text:=nullif(filters->>'currency',''); status_filter text:=coalesce(filters->>'status','difference');
  event_filter text:=nullif(filters->>'kind','');
  business_day date:=(statement_timestamp() at time zone 'America/Santo_Domingo')::date;
  first_day date:=coalesce((filters->>'from')::date,business_day-29);
  last_day date:=coalesce((filters->>'to')::date,business_day);
  first_at timestamptz; next_at timestamptz; cutover timestamptz;
  turn_filter boolean:=register_key is not null or shift_key is not null or turn_number is not null;
  unassigned_only boolean:=coalesce((filters->>'unassigned')::boolean,false);
  row_offset int:=greatest(0,least(coalesce((filters->>'offset')::int,0),1000000));
  answer jsonb;
begin
  if sender is null or coalesce(staff::text,'') not in ('owner','manager','cashier')
    or (branch_key is not null and not nuvora_private.branch_access(shop,branch_key)) then raise insufficient_privilege; end if;
  if not isfinite(first_day) or not isfinite(last_day) or last_day<first_day or last_day-first_day>366
    or last_day>business_day or curr !~ '^[A-Z]{3}$'
    or status_filter not in ('all','matched','difference','historical') or (unassigned_only and (staff='cashier' or turn_filter)) then
    raise exception 'Revisa la moneda y el período. El intervalo máximo es de 367 días.' using errcode='NV005';
  end if;
  first_at:=first_day::timestamp at time zone 'America/Santo_Domingo';
  next_at:=(last_day+1)::timestamp at time zone 'America/Santo_Domingo';
  -- An incomplete configuration cannot prove that an operation predates Caja.
  -- Preserve the recorded cutover even if the billing flag is later missing.
  select e.enabled_at into cutover from nuvora_private.cash_ledger_enabled e where e.laundry_id=shop;

  with branches as materialized (
    select b.id,b.name from public.branches b where b.laundry_id=shop
      and (branch_key is null or b.id=branch_key) and nuvora_private.branch_access(shop,b.id)
  ), registers as materialized (
    select r.id,r.branch_id,r.currency,r.name,r.number
    from public.cash_registers r join branches b on b.id=r.branch_id
    where r.laundry_id=shop and (curr is null or r.currency=curr)
      and nuvora_private.cash_visible(shop,r.id,r.branch_id,staff)
  ), turns as materialized (
    select s.*,r.name register_name,b.name branch_name
    from public.cash_shifts s join registers r on r.id=s.register_id join branches b on b.id=s.branch_id
    where s.laundry_id=shop and (curr is null or s.currency=curr) and (staff<>'cashier' or s.responsible_id=sender)
  ), scoped_turns as materialized (
    select * from turns t where (register_key is null or t.register_id=register_key)
      and (shift_key is null or t.id=shift_key) and (turn_number is null or t.number=turn_number)
  ), movements as not materialized (
    select m.* from public.cash_movements m join turns t on (m.shift_id,m.laundry_id)=(t.id,t.laundry_id)
    join branches b on b.id=m.branch_id where m.laundry_id=shop
  ), period_moves as materialized (
    select * from movements m where m.occurred_at>=first_at and m.occurred_at<next_at
  ), receipts as (
    select p.id,p.branch_id,p.currency,p.paid_at,p.amount,p.payment_number,p.recorded_by,
      coalesce(p.source='legacy' or (p.created_at<cutover and p.paid_at<cutover),false) historical,
      d.payment_id is not null receipt_present,
      case when d.snapshot->>'advance'='true' then 'advance' else 'collection' end kind
    from public.payments p join branches b on b.id=p.branch_id
    left join public.payment_receipts d on d.payment_id=p.id
    where p.laundry_id=shop and staff<>'cashier' and (curr is null or p.currency=curr)
      and p.paid_at>=first_at and p.paid_at<next_at
  ), payment_events as (
    select p.id,p.kind,p.branch_id,p.currency,p.paid_at occurred_at,p.amount,p.payment_number document,
      case when a.shift_count=1 then a.shift_id end shift_id,p.recorded_by actor,null::uuid authorizer,
      case when a.links=0 and p.historical then 'historical'
        when not p.receipt_present or a.components=0 or a.component_amount<>p.amount or a.links<>a.components or not a.valid or a.shift_count<>1 then 'difference'
        else 'matched' end status,
      case when a.links=0 and p.historical then 'before_integration'
        when a.links=0 and cutover is null then 'activation_unknown'
        when not p.receipt_present then 'missing_receipt'
        when a.components=0 or a.component_amount<>p.amount then 'component_total'
        when a.links<>a.components or not a.valid or a.shift_count<>1 then 'movement_match' end issue,
      jsonb_build_object('components',a.components_detail,'movement_count',a.links) detail
    from receipts p cross join lateral (
      select count(distinct i.id) components,
        coalesce((select sum(x.amount) from public.payment_items x where x.payment_id=p.id),0) component_amount,
        count(m.id) links,count(distinct m.shift_id) shift_count,
        (array_agg(m.shift_id order by m.number) filter(where (m.branch_id,m.currency)=(p.branch_id,p.currency)))[1] shift_id,
        coalesce(bool_and((m.kind,m.amount,m.method_code,m.direction,m.currency,m.branch_id,m.recorded_by)
          is not distinct from (p.kind,i.amount,method.code,1::smallint,p.currency,p.branch_id,p.recorded_by)),false) valid,
        coalesce(jsonb_agg(jsonb_build_object('id',i.id,'method',i.method_name_snapshot,'amount',i.amount,
          'movement',m.id,'movement_number',m.number,'turn',m.shift_id,'ledger_amount',m.amount,'ledger_method',m.method_code)
          order by i.position,m.number),'[]') components_detail
      from public.payment_items i join public.payment_methods method on method.id=i.payment_method_id
      left join movements m on (m.payment_id,m.payment_item_id)=(p.id,i.id) and m.kind in ('advance','collection')
      where i.payment_id=p.id
    ) a
  ), refunds as (
    select f.id,'refund'::text kind,f.branch_id,f.currency,f.refunded_at occurred_at,f.amount,f.receipt_number document,
      case when a.n=1 then a.shift_id end shift_id,f.refunded_by actor,a.authorizer,
      case when a.n=0 and (f.refunded_at<cutover) then 'historical'
        when a.n=1 and a.valid and coalesce(cap.total,0)<=i.amount then 'matched' else 'difference' end status,
      case when a.n=0 and f.refunded_at<cutover then 'before_integration'
        when a.n=0 and cutover is null then 'activation_unknown'
        when cap.total>i.amount then 'over_original' when a.n<>1 or not a.valid then 'movement_match' end issue,
      jsonb_build_object('payment',f.payment_id,'component',f.payment_item_id,'movements',a.links,
        'original_amount',i.amount,'refunded_total',cap.total) detail
    from public.refunds f join branches b on b.id=f.branch_id
    join public.payment_items i on (i.payment_id,i.id)=(f.payment_id,f.payment_item_id)
    cross join lateral (select sum(x.amount) total from public.refunds x where
      (x.laundry_id,x.payment_id,x.payment_item_id)=(shop,f.payment_id,f.payment_item_id)) cap
    cross join lateral (
      select count(*) n,(array_agg(m.shift_id order by m.number) filter(where (m.branch_id,m.currency)=(f.branch_id,f.currency)))[1] shift_id,(array_agg(m.authorized_by order by m.number))[1] authorizer,
        coalesce(bool_and((m.kind,m.payment_id,m.payment_item_id,m.amount,m.currency,m.branch_id,m.direction,m.recorded_by)
          is not distinct from ('refund'::text,f.payment_id,f.payment_item_id,f.amount,f.currency,f.branch_id,-1::smallint,f.refunded_by)),false) valid,
        jsonb_agg(jsonb_build_object('id',m.id,'number',m.number,'method',m.method_name,'amount',m.amount) order by m.number) links
      from movements m where m.refund_id=f.id
    ) a
    where staff<>'cashier' and f.laundry_id=shop and (curr is null or f.currency=curr)
      and f.refunded_at>=first_at and f.refunded_at<next_at
  ), voids as (
    select i.id,'payment_void'::text kind,p.branch_id,p.currency,v.voided_at occurred_at,i.amount,p.payment_number document,
      case when (original.branch_id,original.currency)=(p.branch_id,p.currency) then original.shift_id end shift_id,v.voided_by actor,v.voided_by authorizer,
      case when original.id is null and (p.source='legacy' or (p.created_at<cutover and p.paid_at<cutover)) then 'historical'
        when original.id is not null and p.status='voided' and original.amount=i.amount and
          ((undo.id is not null and later.id is null
            and (undo.kind,undo.payment_id,undo.payment_item_id,undo.amount,undo.direction,undo.shift_id,undo.branch_id,undo.currency,undo.method_code,undo.recorded_by)
             is not distinct from ('void'::text,p.id,i.id,i.amount,-1::smallint,original.shift_id,p.branch_id,p.currency,original.method_code,v.voided_by)
            and (closure.id is null or undo.occurred_at<=closure.closed_at))
          or (undo.id is null and later.id is not null and closure.id is not null and later.corrected_at>=closure.closed_at
              and (later.payment_id,later.amount,later.actor) is not distinct from (p.id,i.amount,v.voided_by)))
          then 'matched' else 'difference' end status,
      null::text issue,
      jsonb_build_object('payment',p.id,'component',i.id,'original_movement',original.id,
        'reversing_movement',undo.id,'post_close',later.id,'reason',v.reason) detail
    from public.payment_voids v join public.payments p on p.id=v.payment_id
    join branches b on b.id=p.branch_id join public.payment_items i on i.payment_id=p.id
    left join movements original on (original.payment_id,original.payment_item_id)=(p.id,i.id) and original.kind in ('collection','advance')
    left join movements undo on undo.compensates=original.id
    left join nuvora_private.cash_post_close_corrections later on later.laundry_id=shop and later.original_movement=original.id
    left join nuvora_private.cash_closures closure on (closure.laundry_id,closure.shift_id)=(shop,original.shift_id)
    where staff<>'cashier' and p.laundry_id=shop and (curr is null or p.currency=curr)
      and v.voided_at>=first_at and v.voided_at<next_at
  ), allocations as (
    select a.id,'allocation'::text kind,a.branch_id,a.currency,a.applied_at occurred_at,a.amount,i.invoice_number document,
      linked.shift_id,a.applied_by actor,null::uuid authorizer,
      case when a.amount<n.reversed or n.net_applied>n.available
        or (i.laundry_id,i.branch_id,i.currency) is distinct from (shop,a.branch_id,a.currency)
        then 'difference' else 'matched' end status,
      case when a.amount<n.reversed or n.net_applied>n.available then 'over_original' end issue,
      jsonb_build_object('payment',p.id,'invoice',i.id,'order',i.order_id,'payment_number',p.payment_number,'paid_at',p.paid_at,
        'issued_at',i.issued_at,'reversed',n.reversed,'payment_available',n.available,'net_applied',n.net_applied) detail
    from public.payment_allocations a join branches b on b.id=a.branch_id
    join public.payments p on p.id=a.payment_id join public.invoices i on i.id=a.invoice_id
    cross join lateral (select (array_agg(m.shift_id order by m.number))[1] shift_id
      from movements m where m.payment_id=p.id and m.kind in ('collection','advance')) linked
    cross join lateral (
      select coalesce((select sum(r.amount) from public.payment_allocation_reversals r where r.allocation_id=a.id),0) reversed,
        nuvora_private.net_payment(p) available,
        coalesce((select sum(nuvora_private.net_allocation(x)) from public.payment_allocations x where x.payment_id=p.id),0) net_applied
    ) n
    where staff<>'cashier' and a.laundry_id=shop and (curr is null or a.currency=curr)
      and a.applied_at>=first_at and a.applied_at<next_at
  ), expenses as (
    select d.id,'expense_'||d.kind kind,d.branch_id,d.currency,d.occurred_at,d.amount,'GAS-'||e.number document,
      t.id shift_id,d.actor,coalesce(m.authorized_by,a.actor) authorizer,
      case when (d.kind='payment' or (o.kind='payment' and cap.total<=o.amount))
        and ((a.id is null and m.id is not null and (m.kind,m.amount,m.method_code,m.recorded_by,m.shift_id,m.branch_id,m.currency,m.direction)
          is not distinct from ('expense_'||d.kind,d.amount,d.method_code,d.actor,d.shift_id,d.branch_id,d.currency,
            (case when d.kind='payment' then -1 else 1 end)::smallint))
        or (a.id is not null and m.id is null and d.kind='correction' and a.amount=d.amount and a.actor=d.actor
            and a.shift_id=o.shift_id and a.original_movement=origin.id and origin.amount=d.amount
            and origin.method_code=d.method_code and a.corrected_at>=closure.closed_at))
        then 'matched' else 'difference' end status,
      case when cap.total>o.amount then 'over_original' end issue,
      jsonb_build_object('expense',d.expense_id,'original_disbursement',d.original_id,'method',d.method_name,
        'movement',m.id,'post_close',a.id,'original_movement',origin.id,'reason',d.reason) detail
    from public.expense_disbursements d join branches b on b.id=d.branch_id
    join public.expenses e on (e.laundry_id,e.id)=(shop,d.expense_id)
    left join turns t on t.id=d.shift_id
    left join public.expense_disbursements o on (o.laundry_id,o.id)=(shop,d.original_id)
    left join public.cash_movements origin on origin.laundry_id=shop and origin.expense_disbursement_id=o.id and origin.kind='expense_payment'
    left join movements m on m.expense_disbursement_id=d.id
    left join nuvora_private.cash_post_close_corrections a on a.laundry_id=shop and a.disbursement_id=d.id
    left join nuvora_private.cash_closures closure on (closure.laundry_id,closure.shift_id)=(shop,o.shift_id)
    cross join lateral (select sum(x.amount) total from public.expense_disbursements x where
      x.laundry_id=shop and x.original_id=d.original_id) cap
    where staff<>'cashier' and d.laundry_id=shop and (curr is null or d.currency=curr)
      and d.occurred_at>=first_at and d.occurred_at<next_at
  ), old_expenses as (
    select e.id,'expense_historical'::text kind,e.branch_id,e.currency,
      e.spent_on::timestamp at time zone 'America/Santo_Domingo' occurred_at,e.amount,'GAS-'||e.number document,
      null::uuid shift_id,null::uuid actor,null::uuid authorizer,'historical'::text status,'before_integration'::text issue,
      jsonb_build_object('expense',e.id,'reviewed_at',e.reviewed_at) detail
    from public.expenses e join branches b on b.id=e.branch_id
    where staff<>'cashier' and e.laundry_id=shop and e.state='historical' and (curr is null or e.currency=curr)
      and e.spent_on between first_day and last_day
  ), local_entries as (
    select m.id,case when staff='cashier' or m.kind in ('manual_in','manual_out','compensation') then m.kind
      else 'orphan_movement' end kind,m.branch_id,m.currency,m.occurred_at,m.amount,'MOV-'||m.number document,
      m.shift_id,m.recorded_by actor,m.authorized_by authorizer,
      case when t.id is null or (m.branch_id,m.register_id,m.currency) is distinct from (t.branch_id,t.register_id,t.currency)
        or m.physical_cash is distinct from (m.method_code='cash')
        or (m.kind='compensation' and (o.id is null or o.kind not in ('manual_in','manual_out')
          or (m.shift_id,m.amount,m.currency,m.method_code,m.direction)
            is distinct from (o.shift_id,o.amount,o.currency,o.method_code,-o.direction)))
        or not v.origin_ok or (staff='cashier' and not v.amount_ok) then 'difference' else 'matched' end status,
      case when not v.origin_ok then 'invalid_origin' when staff='cashier' and not v.amount_ok then 'movement_match' end issue,
      jsonb_build_object('movement',m.id,'method',m.method_name,'direction',m.direction,
        'original_movement',o.id,'reason',m.reason)||case when staff='cashier' then '{}'::jsonb
        else jsonb_build_object('payment',m.payment_id,'component',m.payment_item_id,'refund',m.refund_id,
          'disbursement',m.expense_disbursement_id) end detail
    from period_moves m join turns t on t.id=m.shift_id
    left join movements o on o.id=m.compensates
    left join public.payment_items i on (i.payment_id,i.id)=(m.payment_id,m.payment_item_id)
    left join public.payments p on (p.laundry_id,p.id)=(shop,m.payment_id)
    left join public.refunds f on (f.laundry_id,f.id)=(shop,m.refund_id)
    left join public.payment_voids v0 on v0.payment_id=m.payment_id
    left join public.expense_disbursements d on (d.laundry_id,d.id)=(shop,m.expense_disbursement_id)
    cross join lateral (select case
      when m.kind in ('collection','advance') then i.id is not null and p.id is not null and
        (p.branch_id,p.currency)=(m.branch_id,m.currency)
      when m.kind='refund' then f.id is not null and (f.payment_id,f.payment_item_id,f.branch_id,f.currency)=(m.payment_id,m.payment_item_id,m.branch_id,m.currency)
      when m.kind='void' then v0.payment_id is not null and o.id is not null and o.kind in ('advance','collection')
        and (o.payment_id,o.payment_item_id,o.branch_id,o.currency)=(m.payment_id,m.payment_item_id,m.branch_id,m.currency)
      when m.kind like 'expense_%' then d.id is not null and (m.kind,m.shift_id,m.branch_id,m.currency)=('expense_'||d.kind,d.shift_id,d.branch_id,d.currency)
      else true end origin_ok,
      case when m.kind in ('collection','advance') then i.amount is not distinct from m.amount
        when m.kind='refund' then f.amount is not distinct from m.amount
        when m.kind='void' then o.amount is not distinct from m.amount
        when m.kind like 'expense_%' then d.amount is not distinct from m.amount
        else true end amount_ok) v
    where (staff<>'cashier' or m.kind not like 'expense_%') and
      (staff='cashier' or m.kind in ('manual_in','manual_out','compensation') or not v.origin_ok
      or (m.branch_id,m.register_id,m.currency) is distinct from (t.branch_id,t.register_id,t.currency)
      or m.physical_cash is distinct from (m.method_code='cash'))
  ), counts as (
    select c.id,'count'::text kind,c.branch_id,c.currency,c.counted_at occurred_at,c.counted amount,'ARQ-'||c.number document,
      c.shift_id,c.actor,r.supervisor authorizer,
      case when c.expected=ledger.expected and (c.denominations='{}'::jsonb or c.counted=breakdown.total)
        then 'matched' else 'difference' end status,
      case when c.expected<>ledger.expected then 'count_ledger'
        when c.denominations<>'{}'::jsonb and c.counted is distinct from breakdown.total then 'count_total' end issue,
      jsonb_build_object('expected',c.expected,'counted',c.counted,'cash_difference',c.difference,'ledger_expected',ledger.expected,
        'revision',c.ledger_revision,'denominations',c.denominations,'cancelled',q.status='cancelled',
        'review',case when staff<>'cashier' then r.resolution end,'close_request',c.request_id) detail
    from nuvora_private.cash_counts c join turns t on t.id=c.shift_id
    left join nuvora_private.cash_count_reviews r on r.count_id=c.id
    left join nuvora_private.cash_close_requests q on q.id=c.request_id
    cross join lateral (select t.opening_fund+coalesce(sum(m.amount*m.direction),0) expected from movements m
      where m.shift_id=t.id and m.physical_cash and m.number<=c.ledger_revision) ledger
    cross join lateral (select sum(d.key::numeric*d.value::numeric) total from jsonb_each_text(c.denominations) d) breakdown
    where c.laundry_id=shop and c.counted_at>=first_at and c.counted_at<next_at
  ), closures as (
    select c.id,'closure'::text kind,c.branch_id,c.currency,c.closed_at occurred_at,k.counted amount,'CIE-'||c.number document,
      c.shift_id,k.actor,c.supervisor authorizer,
      case when c.snapshot->'opening_fund'=to_jsonb(t.opening_fund) and t.status='finished'
        and c.snapshot->'expected'=to_jsonb(t.opening_fund+coalesce(ledger.cash,0))
        and c.snapshot->'counted'=to_jsonb(k.counted) and c.snapshot->'difference'=to_jsonb(k.difference)
        and k.expected=t.opening_fund+coalesce(ledger.cash,0) and q.status='closed'
        and c.snapshot->'movements'=ledger.rollup and coalesce(ledger.late,0)=0
        then 'matched' else 'difference' end status,null::text issue,
      case when staff='cashier' then jsonb_build_object('count',k.id,'expected',k.expected,'counted',k.counted,
        'cash_difference',k.difference,'ledger_expected',t.opening_fund+coalesce(ledger.cash,0))
      else jsonb_build_object('count',k.id,'snapshot',c.snapshot,'ledger_expected',t.opening_fund+coalesce(ledger.cash,0),
        'late_movements',ledger.late,'resolution',c.resolution) end detail
    from nuvora_private.cash_closures c join turns t on t.id=c.shift_id
    join nuvora_private.cash_counts k on k.id=c.count_id join nuvora_private.cash_close_requests q on q.id=c.request_id
    cross join lateral (
      select coalesce(jsonb_agg(jsonb_build_object('kind',x.kind,'method_code',x.method_code,'method_name',x.method_name,
        'direction',x.direction,'amount',x.amount) order by x.kind,x.method_code,x.direction,x.method_name),'[]') rollup,
        sum(x.cash) cash,sum(x.late) late
      from (select m.kind,m.method_code,m.method_name,m.direction,sum(m.amount) amount,
        sum(m.amount*m.direction) filter(where m.physical_cash) cash,
        count(*) filter(where m.number>k.ledger_revision or m.occurred_at>c.closed_at) late
        from movements m where m.shift_id=t.id group by m.kind,m.method_code,m.method_name,m.direction) x
    ) ledger
    where c.laundry_id=shop and c.closed_at>=first_at and c.closed_at<next_at
  ), post_close as (
    select a.id,'post_close'::text kind,a.branch_id,a.currency,a.corrected_at occurred_at,a.amount,'CIE-'||c.number document,
      a.shift_id,a.actor,a.actor authorizer,
      case when c.id is not null and a.corrected_at>=c.closed_at and o.amount=a.amount and undo.id is null and
        ((a.payment_id is not null and o.kind in ('collection','advance') and o.payment_id=a.payment_id
          and v.payment_id=a.payment_id and v.voided_by=a.actor)
        or (a.disbursement_id is not null and d.kind='correction' and o.kind='expense_payment'
          and d.original_id=o.expense_disbursement_id and d.amount=a.amount and d.actor=a.actor))
        then 'matched' else 'difference' end status,null::text issue,
      jsonb_build_object('original_movement',a.original_movement,'payment',a.payment_id,'disbursement',a.disbursement_id,
        'closure',c.id,'method',a.method_name,'reason',a.reason) detail
    from nuvora_private.cash_post_close_corrections a join turns t on t.id=a.shift_id
    left join nuvora_private.cash_closures c on (c.laundry_id,c.shift_id)=(shop,a.shift_id)
    left join movements o on o.id=a.original_movement left join movements undo on undo.compensates=o.id
    left join public.payment_voids v on v.payment_id=a.payment_id
    left join public.expense_disbursements d on (d.laundry_id,d.id)=(shop,a.disbursement_id)
    where staff<>'cashier' and a.laundry_id=shop and a.corrected_at>=first_at and a.corrected_at<next_at
  ), events as materialized (
    select * from payment_events union all select * from refunds union all select * from voids union all select * from allocations
    union all select * from expenses union all select * from old_expenses union all select * from local_entries
    union all select * from counts union all select * from closures union all select * from post_close
  ), scoped_events as materialized (
    select e.* from events e
    where (not turn_filter or exists(select from scoped_turns t where t.id=e.shift_id))
      and (not unassigned_only or e.shift_id is null and e.status='difference')
  ), totals as (
    select m.currency,m.method_code,m.physical_cash,
      coalesce(sum(m.amount) filter(where kind in ('collection','advance')),0) gross,
      coalesce(sum(m.amount) filter(where kind='advance'),0) advances,
      coalesce(sum(m.amount) filter(where kind='refund'),0) refunds,
      coalesce(sum(m.amount) filter(where kind='expense_payment'),0) expenses,
      coalesce(sum(m.amount) filter(where kind='expense_recovery'),0) recoveries,
      coalesce(sum(m.amount) filter(where kind='manual_in'),0) entries,
      coalesce(sum(m.amount) filter(where kind='manual_out'),0) withdrawals,
      coalesce(sum(m.amount*m.direction) filter(where kind='compensation'),0) compensations
    from period_moves m join scoped_turns t on t.id=m.shift_id
    where not unassigned_only and (staff<>'cashier' or m.kind not like 'expense_%')
    group by grouping sets ((m.currency),(m.currency,m.method_code,m.physical_cash))
  ), admin_adjustments as (
    select e.currency,coalesce(sum(e.amount) filter(where e.kind='payment_void' and e.status='matched'),0) voids,
      coalesce(sum(e.amount) filter(where e.kind='expense_correction' and e.status='matched'),0) expense_corrections
    from scoped_events e where staff<>'cashier' and not unassigned_only and e.kind in ('payment_void','expense_correction') group by e.currency
  ), obligations as (
    select r.currency,'receivable'::text kind,sum(r.balance) balance,count(*) documents from nuvora_private.receivable_balances r
    join branches b on b.id=r.branch_id where staff<>'cashier' and r.laundry_id=shop and r.balance>0
      and (curr is null or r.currency=curr) and r.issued_at>=first_at and r.issued_at<next_at
      and not turn_filter and not unassigned_only group by r.currency
    union all
    select e.currency,'payable',sum(e.amount),count(*) from public.expenses e join branches b on b.id=e.branch_id
    where staff<>'cashier' and e.laundry_id=shop and e.state='approved' and e.paid_at is null
      and (curr is null or e.currency=curr) and e.spent_on between first_day and last_day
      and not turn_filter and not unassigned_only group by e.currency
  ), found as (
    select e.*,b.name branch,t.number shift_number,t.register_name,t.responsible_name,
      case when staff<>'cashier' then c.id end closure_id,
      c.number closure_number,
      case when e.actor is not null then nuvora_private.cash_member_name(shop,e.actor) end actor_name,
      case when e.authorizer is not null then nuvora_private.cash_member_name(shop,e.authorizer) end authorizer_name
    from (select * from scoped_events e where (status_filter='all' or e.status=status_filter)
      and (target is null or e.id=target) and (event_filter is null or e.kind=event_filter)
      order by e.occurred_at desc,e.kind,e.id limit 13 offset row_offset) e
    join branches b on b.id=e.branch_id left join scoped_turns t on t.id=e.shift_id
    left join nuvora_private.cash_closures c on (c.laundry_id,c.shift_id)=(shop,t.id)
  ), balances as (
    select t.id,t.number,t.register_name,t.branch_name,t.responsible_name,t.currency,
      t.opening_fund+coalesce(sum(m.direction*m.amount) filter(where m.physical_cash),0) expected,c.number closure_number
    from scoped_turns t left join movements m on m.shift_id=t.id and m.occurred_at<next_at
    left join nuvora_private.cash_closures c on (c.laundry_id,c.shift_id)=(shop,t.id) and c.closed_at<next_at
    where not unassigned_only and t.opened_at<next_at and (t.finished_at is null or t.finished_at>=first_at)
    group by t.id,t.number,t.register_name,t.branch_name,t.responsible_name,t.currency,t.opening_fund,c.number
    order by t.number desc limit 13 offset row_offset
  )
  select jsonb_build_object('from',first_day,'to',last_day,'observed_at',statement_timestamp(),
    'administrative',staff<>'cashier',
    'scope',case when unassigned_only then 'unassigned' when turn_filter then 'turn' else 'branch' end,
    'branch_counts',case when staff<>'cashier' then (select jsonb_build_object('matched',count(*) filter(where e.status='matched'),
      'difference',count(*) filter(where e.status='difference'),'historical',count(*) filter(where e.status='historical')) from events e) end,
    'unassigned_differences',case when staff<>'cashier' then (select count(*) from events e where e.shift_id is null and e.status='difference') end,
    'registers',coalesce((select jsonb_agg(to_jsonb(r) order by r.name,r.id) from registers r),'[]'),
    'counts',jsonb_build_object('matched',(select count(*) from scoped_events e where status='matched'),
      'difference',(select count(*) from scoped_events e where status='difference'),
      'historical',(select count(*) from scoped_events e where status='historical')),
    'rows',coalesce((select jsonb_agg(to_jsonb(f) order by f.occurred_at desc,f.kind,f.id) from found f),'[]'),
    'totals',coalesce((select jsonb_agg(case when staff='cashier' then to_jsonb(x)-array['expenses','recoveries']
      else to_jsonb(x) end order by x.currency,x.method_code) from totals x),'[]'),
    'adjustments',coalesce((select jsonb_agg(to_jsonb(x) order by x.currency) from admin_adjustments x),'[]'),
    'obligations',coalesce((select jsonb_agg(to_jsonb(x) order by x.kind,x.currency) from obligations x),'[]'),
    'balances',coalesce((select jsonb_agg(to_jsonb(x) order by x.number desc) from balances x),'[]'))
  into answer;
  return answer;
end $$;
