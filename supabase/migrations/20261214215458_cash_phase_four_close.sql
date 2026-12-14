-- Validate the fixed cash catalog against the ledger's two-decimal precision.
do $$
declare code text; values_list numeric[];
begin
  foreach code in array array['DOP','USD','EUR','BOB','PEN'] loop
    values_list:=nuvora_private.cash_denominations(code);
    if coalesce(cardinality(values_list),0)=0 or exists(
      select from unnest(values_list) d(value)
      where value is null or value::text in ('NaN','Infinity','-Infinity') or value<=0 or scale(value)>2
    ) or cardinality(values_list)<>(select count(distinct value) from unnest(values_list) d(value)) then
      raise exception 'Catálogo de denominaciones inválido para %',code;
    end if;
  end loop;
end $$;

-- Keep legacy currencies untouched. Only new registers, changed currencies
-- and newly inserted shifts must have a supported denomination catalog.
create function nuvora_private.cash_require_supported_currency() returns trigger
language plpgsql set search_path='' as $$
begin
  if tg_op='UPDATE' and old.currency is not distinct from new.currency then return new; end if;
  if nuvora_private.cash_denominations(new.currency) is null then
    raise exception 'Caja no admite nuevas cajas ni turnos en %. Los turnos anteriores se cierran con supervisión.',new.currency
      using errcode='NV005';
  end if;
  return new;
end $$;
revoke all on function nuvora_private.cash_require_supported_currency() from public,anon,authenticated;

create trigger cash_register_supported_currency before insert or update of currency on public.cash_registers
for each row execute function nuvora_private.cash_require_supported_currency();
create trigger cash_shift_supported_currency before insert or update of currency on public.cash_shifts
for each row execute function nuvora_private.cash_require_supported_currency();

create or replace function nuvora_private.cash_closure_command(shop uuid,turn uuid,op text,payload jsonb) returns uuid
language plpgsql security definer set search_path='' as $$
declare sender uuid:=auth.uid(); key uuid:=(payload->>'key')::uuid; s public.cash_shifts; staff public.staff_role;
  receipt nuvora_private.cash_request_receipts; sig bytea; result_id uuid;
  count_key uuid:=(payload->>'count')::uuid; request_key uuid:=(payload->>'close')::uuid; pending nuvora_private.cash_close_requests;
  final_count nuvora_private.cash_counts; denominations numeric[]; input jsonb:=payload->'counts';
  legacy_total text:=nullif(btrim(payload->>'legacy_total'),'');
  denomination numeric; quantity numeric; item record; counted numeric:=0; expected numeric; ledger_revision bigint;
  notes text:=nullif(btrim(payload->>'notes'),''); why text:=nullif(btrim(payload->>'reason'),'');
  rollup jsonb; register_label text; branch_label text; actor_label text; closed_at timestamptz;
