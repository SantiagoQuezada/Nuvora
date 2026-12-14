create function nuvora_private.expense_audit_changes(previous jsonb, current_row jsonb, fields text[]) returns jsonb
language sql immutable set search_path='' as $$
  select case when count(*)=0 then '{}'::jsonb else jsonb_build_object(
    'before',jsonb_object_agg(field,previous->field),'after',jsonb_object_agg(field,current_row->field)) end
  from unnest(fields) as names(field)
  where previous->field is distinct from current_row->field
$$;

create function nuvora_private.create_expense_once(shop uuid,branch_key uuid,payload jsonb) returns uuid
language plpgsql set search_path='' as $$
declare sender uuid:=auth.uid(); attempt uuid:=(payload->>'key')::uuid;
  receipt nuvora_private.cash_request_receipts; signature bytea; expense_key uuid;
  concept_text text:=btrim(payload->>'concept');
begin
  if branch_key is null or attempt is null then
    raise exception 'Falta la sucursal o la clave de registro del gasto' using errcode='NV005';
  end if;
  perform nuvora_private.expense_scope(shop,branch_key,true);
  perform nuvora_private.lock_cash_request(shop,'expense',attempt);
  signature:=sha256(convert_to(jsonb_build_array(
    'create',branch_key,(payload->>'category_id')::uuid,concept_text,
    coalesce(nullif(btrim(payload->>'description'),''),concept_text),
    nullif(btrim(payload->>'provider'),''),nuvora_private.expense_amount(payload->>'amount')::numeric(12,2),
    (payload->>'spent_on')::date,(payload->>'due_on')::date,
    nullif(btrim(payload->>'reference'),''),nullif(btrim(payload->>'notes'),'')
  )::text,'UTF8'));
  select * into receipt from nuvora_private.cash_request_receipts r
    where (r.laundry_id,r.actor,r.channel,r.request_key)=(shop,sender,'expense',attempt);
  if found then
    if receipt.result is null then raise exception 'La solicitud de registro se cerró' using errcode='NV003'; end if;
    if receipt.fingerprint is distinct from signature then
      raise exception 'La solicitud ya está vinculada a otros datos' using errcode='NV003';
    end if;
    return (receipt.result->>'id')::uuid;
  end if;
  expense_key:=nuvora_private.expense_edit(shop,branch_key,'create',payload);
  insert into nuvora_private.cash_request_receipts(laundry_id,actor,channel,request_key,fingerprint,result)
  values(shop,sender,'expense',attempt,signature,jsonb_build_object('id',expense_key));
  return expense_key;
end $$;

revoke all on function nuvora_private.expense_audit_changes(jsonb,jsonb,text[]),
  nuvora_private.create_expense_once(uuid,uuid,jsonb) from public,anon,authenticated;

create or replace function nuvora_private.expense_edit(shop uuid,branch_key uuid,op text,payload jsonb) returns uuid
language plpgsql set search_path='' as $$
declare staff public.staff_role:=nuvora_private.expense_scope(shop,branch_key,true);
  actor uuid:=auth.uid(); e public.expenses; c public.expense_categories;
  target uuid:=(payload->>'id')::uuid; new_key uuid; old_state text; next_state text; modified jsonb;
  today date:=(now() at time zone 'America/Santo_Domingo')::date;
  concept_text text:=btrim(payload->>'concept'); description_text text:=nullif(btrim(payload->>'description'),'');
  why text:=nullif(btrim(payload->>'reason'),''); amount_value numeric; date_value date; due_value date;
