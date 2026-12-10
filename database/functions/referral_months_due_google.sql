-- public.referral_months_due_google()
--
-- Service role: earned, unapplied months whose referrer has an active Google
-- subscription (apply-referral-months).
--
-- Last changed in migration: 20261210045337_referral_store_rewards
-- Reference copy (as in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.referral_months_due_google()
returns table (referral_id uuid, user_id uuid, purchase_token text)
language sql stable security definer set search_path = ''
as $$
  select r.id, r.referrer_id, s.store_subscription_id
  from public.referrals r
  cross join lateral (
    select ss.store_subscription_id
    from public.store_subscriptions ss
    where ss.user_id = r.referrer_id
      and ss.platform = 'google'
      and ss.status = 'active'
      and ss.expires_at > now()
    order by ss.expires_at desc
    limit 1
  ) s
  where r.redeemed_at is null
    and r.cancelled_at is null
    and r.hold_until <= now()
  order by r.hold_until;
$$;

revoke all on function public.referral_months_due_google() from public, anon, authenticated;
grant execute on function public.referral_months_due_google() to service_role;
