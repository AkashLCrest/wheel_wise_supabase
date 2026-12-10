-- public.referral_set_hold()
--
-- Trigger function: hold_until = later of key_confirmed_at / first_charge_at
-- + 30 days (null until both are set); also sets updated_at.
-- Fired by: referrals_set_hold.
--
-- Created in migration: 20261208111617_referrals
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.referral_set_hold()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  new.hold_until := case
    when new.key_confirmed_at is not null and new.first_charge_at is not null
      then greatest(new.key_confirmed_at, new.first_charge_at) + interval '30 days'
  end;
  new.updated_at := now();
  return new;
end;
$function$;

-- Default grants (Postgres lets anyone execute). Harmless: a trigger function
-- cannot be called directly.