begin
  if branch_key is null then raise exception 'Selecciona una sucursal' using errcode='NV005'; end if;
  if op<>'create' then
    select * into e from public.expenses x where (x.laundry_id,x.branch_id,x.id)=(shop,branch_key,target) for update;
    if not found or (staff='cashier' and e.created_by<>actor) then raise insufficient_privilege; end if;
    perform nuvora_private.expense_revision(e.revision,payload);
  end if;
  old_state:=e.state;
  if op in ('create','edit') then
    if op='edit' and (e.state not in ('draft','approved') or (staff='cashier' and e.state<>'draft')) then
      raise exception 'El estado actual no permite editar este gasto' using errcode='NV005'; end if;
    c:=nuvora_private.expense_category_for_write(shop,(payload->>'category_id')::uuid);
    amount_value:=nuvora_private.expense_amount(payload->>'amount');
    date_value:=(payload->>'spent_on')::date;
    due_value:=(payload->>'due_on')::date;
    if coalesce(length(concept_text),0) not between 3 and 180 or length(description_text)>180
      or date_value is null or not isfinite(date_value) or date_value>today
      or (due_value is not null and (not isfinite(due_value) or due_value<date_value)) then
      raise exception 'Revisa el concepto, la descripción y las fechas del gasto' using errcode='NV005'; end if;
    if op='create' then
      insert into public.expenses(laundry_id,branch_id,category_id,category,concept,description,provider,amount,currency,spent_on,
        due_on,reference,notes,state,historical,created_by)
      select shop,branch_key,c.id,c.name,concept_text,coalesce(description_text,concept_text),nullif(btrim(payload->>'provider'),''),
        amount_value,l.currency,date_value,due_value,nullif(btrim(payload->>'reference'),''),nullif(btrim(payload->>'notes'),''),'draft',false,actor
      from public.laundries l where l.id=shop returning id into new_key;
      perform nuvora_private.expense_audit(shop,branch_key,new_key,op,'{"state":"draft"}');
      return new_key;
    end if;
    next_state:=case when e.state='approved' and
      (e.category_id,e.concept,e.description,e.provider,e.amount,e.spent_on,e.due_on,e.reference)
      is distinct from (c.id,concept_text,coalesce(description_text,concept_text),nullif(btrim(payload->>'provider'),''),
        amount_value,date_value,due_value,nullif(btrim(payload->>'reference'),''))
      then 'pending' else e.state end;
    update public.expenses set category_id=c.id,category=c.name,concept=concept_text,description=coalesce(description_text,concept_text),
      provider=nullif(btrim(payload->>'provider'),''),amount=amount_value,spent_on=date_value,due_on=due_value,
      reference=nullif(btrim(payload->>'reference'),''),notes=nullif(btrim(payload->>'notes'),''),
      state=next_state,revision=e.revision+1,updated_at=now(),
      approved_at=case when next_state='approved' then e.approved_at end,
      approved_by=case when next_state='approved' then e.approved_by end,
      submitted_at=case when next_state='pending' then now() else e.submitted_at end,
      submitted_by=case when next_state='pending' then actor else e.submitted_by end
    where id=e.id;
  else
    if op in ('approve','reject','review_historical') and staff='cashier' then raise insufficient_privilege; end if;
    if op in ('reject','review_historical') and coalesce(length(why),0) not between 3 and 500 then
      raise exception 'Indica un motivo de 3 a 500 caracteres' using errcode='NV005'; end if;
    next_state:=case
      when op='submit' and e.state in ('draft','rejected') then 'pending'
      when op='revise' and e.state='rejected' then 'draft'
      when op='approve' and e.state='pending' then 'approved'
      when op='reject' and e.state='pending' then 'rejected'
      when op='review_historical' and e.state='historical' and payload->>'confirmed_unpaid'='true' then 'pending'
    end;
    if next_state is null then raise exception 'La transición no está disponible para este gasto' using errcode='NV005'; end if;
    if next_state in ('approved','pending') then perform nuvora_private.expense_category_for_write(shop,e.category_id); end if;
    update public.expenses set state=next_state,revision=e.revision+1,updated_at=now(),
      reviewed_at=case when op='review_historical' then now() else e.reviewed_at end,
      reviewed_by=case when op='review_historical' then actor else e.reviewed_by end,
      submitted_at=case when next_state='pending' then now() else e.submitted_at end,
      submitted_by=case when next_state='pending' then actor else e.submitted_by end,
      approved_at=case when next_state='approved' then now() end,
      approved_by=case when next_state='approved' then actor end,
      rejected_at=case when next_state='rejected' then now() else e.rejected_at end,
      rejected_by=case when next_state='rejected' then actor else e.rejected_by end,
      reason=case when next_state='rejected' then why end
    where id=e.id;
  end if;
  if op='edit' then
    select nuvora_private.expense_audit_changes(to_jsonb(e),to_jsonb(x),
      array['amount','category_id','category','concept','description','provider','spent_on','due_on','reference'])
      into modified from public.expenses x where x.id=e.id;
  end if;
  perform nuvora_private.expense_audit(shop,branch_key,e.id,op,
    jsonb_build_object('previous',old_state,'state',next_state,'reason',why,'previous_approver',e.approved_by)||coalesce(modified,'{}'));
  return e.id;
