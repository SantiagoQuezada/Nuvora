create function nuvora_private.protect_billing_reference()
returns trigger language plpgsql set search_path='' as $$
begin
  if new.reference is not null and (
    new.reference ~ '(^|[^[:alnum:]])[0-9]([ -]?[0-9]){12,18}([^[:alnum:]]|$)'
    or new.reference ~* '(^|[^[:alnum:]])(cvv|cvc|pin|clave|contrase[nñ]a|password)[[:space:]]*[:=][[:space:]]*[^[:space:]]'
    or new.reference ~* '(^|[^[:alnum:]])(cuenta|iban|pan|tarjeta)[[:space:]]*[:=][[:space:]]*[[:alnum:]]([ -]?[[:alnum:]]){7,}'
  ) then
    raise exception 'Usa el identificador de operación sin datos bancarios ni credenciales';
  end if;
  return new;
end $$;
revoke all on function nuvora_private.protect_billing_reference() from public,anon,authenticated;
create trigger protect_payment_reference before insert on public.payment_items
  for each row execute function nuvora_private.protect_billing_reference();
create trigger protect_refund_reference before insert on public.refunds
  for each row execute function nuvora_private.protect_billing_reference();
