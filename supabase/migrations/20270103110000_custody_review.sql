-- Keep the existing pickup and audit identifiers, including cancelled runs.
create function nuvora_private.match_pickup_mode() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 update nuvora_private.pickup_custody k set mode='both'
 from public.deliveries d where d.run_id=new.run_id and d.laundry_id=new.laundry_id
 and d.branch_id=new.branch_id and d.direction='pickup' and k.leg=d.id and k.mode='pickup';
 return null;
end $$;
revoke all on function nuvora_private.match_pickup_mode() from public,anon,authenticated;
create trigger match_pickup_mode after insert on public.deliveries
 for each row when (new.direction='dropoff') execute function nuvora_private.match_pickup_mode();

update nuvora_private.pickup_custody k set mode='both'
from public.deliveries d where d.id=k.leg and k.mode='pickup' and exists(
 select from public.deliveries t where t.run_id=d.run_id and t.laundry_id=d.laundry_id
 and t.branch_id=d.branch_id and t.direction='dropoff');

-- Patch only the verified audit expression in the installed function.
do $$
declare original text:=pg_get_functiondef('nuvora_private.custody_write(uuid,uuid,uuid,text,jsonb)'::regprocedure);
begin
 if position('coalesce(booking.counted,pieces)' in original)=0 then raise exception 'Revisar contrato de custodia';end if;
 execute replace(original,'coalesce(booking.counted,pieces)','coalesce(pieces,booking.counted)');
end $$;

create function nuvora_private.custody_result(s uuid,b uuid,nonce uuid) returns uuid
language plpgsql security definer set search_path='' as $$
declare result uuid;
begin
 perform nuvora_private.custody_lock(s,b);
 select leg into result from nuvora_private.custody_commands
 where shop=s and seat=b and actor=auth.uid() and token=nonce;
 return result;
end $$;
create function public.custody_result(s uuid,b uuid,nonce uuid) returns uuid
language sql security invoker set search_path='' as $$select nuvora_private.custody_result(s,b,nonce)$$;
revoke all on function public.custody_result(uuid,uuid,uuid),nuvora_private.custody_result(uuid,uuid,uuid) from public,anon,service_role;
grant execute on function public.custody_result(uuid,uuid,uuid),nuvora_private.custody_result(uuid,uuid,uuid) to authenticated;