end $$;

create or replace function nuvora_private.expense_money(shop uuid,branch_key uuid,op text,payload jsonb) returns uuid
language plpgsql set search_path='' as $$
declare sender uuid:=auth.uid(); staff public.staff_role; e public.expenses; s public.cash_shifts;
  key uuid:=(payload->>'key')::uuid; expense_key uuid:=(payload->>'id')::uuid; signature bytea;
  receipt nuvora_private.cash_request_receipts; original public.expense_disbursements;
  method public.payment_methods; amount_value numeric; remaining numeric; movement_kind text; next_state text;
  shift_key uuid:=(payload->>'shift')::uuid; disbursement uuid; method_code text:=nullif(payload->>'method','');
  why text:=btrim(payload->>'reason'); ref text:=nullif(btrim(payload->>'reference'),'');
begin
  if branch_key is null or key is null or expense_key is null then raise exception 'Faltan los datos de la solicitud' using errcode='NV005'; end if;
  if op in ('pay','recover') then amount_value:=nuvora_private.expense_amount(payload->>'amount'); end if;
  staff:=nuvora_private.expense_scope(shop,branch_key,true);
  if (op='pay' and staff not in ('owner','manager')) or (op<>'pay' and staff<>'owner') then raise insufficient_privilege; end if;
  perform nuvora_private.lock_cash_request(shop,'expense',key);
  signature:=sha256(convert_to(jsonb_build_array(branch_key,expense_key,op,(payload->>'revision')::int,
    amount_value,method_code,shift_key,why,ref,payload->>'never_disbursed')::text,'UTF8'));
  select * into receipt from nuvora_private.cash_request_receipts x
    where (x.laundry_id,x.actor,x.channel,x.request_key)=(shop,sender,'expense',key);
  if found then
    if receipt.result is null then raise exception 'Esta solicitud se cerró sin ejecutar la operación' using errcode='NV003'; end if;
    if receipt.fingerprint is distinct from signature then
      raise exception 'La solicitud ya está vinculada a otros datos' using errcode='NV003'; end if;
    return (receipt.result->>'id')::uuid;
  end if;
  select * into e from public.expenses x where (x.laundry_id,x.branch_id,x.id)=(shop,branch_key,expense_key) for update;
  if not found then raise insufficient_privilege; end if;
  perform nuvora_private.expense_revision(e.revision,payload);
  if op<>'pay' and coalesce(length(why),0) not between 3 and 500 then
    raise exception 'Indica un motivo de 3 a 500 caracteres' using errcode='NV005'; end if;
  if length(ref)>120 then raise exception 'La referencia es demasiado extensa' using errcode='NV005'; end if;
  if op='void' then
    if e.paid_at is not null or e.state='voided' then
      raise exception 'Este gasto requiere una corrección financiera o ya está anulado' using errcode='NV005'; end if;
    next_state:='voided';
  else
    if not nuvora_private.cash_ledger_active(shop) then
      raise exception 'Habilita Caja y Facturación antes de registrar un desembolso' using errcode='NV005'; end if;
    if op='pay' then
      if e.state<>'approved' or (e.historical and e.reviewed_at is null) or amount_value is distinct from e.amount then
        raise exception 'Solo se puede pagar íntegramente un gasto aprobado y revisado' using errcode='NV005'; end if;
      movement_kind:='payment';
      next_state:='paid';
      why:='Desembolso de gasto aprobado';
    elsif op in ('recover','correct') then
      if e.state<>'paid' then raise exception 'Este gasto no tiene un desembolso abierto' using errcode='NV005'; end if;
      select * into strict original from public.expense_disbursements d where d.expense_id=e.id and d.kind='payment';
      select original.amount-coalesce(sum(d.amount),0) into remaining
        from public.expense_disbursements d where d.original_id=original.id;
      if op='correct' then
        if remaining<>original.amount then raise exception 'El desembolso tiene una recuperación real' using errcode='NV005'; end if;
        if payload->>'never_disbursed' is distinct from 'true' then
          raise exception 'Confirma que el desembolso nunca ocurrió' using errcode='NV005'; end if;
        amount_value:=original.amount;
        shift_key:=original.shift_id;
        method_code:=original.method_code;
        movement_kind:='correction';
        next_state:='voided';
      else
        if amount_value>remaining then raise exception 'La recuperación supera el desembolso restante' using errcode='NV005'; end if;
        movement_kind:='recovery';
        next_state:=case when amount_value=remaining then 'voided' else 'paid' end;
      end if;
    else raise exception 'Operación de gasto inválida' using errcode='NV005';
    end if;
    if shift_key is null then raise exception 'Selecciona un turno autorizado' using errcode='NV005'; end if;
    select * into method from public.payment_methods p where p.code=method_code and (p.active or op='correct');
    if not found or (method.requires_reference and op<>'correct' and ref is null) then
      raise exception 'Selecciona un método habilitado e indica su referencia cuando corresponda' using errcode='NV005'; end if;
    s:=nuvora_private.movement_shift(shop,branch_key,e.currency,shift_key,true);
    if op='pay' and method.code='cash' and amount_value>nuvora_private.cash_expected(s) then
      raise exception 'El gasto supera el efectivo disponible del turno' using errcode='NV005'; end if;
    insert into public.expense_disbursements(laundry_id,branch_id,currency,expense_id,shift_id,register_id,kind,original_id,
      amount,method_code,method_name,reference,reason,actor)
    values(shop,branch_key,e.currency,e.id,s.id,s.register_id,movement_kind,original.id,amount_value,method.code,
      coalesce(case when op='correct' then original.method_name end,method.name),ref,why,sender)
    returning id into disbursement;
    insert into public.cash_movements(laundry_id,branch_id,currency,shift_id,register_id,kind,direction,amount,
      method_code,physical_cash,expense_disbursement_id,recorded_by,authorized_by,reason,reference)
    values(shop,branch_key,e.currency,s.id,s.register_id,'expense_'||movement_kind,case when op='pay' then -1 else 1 end,
      amount_value,method.code,method.code='cash',disbursement,sender,case when op='pay' then e.approved_by else sender end,why,ref);
  end if;
  update public.expenses set state=next_state,revision=e.revision+1,updated_at=now(),
    paid_at=case when op='pay' then now() else e.paid_at end,
    paid_by=case when op='pay' then sender else e.paid_by end,
    voided_at=case when next_state='voided' then now() end,
    voided_by=case when next_state='voided' then sender end,
    reason=case when next_state='voided' then why end
  where id=e.id;
  perform nuvora_private.expense_audit(shop,branch_key,e.id,op,jsonb_build_object('previous',e.state,
    'state',next_state,'disbursement',disbursement,'reason',why,
    'original_approver',e.approved_by,'authorized_by',case when op='pay' then e.approved_by else sender end));
  insert into nuvora_private.cash_request_receipts(laundry_id,actor,channel,request_key,fingerprint,result)
  values(shop,sender,'expense',key,signature,jsonb_build_object('id',e.id));
  return e.id;
