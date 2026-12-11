-- public.record_checkout_referral(p_checkout_ref text, p_email text, p_key_number text)
--
-- Service role (the shop's checkout server): records a KEY checkout
-- introduction. Answers applied | invalid_format | not_found | own_key |
-- duplicate | invalid_order. A KEY replaced less than 90 days ago still
-- counts (referral_key_owner).
--
-- Created in migration: 20261210045337_referral_store_rewards; changed in
-- 20261211051709_referral_replaced_key_90_days.
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.record_checkout_referral(p_checkout_ref text, p_email text, p_key_number text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_number text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  v_order text := nullif(btrim(coalesce(p_checkout_ref, '')), '');
  v_email text := lower(nullif(btrim(coalesce(p_email, '')), ''));
  v_referrer uuid;
  v_buyer uuid;
begin
  if v_order is null or char_length(v_order) > 200
     or v_email is null or v_email !~ '^[^@\s]+@[^@\s]+$' then
    return 'invalid_order';
  end if;
  if v_number !~ '^WK[0-9]{6,}$' then
    return 'invalid_format';
  end if;
  if exists (select 1 from public.referrals where checkout_ref = v_order) then
    return 'duplicate';
  end if;
  -- Registered KEY, or one replaced less than 90 days ago.
  v_referrer := public.referral_key_owner(v_number);
  if v_referrer is null then
    return 'not_found';
  end if;
  -- The buyer may already have an account.
  select u.id into v_buyer from auth.users u where lower(u.email) = v_email;
  if v_buyer = v_referrer then
    return 'own_key';
  end if;

  insert into public.referrals (referrer_id, referrer_key_number, source, checkout_ref, checkout_email)
  values (v_referrer, v_number, 'checkout', v_order, v_email);

  if v_buyer is not null then
    perform public.link_checkout_referral(v_buyer);
  end if;
  return 'applied';
end;
$function$;

revoke all on function public.record_checkout_referral(text, text, text) from public, anon, authenticated;
grant execute on function public.record_checkout_referral(text, text, text) to service_role;
