begin;
do $$
declare owner_id uuid:=gen_random_uuid(); cashier uuid:=gen_random_uuid(); manager uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid();
  shop uuid; branch uuid; box uuid; turn uuid; new_turn uuid; customer uuid; service uuid; category uuid;
  control_count_id uuid; surplus uuid; pending uuid; cancelled_request uuid; cancelled_count uuid; final_count uuid; closure uuid; payload jsonb; close_payload jsonb; control_key uuid:=gen_random_uuid();
  counts jsonb:='{"1":0,"5":0,"10":0,"20":0,"25":0,"50":0,"100":1,"200":0,"500":0,"1000":0,"2000":0}';
  manual jsonb; other_shift uuid; other_box uuid; move uuid; order_key uuid;
  charge uuid; voidable uuid; component uuid; refund_payload jsonb; void_payload jsonb; refund_result uuid;
  paid uuid; refundable uuid; spend jsonb; e uuid; correction jsonb; recovery jsonb; snap jsonb; report jsonb;
begin
  insert into auth.users(id,email) values(owner_id,'closure-owner@example.invalid'),(cashier,'closure-cashier@example.invalid'),
    (outsider,'closure-outsider@example.invalid'),(manager,'closure-manager@example.invalid');
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  perform public.create_laundry('Otra lavandería','DOP');
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  shop:=public.create_laundry('Cierres de prueba','DOP');
  select id into strict branch from public.branches b where b.laundry_id=shop and b.is_main;
  insert into nuvora_private.billing_enabled values(shop);
  insert into public.memberships(laundry_id,user_id,role,staff_name) values(shop,cashier,'cashier','Cajero de arqueo');
  insert into public.memberships(laundry_id,user_id,role) values(shop,manager,'manager');
  insert into public.membership_branches values(shop,cashier,branch),(shop,manager,branch) on conflict do nothing;
  insert into public.customers(laundry_id,name) values(shop,'Cliente cierre') returning id into customer;
  insert into public.services(laundry_id,name,unit,price) values(shop,'Lavado cierre','pieza',100) returning id into service;
  select id into strict category from public.expense_categories where laundry_id=shop and legacy_code='otros';

  set local role authenticated;
  box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja de arqueo','branch',branch));
  other_box:=public.cash_command(shop,'save',null,jsonb_build_object('name','Caja auxiliar','branch',branch));
  perform public.cash_command(shop,'assign',box,jsonb_build_object('revision',0,'users',array[cashier]));
  turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund',100,'responsible',cashier));

  perform set_config('request.jwt.claim.sub',cashier::text,true);
  if (public.cash_closure_read(shop,branch,'counts','{}')#>'{turns,0}') ? 'expected' then raise exception 'Conteo no ciego'; end if;
  payload:=jsonb_build_object('key',control_key,'counts',counts);
  control_count_id:=public.cash_closure_command(shop,turn,'control',payload);
  if public.cash_closure_command(shop,turn,'control',payload)<>control_count_id then raise exception 'Arqueo duplicado'; end if;
  if public.resolve_cash_request(shop,'closure',control_key,false)->>'status'<>'confirmed' then raise exception 'Arqueo no recuperable'; end if;
  begin
    perform public.cash_closure_command(shop,turn,'control',payload||'{"notes":"cambio de solicitud"}');
    raise exception 'Se reutilizó una clave de arqueo';
  exception when sqlstate 'NV003' then null; end;
  foreach payload in array array[
    jsonb_build_object('counts',counts||'{"1":-1}'),jsonb_build_object('counts',counts||'{"1":0.5}'),
    jsonb_build_object('counts',counts||'{"1":"5"}'),jsonb_build_object('counts',(counts-'1')||'{"0.01":1}')] loop
    begin
      perform public.cash_closure_command(shop,turn,'control',payload||jsonb_build_object('key',gen_random_uuid()));
      raise exception 'Conteo inválido aceptado';
    exception when sqlstate 'NV005' then null; end;
  end loop;
  surplus:=public.cash_closure_command(shop,turn,'control',jsonb_build_object('key',gen_random_uuid(),'counts',counts||'{"1":5}'));
  perform public.cash_closure_command(shop,turn,'control',jsonb_build_object('key',gen_random_uuid(),'counts',counts||'{"100":0,"50":1}'));
  pending:=public.cash_closure_command(shop,turn,'request',jsonb_build_object('key',gen_random_uuid()));
  close_payload:=jsonb_build_object('close',pending);
  cancelled_request:=pending;
  cancelled_count:=public.cash_closure_command(shop,turn,'final',close_payload||jsonb_build_object('key',gen_random_uuid(),'counts',counts));
  begin
    perform public.cash_closure_command(shop,turn,'confirm',close_payload||jsonb_build_object('key',gen_random_uuid()));
    raise exception 'Cajero confirmó su cierre';
  exception when insufficient_privilege then null; end;
  begin
    perform public.cash_command(shop,'finish',turn,'{"reason":"Fin provisional"}');
    raise exception 'Finalización provisional sobre cierre pendiente';
  exception when raise_exception then if sqlerrm<>'El turno contiene movimientos y requiere un cierre financiero' then raise; end if; end;
  perform public.cash_closure_command(shop,turn,'cancel',close_payload||jsonb_build_object('key',gen_random_uuid(),'reason','Revisar la caja'));

  payload:=jsonb_build_object('key',gen_random_uuid(),'count',surplus,'reason','Sobrante revisado por administración');
  begin
    perform public.cash_closure_command(shop,turn,'review',payload);
    raise exception 'Cajero autorizó la diferencia de su arqueo';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  if public.cash_closure_command(shop,turn,'review',payload)<>surplus
    or public.cash_closure_command(shop,turn,'review',payload)<>surplus then
    raise exception 'La revisión del arqueo no es idempotente';
  end if;
  manual:=jsonb_build_object('key',gen_random_uuid(),'kind','manual_in','amount','10','reason','Fondo adicional');
  move:=public.cash_manual_movement(shop,branch,turn,manual);
  for i in 1..2 loop
    order_key:=public.create_branch_order(shop,branch,customer,now()+interval '1 day','normal','',
      jsonb_build_array(jsonb_build_object('service_id',service,'quantity',1)));
    charge:=(public.internal_billing(shop,branch,'collect',jsonb_build_object('order',order_key,'balance',100,
      'expected_revision',0,'mode','partial','key',gen_random_uuid(),'cash_shift',turn,
      'methods','[{"method":"cash","amount":40}]'::jsonb))->>'id')::uuid;
    if i=1 then voidable:=charge; end if;
  end loop;
  reset role;
  select id into strict component from public.payment_items where payment_id=charge;
  set local role authenticated;
  for i in 1..2 loop
    e:=(public.expense_command(shop,branch,'create',jsonb_build_object('key',gen_random_uuid(),'category_id',category,
      'concept','Insumo de cierre','amount','20','spent_on',(now() at time zone 'America/Santo_Domingo')::date))#>>'{}')::uuid;
    perform public.expense_command(shop,branch,'submit',jsonb_build_object('id',e,'revision',0));
    perform public.expense_command(shop,branch,'approve',jsonb_build_object('id',e,'revision',1));
    spend:=jsonb_build_object('id',e,'key',gen_random_uuid(),'revision',2,'amount','20','method','cash','shift',turn);
    perform public.expense_command(shop,branch,'pay',spend);
    if i=1 then paid:=e; else refundable:=e; end if;
  end loop;
  set constraints reconcile_expense_movement immediate;
  set constraints reconcile_expense_movement deferred;
  perform public.set_staff_active(shop,cashier,false);
  pending:=public.cash_closure_command(shop,turn,'request',jsonb_build_object('key',gen_random_uuid()));
  close_payload:=jsonb_build_object('close',pending);
  begin
    perform public.cash_closure_command(shop,turn,'final',
      jsonb_build_object('close',cancelled_request,'key',gen_random_uuid(),'counts',counts));
    raise exception 'Se aceptó un nuevo arqueo de una solicitud cancelada';
  exception when sqlstate 'NV005' then null; end;
  begin
    perform public.cash_command(shop,'open',other_box,jsonb_build_object('request',gen_random_uuid(),'fund',0,'responsible',cashier));
    raise exception 'Se abrió otro turno para el responsable revocado';
  exception when insufficient_privilege then null; end;
  begin
    perform public.cash_closure_command(shop,turn,'confirm',close_payload||jsonb_build_object('key',gen_random_uuid()));
    raise exception 'Se reutilizó el conteo cancelado';
  exception when sqlstate 'NV005' then null; end;
  begin
    perform public.cash_manual_movement(shop,branch,turn,manual||jsonb_build_object('key',gen_random_uuid()));
    raise exception 'Movimiento posterior a bloqueo';
  exception when sqlstate 'NV005' then null; end;
  final_count:=public.cash_closure_command(shop,turn,'final',
    close_payload||jsonb_build_object('key',gen_random_uuid(),'counts',counts||'{"50":1,"5":1}'));
  begin
    perform public.cash_closure_command(shop,turn,'confirm',close_payload||jsonb_build_object('key',gen_random_uuid()));
    raise exception 'Cierre de diferencia sin aprobación motivada';
  exception when sqlstate 'NV005' then null; end;
  payload:=close_payload||jsonb_build_object('key',gen_random_uuid(),'reason','Revisión del sobrante y constancia administrativa');
  closure:=public.cash_closure_command(shop,turn,'confirm',payload);
  if public.cash_closure_command(shop,turn,'confirm',payload)<>closure then raise exception 'Cierre definitivo duplicado'; end if;
  if public.resolve_cash_request(shop,'closure',(payload->>'key')::uuid,true)->>'status'<>'confirmed' then raise exception 'Cierre no recuperado'; end if;
  report:=public.cash_closure_read(shop,branch,'closures',jsonb_build_object('id',closure));
  snap:=report#>'{rows,0,detail,snapshot}';
  if (snap->>'expected')::numeric is distinct from 150 or (snap->>'counted')::numeric is distinct from 155
    or (snap->>'difference')::numeric is distinct from 5 or (snap->>'responsible_id')::uuid is distinct from cashier then
    raise exception 'El cierre no concilia o perdió responsable: %',snap;
  end if;
  if public.cash_manual_movement(shop,branch,turn,manual)<>move then raise exception 'Movimiento original no recuperado'; end if;
  if public.expense_command(shop,branch,'pay',spend) is distinct from to_jsonb(refundable) then raise exception 'Desembolso ya confirmado no recuperado'; end if;
  if public.cash_read(shop,branch,'history','{}')#>>'{shifts,0,definitive}'<>'true' then raise exception 'Historial sin estado definitivo'; end if;

  void_payload:=jsonb_build_object('key',gen_random_uuid(),'payment',voidable,'reason','Cobro registrado por error');
  perform public.internal_billing(shop,branch,'void_payment',void_payload);
  perform public.internal_billing(shop,branch,'void_payment',void_payload);
  correction:=jsonb_build_object('id',paid,'key',gen_random_uuid(),'revision',3,'never_disbursed',true,'reason','Desembolso nunca realizado');
  perform public.expense_command(shop,branch,'correct',correction);
  perform public.expense_command(shop,branch,'correct',correction);
  begin
    perform public.cash_closure_command(shop,turn,'cancel',close_payload||jsonb_build_object('key',gen_random_uuid(),'reason','Intento de reapertura'));
    raise exception 'Se reabrió cierre definitivo';
  exception when sqlstate 'NV005' then null; end;
  new_turn:=public.cash_command(shop,'open',box,jsonb_build_object('request',gen_random_uuid(),'fund',25));
  refund_payload:=jsonb_build_object('key',gen_random_uuid(),'payment',charge,'line',component,'amount','5','refund_method','cash',
    'reference','CAJA-DEV','reason','Devolución real posterior','cash_shift',new_turn);
  perform set_config('request.jwt.claim.sub',manager::text,true);
  refund_result:=(public.internal_billing(shop,branch,'refund_item',refund_payload)#>>'{}')::uuid;
  if public.internal_billing(shop,branch,'refund_item',refund_payload) is distinct from to_jsonb(refund_result) then
    raise exception 'La devolución del turno nuevo cambió en su reintento'; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform public.set_staff_active(shop,manager,false);
  perform set_config('request.jwt.claim.sub',manager::text,true);
  if public.resolve_cash_request(shop,'correction',(refund_payload->>'key')::uuid,false) is distinct from '{"status":"confirmed"}'::jsonb then
    raise exception 'La recuperación con permiso revocado reveló detalles o perdió la confirmación'; end if;
  begin
    perform public.internal_billing(shop,branch,'refund_item',refund_payload||jsonb_build_object('key',gen_random_uuid()));
    raise exception 'El administrador revocado ejecutó una devolución';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  recovery:=jsonb_build_object('id',refundable,'key',gen_random_uuid(),'revision',3,'amount','10','method','cash',
    'shift',new_turn,'reason','Recuperación real posterior');
  perform public.expense_command(shop,branch,'recover',recovery);
  report:=public.cash_closure_read(shop,branch,'closures',jsonb_build_object('id',closure));
  if report#>'{rows,0,detail,snapshot}' is distinct from snap or jsonb_array_length(report#>'{rows,0,detail,adjustments}')<>2 then
    raise exception 'Ajustes posteriores cambiaron el comprobante histórico o se duplicaron';
  end if;
  report:=public.cash_movements_read(shop,branch,jsonb_build_object('summary_shift',new_turn));
  if (report#>>'{summary,expected}')::numeric is distinct from 30
    or (report#>>'{summary,expense_correction_cash}')::numeric is distinct from 0
    or (report#>>'{summary,expense_recovery_cash}')::numeric is distinct from 10 then
    raise exception 'Una corrección administrativa se duplicó en el efectivo actual: %',report->'summary';
  end if;
  perform set_config('request.jwt.claim.sub',outsider::text,true);
  begin
    perform public.cash_closure_read(shop,branch,'closures',jsonb_build_object('id',closure));
    raise exception 'Se filtró un cierre de otra lavandería';
  exception when insufficient_privilege then null; end;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  report:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'status','all'));
  if (report#>>'{counts,difference}')::int is distinct from 0 or (report#>>'{counts,matched}')::int<12
    or (report#>>'{adjustments,0,voids}')::numeric is distinct from 40
    or (report#>>'{adjustments,0,expense_corrections}')::numeric is distinct from 20
    or not exists(select from jsonb_array_elements(report->'totals') t where t->>'method_code' is null
      and (t->>'gross')::numeric=80 and (t->>'refunds')::numeric=5 and (t->>'recoveries')::numeric=10 and (t->>'expenses')::numeric=40)
    then raise exception 'Conciliación falsa o ajustes incorrectos: %, %, %',report->'counts',report->'totals',report->'adjustments';
  end if;
  report:=public.cash_reconciliation(shop,jsonb_build_object('branch',branch,'shift',new_turn,'status','all'));
  if (report#>>'{balances,0,expected}')::numeric is distinct from 30 or jsonb_array_length(report->'adjustments')<>0
    or (report#>>'{counts,difference}')::int is distinct from 0 then
    raise exception 'El turno nuevo recibió ajustes o efectivo ficticio'; end if;
  reset role;
  if not exists(select from nuvora_private.cash_counts c join nuvora_private.cash_close_requests r on r.id=c.request_id
    where c.id=cancelled_count and r.id=cancelled_request and r.status='cancelled' and c.counted=100 and c.expected=100)
    or not exists(select from public.audit_log a where a.entity_id=cancelled_request and a.action='cash_close_cancelled'
      and a.actor_id=cashier and a.cash_context->>'reason'='Revisar la caja')
    or not exists(select from nuvora_private.cash_closures c where c.id=closure and c.count_id=final_count and c.request_id<>cancelled_request)
    then raise exception 'No se conservó el conteo cancelado o se reutilizó en el cierre definitivo'; end if;
  if (select expected from nuvora_private.cash_counts where id=control_count_id) is distinct from 100
    or (select count(*) from nuvora_private.cash_counts where laundry_id=shop and request_id is null and difference in (0,5,-50))<>3
    or (select count(*) from public.cash_movements where shift_id=turn)<>5
    or (select count(*) from public.cash_movements where shift_id=new_turn)<>2
    or not exists(select from public.cash_movements where shift_id=new_turn and refund_id=refund_result)
    or (select sum(direction*amount) from public.cash_movements m where m.shift_id=new_turn and m.physical_cash)<>5
    or (select opening_fund from public.cash_shifts where id=new_turn)<>25 then
    raise exception 'Conteo, ajustes o movimientos no concilian';
  end if;
  if not exists(
    select from nuvora_private.cash_post_close_corrections a join public.cash_movements m on m.id=a.original_movement
      join public.payment_voids v on v.payment_id=a.payment_id
    where a.shift_id=turn and a.amount=m.amount and a.payment_id=m.payment_id and v.payment_id=voidable
  ) or not exists(
    select from nuvora_private.cash_post_close_corrections a join public.cash_movements m on m.id=a.original_movement
      join public.expense_disbursements d on d.id=a.disbursement_id
    where a.shift_id=turn and a.amount=d.amount and a.amount=m.amount and m.expense_disbursement_id=d.original_id
      and d.kind='correction' and d.expense_id=paid
  ) then raise exception 'Las correcciones no concilian con su operación original'; end if;
  if exists(select from pg_proc p where p.oid in ('nuvora_private.cash_lock_for_closing(uuid,uuid)'::regprocedure,
    'nuvora_private.cash_record_post_close(public.cash_movements,uuid,uuid,text)'::regprocedure)
    and has_function_privilege('authenticated',p.oid,'execute')) then raise exception 'Privilegios de Caja demasiado amplios'; end if;
  begin
    update nuvora_private.cash_counts set notes='Alterado' where id=final_count;
    raise exception 'Conteo mutable';
  exception when raise_exception then if sqlerrm='Conteo mutable' then raise; end if; end;
  begin
    update public.cash_shifts set status='open',finished_at=null,finished_by=null,finished_by_name=null,finish_reason=null where id=turn;
    raise exception 'Un turno cerrado se reabrió por escritura directa';
  exception when sqlstate 'NV005' then null; end;
  begin
    delete from nuvora_private.cash_closures where id=closure;
    raise exception 'Cierre mutable';
  exception when raise_exception then if sqlerrm='Cierre mutable' then raise; end if; end;
  set constraints all immediate;
  report:=public.cash_reconciliation(shop,jsonb_build_object('id',final_count,'kind','count','status','matched'));
  if (report#>>'{rows,0,detail,cash_difference}')::numeric is distinct from 5 then
    raise exception 'El sobrante legítimo fue tratado como un defecto técnico'; end if;

  -- Review cashier visibility while the fixture still contains valid administrative entries.
  perform public.set_staff_active(shop,cashier,true);
  perform set_config('request.jwt.claim.sub',cashier::text,true);
  set local role authenticated;
  report:=public.cash_reconciliation(shop,jsonb_build_object('shift',turn,'status','all'));
  if (report#>>'{balances,0,expected}')::numeric is distinct from 150 or report->'branch_counts' is distinct from 'null'::jsonb
    or exists(select from jsonb_array_elements(report->'rows') r where r->>'kind' like 'expense_%'
      or r->>'closure_id' is not null or r->'detail' ?| array['snapshot','disbursement','resolution','payment','component']) then
    raise exception 'El cajero perdió su saldo operativo o recibió datos administrativos'; end if;
  reset role;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);

  -- Deliberately corrupt only the disposable fixture after asserting normal results.
  alter table public.cash_movements disable trigger cash_movements_immutable;
  update public.cash_movements m set amount=m.amount-0.01 where m.shift_id=turn and m.kind='expense_payment'
    and m.expense_disbursement_id=(select d.id from public.expense_disbursements d where d.expense_id=refundable and d.kind='payment');
  delete from public.cash_movements where refund_id=refund_result;
  alter table public.cash_movements enable trigger cash_movements_immutable;
  alter table nuvora_private.cash_closures disable trigger immutable_cash_closure;
  update nuvora_private.cash_closures set snapshot=jsonb_set(snapshot,'{movements}','[]'::jsonb) where id=closure;
  alter table nuvora_private.cash_closures enable trigger immutable_cash_closure;

  report:=public.cash_reconciliation(shop,jsonb_build_object('status','difference','kind','expense_payment'));
  if jsonb_array_length(report->'rows')<>1 or report#>>'{rows,0,detail,expense}' is distinct from refundable::text then
    raise exception 'No se detectó el desembolso inconsistente'; end if;
  report:=public.cash_reconciliation(shop,jsonb_build_object('status','difference','kind','closure','id',closure));
  if report#>>'{rows,0,id}' is distinct from closure::text then raise exception 'No se detectó el cierre inconsistente'; end if;
  -- A refund whose original is historic still needs a movement if issued after activation.
  update nuvora_private.cash_ledger_enabled set enabled_at=now()-interval '1 hour' where laundry_id=shop;
  report:=public.cash_reconciliation(shop,jsonb_build_object('status','difference','kind','refund','unassigned',true));
  if report#>>'{rows,0,id}' is distinct from refund_result::text then raise exception 'No se detectó la devolución sin movimiento'; end if;
end $$;
set constraints all immediate;
rollback;
