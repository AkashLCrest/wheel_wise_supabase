-- public.referral_first_charge()
--
-- Trigger function: a referred member's store subscription became 'active'
-- (first paid Premium charge; there is no free trial) -> first_charge_at.
-- Fired by: store_subscriptions_referral.
--
-- Created in migration: 20261208111617_referrals
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.referral_first_charge()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  update public.referrals set first_charge_at = now()
  where referred_id = new.user_id
    and cancelled_at is null
    and first_charge_at is null;
  return new;
end;
$function$;

revoke all on function public.referral_first_charge() from public, anon, authenticated;