end $$;

create or replace function nuvora_private.expense_admin(shop uuid,branch_key uuid,op text,payload jsonb) returns uuid
language plpgsql set search_path='' as $$
declare staff public.staff_role:=nuvora_private.expense_scope(shop,branch_key,true); actor uuid:=auth.uid();
  entity uuid:=(payload->>'id')::uuid; new_key uuid; c public.expense_categories; r public.expense_recurrences;
  label text:=btrim(payload->>'name'); description_text text:=nullif(btrim(payload->>'description'),'');
  start_on date:=(payload->>'next_on')::date; occurrence date:=(payload->>'occurrence_on')::date;
  today date:=(now() at time zone 'America/Santo_Domingo')::date;
  period_start date; period_last date; next_date date; next_state text; modified jsonb;
begin
  if op in ('category_save','category_toggle') then
    if staff<>'owner' then raise insufficient_privilege; end if;
    if entity is not null then
      select * into c from public.expense_categories where (laundry_id,id)=(shop,entity) for update;
      if not found then raise insufficient_privilege; end if;
      perform nuvora_private.expense_revision(c.revision,payload);
    end if;
    if op='category_save' then
      if coalesce(length(label),0) not between 2 and 80 or length(description_text)>240 then
        raise exception 'Revisa el nombre y la descripción de la categoría' using errcode='NV005'; end if;
      if entity is null then
        insert into public.expense_categories(laundry_id,name,description) values(shop,label,description_text) returning id into entity;
      else
        update public.expense_categories set name=label,description=description_text,revision=c.revision+1 where id=entity;
      end if;
    elsif entity is not null then
      update public.expense_categories set active=not c.active,revision=c.revision+1 where id=entity;
    else raise exception 'Selecciona una categoría' using errcode='NV005';
    end if;
    if c.id is not null then
      select nuvora_private.expense_audit_changes(to_jsonb(c),to_jsonb(x),array['name','description','active'])
        into modified from public.expense_categories x where x.id=entity;
    end if;
    perform nuvora_private.expense_audit(shop,null,entity,op,jsonb_build_object('previous_active',c.active)||coalesce(modified,'{}'));
    return entity;
  end if;
  if staff='cashier' or branch_key is null then raise insufficient_privilege; end if;
  if op='recurrence_save' and entity is null then
    if start_on is null or not isfinite(start_on) or start_on<today
      or payload->>'frequency' is null or payload->>'frequency' not in ('weekly','monthly','quarterly','yearly')
      or coalesce(length(btrim(payload->>'concept')),0) not between 3 and 180 then
      raise exception 'Revisa el concepto, la frecuencia y la próxima fecha' using errcode='NV005'; end if;
    c:=nuvora_private.expense_category_for_write(shop,(payload->>'category_id')::uuid);
    insert into public.expense_recurrences(laundry_id,branch_id,category_id,concept,currency,amount,frequency,anchor_on,next_on,created_by)
    select shop,branch_key,c.id,btrim(payload->>'concept'),l.currency,nuvora_private.expense_amount(payload->>'amount'),
      payload->>'frequency',start_on,start_on,actor from public.laundries l where l.id=shop returning id into entity;
  else
    select * into r from public.expense_recurrences where (laundry_id,branch_id,id)=(shop,branch_key,entity) for update;
    if not found then raise insufficient_privilege; end if;
    if op='recurrence_generate' then
      select id into new_key from public.expenses where recurrence_id=r.id and occurrence_on=occurrence;
      if found then return new_key; end if;
    end if;
    perform nuvora_private.expense_revision(r.revision,payload);
    if r.state='ended' then raise exception 'La recurrencia ya está finalizada' using errcode='NV005'; end if;
    if op='recurrence_generate' then
      if r.state<>'active' or occurrence is distinct from r.next_on or occurrence>today then
        raise exception 'La ocurrencia todavía no se puede generar' using errcode='NV005'; end if;
      c:=nuvora_private.expense_category_for_write(shop,r.category_id);
      insert into public.expenses(laundry_id,branch_id,category_id,category,concept,description,amount,currency,spent_on,
        state,historical,created_by,submitted_at,submitted_by,recurrence_id,occurrence_on)
      values(shop,branch_key,c.id,c.name,r.concept,r.concept,r.amount,r.currency,occurrence,
        'pending',false,actor,now(),actor,r.id,occurrence) returning id into new_key;
      if r.frequency='weekly' then next_date:=occurrence+7;
      else
        period_start:=(date_trunc('month',occurrence::timestamp)+case r.frequency
          when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months' else interval '1 year' end)::date;
        period_last:=(period_start+interval '1 month')::date-1;
        next_date:=least(period_start+extract(day from r.anchor_on)::integer-1,period_last);
      end if;
      update public.expense_recurrences set next_on=next_date,revision=r.revision+1 where id=r.id;
      perform nuvora_private.expense_audit(shop,branch_key,new_key,op,jsonb_build_object('recurrence',r.id,'occurrence',occurrence));
      return new_key;
    elsif op in ('recurrence_pause','recurrence_resume','recurrence_end') then
      next_state:=case when op='recurrence_pause' and r.state='active' then 'paused'
        when op='recurrence_resume' and r.state='paused' then 'active' when op='recurrence_end' then 'ended' end;
      if next_state is null then raise exception 'La recurrencia ya se encuentra en ese estado' using errcode='NV005'; end if;
      update public.expense_recurrences set state=next_state,revision=r.revision+1 where id=r.id;
    elsif op='recurrence_save' then
      c:=nuvora_private.expense_category_for_write(shop,(payload->>'category_id')::uuid);
      if coalesce(length(btrim(payload->>'concept')),0) not between 3 and 180 then
        raise exception 'Revisa el concepto de la recurrencia' using errcode='NV005'; end if;
      update public.expense_recurrences set concept=btrim(payload->>'concept'),category_id=c.id,
        amount=nuvora_private.expense_amount(payload->>'amount'),revision=r.revision+1 where id=r.id;
    else raise exception 'Operación de recurrencias inválida' using errcode='NV005';
    end if;
  end if;
  perform nuvora_private.expense_audit(shop,branch_key,entity,op,jsonb_build_object('state',next_state));
  return entity;
exception when unique_violation then
  raise exception 'Ya existe una categoría con ese nombre' using errcode='NV005';
end $$;

create or replace function nuvora_private.expense_command(shop uuid,branch_key uuid,op text,payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
  if jsonb_typeof(payload) is distinct from 'object' then raise exception 'Solicitud inválida' using errcode='NV005'; end if;
  case
    when op='create' then return to_jsonb(nuvora_private.create_expense_once(shop,branch_key,payload));
    when op in ('edit','submit','revise','approve','reject','review_historical') then
      return to_jsonb(nuvora_private.expense_edit(shop,branch_key,op,payload));
    when op in ('pay','void','correct','recover') then return to_jsonb(nuvora_private.expense_money(shop,branch_key,op,payload));
    when op in ('category_save','category_toggle','recurrence_save','recurrence_generate','recurrence_resume','recurrence_pause','recurrence_end') then
      return to_jsonb(nuvora_private.expense_admin(shop,branch_key,op,payload));
    when op='attachment' then return to_jsonb(nuvora_private.expense_reserve_attachment(shop,branch_key,payload));
    else raise exception 'Operación de gastos inválida' using errcode='NV005';
  end case;
end $$;
