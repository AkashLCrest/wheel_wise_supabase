-- Introduce a Friend: an introduction that stops qualifying before its months
-- are earned is cancelled automatically.
--   * the referred member's subscription is refunded (store_subscriptions
--     status -> 'revoked', from the Apple / Google notifications);
--   * the referred member deletes their account (profiles.deleted_at set).
-- Only while it is still pending (not earned: the 30-day hold has not ended)
-- and not redeemed. Once earned, the months stay: that is what the hold is for.
-- A cancelled member can't be introduced again: they already have a
-- subscription (apply_referral answers too_late).
--
-- get_my_referrals now also lists cancelled introductions (state 'cancelled',
-- no reason: the friend's refund or deletion is private), so one doesn't just
-- vanish from the referrer's list. The month totals leave them out as before.

create function public.cancel_pending_referrals(p_referred uuid, p_reason text)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.referrals
  set cancelled_at = now(), cancel_reason = p_reason
  where referred_id = p_referred
    and cancelled_at is null
    and redeemed_at is null
    and (hold_until is null or hold_until > now());
$$;

revoke all on function public.cancel_pending_referrals(uuid, text) from public, anon, authenticated;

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

create trigger store_subscriptions_referral_refund
  after update of status on public.store_subscriptions
  for each row when (new.status = 'revoked' and old.status is distinct from 'revoked')
  execute function public.referral_subscription_refunded();

create function public.referral_account_deleted()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.cancel_pending_referrals(new.id, 'account_deleted');
  return new;
end;
$$;

create trigger profiles_referral_deleted
  after update of deleted_at on public.profiles
  for each row when (old.deleted_at is null and new.deleted_at is not null)
  execute function public.referral_account_deleted();

revoke all on function public.referral_subscription_refunded() from public, anon, authenticated;
revoke all on function public.referral_account_deleted() from public, anon, authenticated;

create or replace function public.get_my_referrals()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with mine as (
    select r.*,
      case
        when r.cancelled_at is not null then 'cancelled'
        when r.redeemed_at is not null then 'redeemed'
        when r.hold_until <= now() then 'earned'
        else 'pending'
      end as state
    from public.referrals r
    where r.referrer_id = (select auth.uid())
  )
  select jsonb_build_object(
    'referred_by', (
      select r.referrer_key_number from public.referrals r
      where r.referred_id = (select auth.uid()) and r.cancelled_at is null),
    'pending_months', coalesce((select sum(months) from mine where state = 'pending'), 0),
    'earned_months', coalesce((select sum(months) from mine where state in ('earned', 'redeemed')), 0),
    'redeemed_months', coalesce((select sum(months) from mine where state = 'redeemed'), 0),
    'outstanding_months', coalesce((select sum(months) from mine where state = 'earned'), 0),
    'introductions', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', id,
        'state', state,
        'months', months,
        'key_confirmed', key_confirmed_at is not null,
        'charge_confirmed', first_charge_at is not null,
        'hold_until', hold_until,
        'redeemed_at', redeemed_at,
        'created_at', created_at
      ) order by created_at desc)
      from mine), '[]'::jsonb)
  );
$$;