begin
  if sender is null or not nuvora_private.account_ready(sender) then raise insufficient_privilege; end if;
  if shop is null or turn is null or key is null or coalesce(op,'') not in ('control','request','final','cancel','confirm','review')
    or length(notes)>500 or length(why)>500 or (legacy_total is not null and op<>'final') then
    raise exception 'Revisa los datos del arqueo o cierre' using errcode='NV005';
  end if;
  sig:=sha256(convert_to((jsonb_build_array(turn,op,request_key,input,notes,why,count_key)
    ||case when legacy_total is null then '[]'::jsonb else jsonb_build_array(legacy_total) end)::text,'UTF8'));
  perform nuvora_private.lock_cash_request(shop,'closure',key);
  select * into receipt from nuvora_private.cash_request_receipts x
    where (x.laundry_id,x.actor,x.channel,x.request_key)=(shop,sender,'closure',key);
  if found then
    if receipt.result is null or receipt.fingerprint is distinct from sig then
      raise exception 'La solicitud se cerró o está vinculada a otros datos' using errcode='NV003';
    end if;
    -- A revoked sender may recover status through resolve_cash_request.
    if coalesce(public.my_role(shop)::text,'') not in ('owner','manager','cashier')
      or not exists(select from public.cash_shifts x where (x.laundry_id,x.id)=(shop,turn)
        and nuvora_private.cash_visible(shop,x.register_id,x.branch_id,public.my_role(shop))
        and (public.my_role(shop)<>'cashier' or x.responsible_id=sender)) then raise insufficient_privilege; end if;
    return (receipt.result->>'id')::uuid;
  end if;
  s:=nuvora_private.cash_lock_for_closing(shop,turn);
  staff:=public.my_role(shop);
  if s.status<>'open' and op<>'review' then raise exception 'El turno ya está finalizado' using errcode='NV005'; end if;
  select * into pending from nuvora_private.cash_close_requests r
    where (r.laundry_id,r.shift_id,r.status)=(shop,turn,'pending');
  if op in ('control','request') and pending.id is not null then
    raise exception 'Ya existe una solicitud de cierre pendiente' using errcode='NV005';
  end if;
  if op in ('final','cancel','confirm') and (pending.id is null or pending.id is distinct from request_key) then
    raise exception 'Esta solicitud de cierre ya no está vigente' using errcode='NV005';
  end if;
  if op in ('confirm','review') and staff not in ('owner','manager') then raise insufficient_privilege; end if;
  if op='cancel' and staff='cashier' and pending.actor<>sender then raise insufficient_privilege; end if;

  actor_label:=nuvora_private.cash_member_name(shop,sender);
  expected:=nuvora_private.cash_expected(s);
  select coalesce(max(m.number),0) into ledger_revision from public.cash_movements m where (m.laundry_id,m.shift_id)=(shop,turn);
  if op in ('request','control','final') then
    denominations:=nuvora_private.cash_denominations(s.currency);
    if denominations is null then
      if staff not in ('owner','manager') then raise insufficient_privilege; end if;
      if op='control' then
        raise exception 'Esta moneda anterior solo admite un cierre supervisado' using errcode='NV005';
      end if;
    elsif legacy_total is not null then
      raise exception 'Registra el conteo con las denominaciones de esta moneda' using errcode='NV005';
    end if;
  end if;
  if op='review' then
    if coalesce(length(why),0)<3 then raise exception 'Justifica y autoriza la diferencia del arqueo' using errcode='NV005'; end if;
    select * into final_count from nuvora_private.cash_counts c where (c.laundry_id,c.shift_id,c.id)=(shop,turn,count_key)
      and c.request_id is null and c.difference<>0;
    if not found or exists(select from nuvora_private.cash_count_reviews r where r.count_id=count_key) then
      raise exception 'El arqueo no tiene una diferencia pendiente de revisión' using errcode='NV005';
    end if;
    insert into nuvora_private.cash_count_reviews(laundry_id,shift_id,count_id,supervisor,supervisor_name,resolution)
      values(shop,turn,count_key,sender,actor_label,why);
    result_id:=count_key;
  elsif op='request' then
    insert into nuvora_private.cash_close_requests(laundry_id,shift_id,register_id,branch_id,currency,actor,actor_name,expected,ledger_revision)
    values(shop,turn,s.register_id,s.branch_id,s.currency,sender,actor_label,expected,ledger_revision) returning id into result_id;
  elsif op='cancel' then
    if coalesce(length(why),0)<3 then raise exception 'Indica un motivo para cancelar el cierre' using errcode='NV005'; end if;
    update nuvora_private.cash_close_requests set status='cancelled' where id=pending.id;
    result_id:=pending.id;
  elsif op in ('control','final') then
    if denominations is null then
      -- Existing turns may be closed in their recorded currency by a supervisor.
      -- This is a physical count total, with an audit reason, without invented denominations.
      if input is not null or coalesce(legacy_total,'') !~ '^[0-9]{1,14}(\.[0-9]{1,2})?$'
        or coalesce(length(why),0)<3 then
        raise exception 'Registra el total contado en la moneda del turno y justifica el arqueo supervisado' using errcode='NV005';
      end if;
      counted:=legacy_total::numeric;
      input:='{}'::jsonb;
    else
      if jsonb_typeof(input) is distinct from 'object' then raise exception 'Completa el conteo de efectivo' using errcode='NV005'; end if;
      if (select count(*) from jsonb_each(input))<>cardinality(denominations) then
        raise exception 'El conteo debe incluir todas las denominaciones de la moneda' using errcode='NV005';
      end if;
      for item in select * from jsonb_each(input) loop
        select value into denomination from unnest(denominations) value where trim_scale(value)::text=item.key;
        if not found or jsonb_typeof(item.value)<>'number' or (item.value#>>'{}') !~ '^(0|[1-9][0-9]{0,8})$' then
          raise exception 'Usa cantidades enteras no negativas y denominaciones de la moneda del turno' using errcode='NV005';
        end if;
        quantity:=(item.value#>>'{}')::numeric;
        counted:=counted+denomination*quantity;
      end loop;
    end if;
    if op='final' and (pending.expected,pending.ledger_revision) is distinct from (expected,ledger_revision) then
      raise exception 'El saldo cambió. Cancela la solicitud e inicia un nuevo cierre' using errcode='NV005';
    end if;
    -- The final count is immutable. For a mismatch discovered by a blind count the
    -- supervisor must supply the justification and resolution before confirmation.
    insert into nuvora_private.cash_counts(laundry_id,shift_id,register_id,branch_id,currency,request_id,responsible,actor,actor_name,
      denominations,expected,counted,ledger_revision,notes,justification)
    values(shop,turn,s.register_id,s.branch_id,s.currency,pending.id,s.responsible_id,sender,actor_label,input,expected,counted,ledger_revision,notes,why)
    returning id into result_id;
  else
    select * into final_count from nuvora_private.cash_counts c where c.request_id=pending.id;
    if not found then raise exception 'Confirma el arqueo final antes de cerrar el turno' using errcode='NV005'; end if;
    if (expected,ledger_revision) is distinct from (final_count.expected,final_count.ledger_revision)
      or (expected,ledger_revision) is distinct from (pending.expected,pending.ledger_revision) then
      raise exception 'El saldo cambió. Inicia un cierre con un conteo nuevo' using errcode='NV005';
    end if;
    if final_count.difference<>0 and coalesce(length(why),0)<3 then
      raise exception 'Justifica y autoriza administrativamente la diferencia' using errcode='NV005';
    end if;
    select coalesce(jsonb_agg(to_jsonb(t) order by t.kind,t.method_code,t.direction,t.method_name),'[]') into rollup from (
      select m.kind,m.method_code,m.method_name,m.direction,sum(m.amount) amount
      from public.cash_movements m where (m.laundry_id,m.shift_id)=(shop,turn)
      group by m.kind,m.method_code,m.method_name,m.direction
    ) t;
    select coalesce(s.register_name_snapshot,r.name),coalesce(s.branch_name_snapshot,b.name)
      into register_label,branch_label from public.cash_registers r join public.branches b
      on (b.laundry_id,b.id)=(r.laundry_id,r.branch_id) where (r.laundry_id,r.id)=(shop,s.register_id);
    closed_at:=clock_timestamp();
    insert into nuvora_private.cash_closures(laundry_id,shift_id,register_id,branch_id,currency,request_id,count_id,supervisor,closed_at,resolution,snapshot)
    values(shop,turn,s.register_id,s.branch_id,s.currency,pending.id,final_count.id,sender,closed_at,why,
      jsonb_build_object('shift_number',s.number,'register',register_label,'branch',branch_label,'opening_fund',s.opening_fund,
        'opened_at',s.opened_at,'responsible_id',s.responsible_id,'responsible',s.responsible_name,'requested_at',pending.requested_at,
        'requester_id',pending.actor,'requester',pending.actor_name,'counter',final_count.actor_name,
        'supervisor',actor_label,'expected',expected,'counted',final_count.counted,'difference',final_count.difference,'movements',rollup)
        ||case when final_count.denominations='{}'::jsonb then jsonb_build_object('count_source','supervised_total',
          'count_justification',final_count.justification) else '{}'::jsonb end)
    returning id into result_id;
    update public.cash_shifts set status='finished',finished_at=closed_at,finished_by=sender,
      finished_by_name=actor_label,finish_reason=left(coalesce(why,'Cierre definitivo'),300)
      where id=turn;
    update nuvora_private.cash_close_requests set status='closed' where id=pending.id;
  end if;
  perform nuvora_private.append_audit(shop,s.branch_id,sender,case op
    when 'request' then 'cash_close_requested' when 'cancel' then 'cash_close_cancelled'
    when 'confirm' then 'cash_close_confirmed' when 'review' then 'cash_count_reviewed' else 'cash_count_confirmed' end,result_id,
    jsonb_build_object('shift',turn,'close',coalesce(pending.id,case when op='request' then result_id end),
      'operation',op,'revision',ledger_revision,'reason',why)
    ||case when legacy_total is not null then jsonb_build_object('count_source','supervised_total','counted',counted,'currency',s.currency)
      else '{}'::jsonb end);
  insert into nuvora_private.cash_request_receipts(laundry_id,actor,channel,request_key,fingerprint,result)
    values(shop,sender,'closure',key,sig,jsonb_build_object('id',result_id));
  return result_id;
end $$;

create or replace function nuvora_private.cash_read_with_closure(shop uuid,branch uuid,section text,filters jsonb) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare answer jsonb:=nuvora_private.cash_read(shop,branch,section,filters); annotated jsonb;
begin
  if section not in ('summary','registers','shifts','history') then return answer; end if;
  if jsonb_typeof(answer->'shifts')='array' then
    select coalesce(jsonb_agg(s.entry||jsonb_build_object(
      'definitive',c.id is not null,'closing',p.pending,
      'can_finish',coalesce((s.entry->>'can_finish')::boolean,false) and not p.pending) order by s.seq),'[]')
    into annotated from jsonb_array_elements(answer->'shifts') with ordinality s(entry,seq)
    left join nuvora_private.cash_closures c on (c.laundry_id,c.shift_id)=(shop,(s.entry->>'id')::uuid)
    cross join lateral (select nuvora_private.cash_close_pending(shop,(s.entry->>'id')::uuid) pending) p;
    answer:=jsonb_set(answer,'{shifts}',annotated);
  end if;
  if jsonb_typeof(answer->'registers')='array' then
    select coalesce(jsonb_agg(r.entry||jsonb_build_object(
      'closing',nuvora_private.cash_close_pending(shop,(r.entry->>'open_shift')::uuid),
      'currency_supported',nuvora_private.cash_denominations(r.entry->>'currency') is not null)
      order by r.seq),'[]') into annotated from jsonb_array_elements(answer->'registers') with ordinality r(entry,seq);
    answer:=jsonb_set(answer,'{registers}',annotated);
  end if;
  return answer||jsonb_build_object('currency_supported',
    (select nuvora_private.cash_denominations(l.currency) is not null from public.laundries l where l.id=shop));
end $$;
