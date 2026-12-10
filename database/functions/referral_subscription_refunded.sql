-- public.referral_subscription_refunded()
--
-- Trigger function: the referred member's subscription was refunded
-- (status -> revoked): cancel their pending introduction.
-- Fired by: store_subscriptions_referral_refund.
--
-- Created in migration: 20261208115219_referral_cancellations
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.referral_subscription_refunded()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.cancel_pending_referrals(new.user_id, 'subscription_refunded');
  return new;
end;
$$;

revoke all on function public.referral_subscription_refunded() from public, anon, authenticated;
