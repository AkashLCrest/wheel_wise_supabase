-- public.notify_membership_change()
--
-- Trigger function: membership push notifications (renewed, payment problem,
-- expired). No "renewed" push when expires_at moved because a referral month
-- was applied by Google deferral (redeemed_ref 'defer:<new expiry>').
-- Fired by: trigger store_subscriptions_notify_push.
--
-- Last changed in migration: 20261210045337_referral_store_rewards
-- Reference copy (as in the migration). Do not apply this file;
-- change functions with a new migration.

CREATE OR REPLACE FUNCTION public.notify_membership_change()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  -- Moved to another account (lapsed subscription bought again): that is a
  -- new purchase, made in the app.
  if new.user_id <> old.user_id then
    return new;
  end if;

  if new.status = 'expired'
     and old.status in ('active', 'grace_period', 'billing_retry', 'on_hold', 'paused') then
    perform public.send_membership_push(new.user_id, new.id, now(), 'membershipExpired');
  elsif new.status in ('grace_period', 'billing_retry', 'on_hold')
     and old.status = 'active' then
    perform public.send_membership_push(new.user_id, new.id, null, 'membershipPaymentProblem');
  elsif new.status = 'active'
     and old.status in ('active', 'grace_period', 'billing_retry', 'on_hold')
     and new.expires_at > old.expires_at
     and not exists (
       select 1 from public.referrals r
       where r.referrer_id = new.user_id
         and r.redeemed_platform = 'google'
         and r.redeemed_ref = 'defer:' || to_char(
               date_trunc('milliseconds', new.expires_at) at time zone 'UTC',
               'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')
     ) then
    perform public.send_membership_push(new.user_id, new.id, null, 'membershipRenewed');
  end if;
  return new;
end;
$function$;
