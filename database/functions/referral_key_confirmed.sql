-- public.referral_key_confirmed()
--
-- Trigger function: a referred member registered a new or replacement KEY
-- (key_events kind 'registered'; transfers don't count) -> key_confirmed_at.
-- Fired by: key_events_referral.
--
-- Created in migration: 20261208111617_referrals
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.referral_key_confirmed()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  update public.referrals set key_confirmed_at = new.created_at
  where referred_id = new.to_user
    and cancelled_at is null
    and key_confirmed_at is null;
  return new;
end;
$function$;

revoke all on function public.referral_key_confirmed() from public, anon, authenticated;
