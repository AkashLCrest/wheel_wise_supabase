-- public.get_my_referrals()
--
-- RPC: the member's Introduce a Friend picture as jsonb: referred_by (the KEY
-- number that introduced them, or null), pending_months, earned_months (ever
-- earned, incl. redeemed), redeemed_months, outstanding_months (earned, not yet
-- redeemed) and introductions (state, months, key_confirmed, charge_confirmed,
-- hold_until, redeemed_at, created_at; cancelled ones listed with state
-- 'cancelled' and no reason, left out of the totals).
--
-- Created in migration: 20261208111617_referrals; changed in
-- 20261208115219_referral_cancellations (cancelled ones listed).
-- Reference copy (as created in the migration). Do not apply
-- this file; change functions with a new migration.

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

revoke all on function public.get_my_referrals() from public, anon;
grant execute on function public.get_my_referrals() to authenticated;
