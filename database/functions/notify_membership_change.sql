-- public.notify_membership_change()
--
-- Trigger function: renewed / payment problem / expired notifications when a
-- store notification changes a subscription's status or expires_at.
-- Fired by: trigger store_subscriptions_notify_push (store_subscriptions, after update).
--
-- Created in migration: 20261201064045_membership_notifications
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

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
     and new.expires_at > old.expires_at then
    perform public.send_membership_push(new.user_id, new.id, null, 'membershipRenewed');
  end if;
  return new;
end;
$function$
