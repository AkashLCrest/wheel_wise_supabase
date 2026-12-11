-- public.referral_key_owner(p_key_number text)
--
-- Internal: the member a KEY number refers for: the holder of a registered
-- KEY, or of a KEY replaced (lost, damaged or defective) less than 90 days
-- ago. Null if none, or the holder's account is deleted. Used by
-- record_referral and record_checkout_referral.
--
-- Created in migration: 20261211051709_referral_replaced_key_90_days
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.referral_key_owner(p_key_number text)
 RETURNS uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select k.owner_id
  from public.keys k
  join public.profiles p on p.id = k.owner_id
  where k.key_number = p_key_number
    and p.deleted_at is null
    and (k.status = 'registered'
         or (k.status = 'replaced' and k.replaced_at > now() - interval '90 days'));
$function$;

revoke all on function public.referral_key_owner(text) from public, anon, authenticated;
