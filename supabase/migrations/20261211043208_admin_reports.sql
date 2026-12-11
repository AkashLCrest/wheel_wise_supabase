-- Admin dashboard: Reports (Dec 2026).
--
-- One read-only function per report. Each returns a single jsonb object for the
-- WheelUI_Web Reports pages. All of them:
--   * check the caller is an administrator (subscriptions: owners only, as
--     Support has no billing access);
--   * take p_from (null = all time) for the period totals;
--   * return 'months': one row per calendar month (UTC) from the start of the
--     period, at most the last 24 months.
-- Subscription figures leave out Apple/Google sandbox (test) purchases unless
-- p_include_test is true.
--
-- Not reportable yet (shown as "Coming soon" in the dashboard): loyalty,
-- revenue amounts, orders / sales / inventory / fulfilment, sales by country.

-- Months covered by a report (internal helper).
create or replace function public.admin_report_months(p_from timestamptz)
returns setof timestamptz
language sql
stable
set search_path = ''
as $$
  select generate_series(
    greatest(
      date_trunc('month', coalesce(p_from, (select min(created_at) from public.profiles), now())),
      date_trunc('month', now()) - interval '23 months'
    ),
    date_trunc('month', now()),
    interval '1 month'
  );
$$;

revoke execute on function public.admin_report_months(timestamptz) from public, anon, authenticated;

-- 1. Free and premium memberships (loyalty: coming soon). Premium = a live
-- store subscription, the same rule as get_my_membership.
create or replace function public.admin_report_memberships(p_include_test boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;

  with accounts as (
    select p.id from public.profiles p where p.deleted_at is null
  ),
  live as (
    select distinct on (s.user_id) s.user_id, s.platform, s.plan_id, s.status, s.auto_renew
    from public.store_subscriptions s
    join accounts a on a.id = s.user_id
    where s.status in ('active', 'grace_period')
      and s.expires_at > now()
      and (p_include_test or s.environment = 'production')
    order by s.user_id, s.expires_at desc
  )
  select jsonb_build_object(
    'accounts', (select count(*) from accounts),
    'premium', (select count(*) from live),
    'free', (select count(*) from accounts) - (select count(*) from live),
    'premium_monthly', (select count(*) from live where plan_id = 'monthly'),
    'premium_annual', (select count(*) from live where plan_id = 'annual'),
    'premium_apple', (select count(*) from live where platform = 'apple'),
    'premium_google', (select count(*) from live where platform = 'google'),
    'premium_grace', (select count(*) from live where status = 'grace_period'),
    'premium_ending', (select count(*) from live where not auto_renew),
    'with_key', (select count(distinct k.owner_id) from public.keys k
                 join accounts a on a.id = k.owner_id where k.status = 'registered')
  ) into v_result;
  return v_result;
end;
$$;

-- 2. Subscription renewals and cancellations (owner only; revenue: coming soon).
-- Counted from the App Store / Google Play notifications in store_events.
-- Google sends a number: 1 recovered, 2 renewed, 3 cancelled, 4 purchased,
-- 7 restarted, 12 revoked, 13 expired.
create or replace function public.admin_report_subscriptions(
  p_from timestamptz default null,
  p_include_test boolean default false
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if public.admin_role() is distinct from 'owner' then
    raise exception 'only an owner can see subscription reports';
  end if;

  with subs as (
    select s.* from public.store_subscriptions s
    where p_include_test or s.environment = 'production'
  ),
  events as (
    select e.received_at,
      case
        when e.notification_type = 'SUBSCRIBED' or e.notification_type = '4' then 'new'
        when e.notification_type = 'DID_RENEW' or e.notification_type = '2' then 'renewed'
        when (e.notification_type = 'DID_CHANGE_RENEWAL_STATUS' and e.subtype = 'AUTO_RENEW_DISABLED')
          or e.notification_type = '3' then 'cancelled'
        when (e.notification_type = 'DID_CHANGE_RENEWAL_STATUS' and e.subtype = 'AUTO_RENEW_ENABLED')
          or e.notification_type in ('1', '7') then 'restarted'
        when e.notification_type = 'EXPIRED' or e.notification_type = '13' then 'expired'
        when e.notification_type in ('REFUND', 'REVOKE') or e.notification_type = '12' then 'refunded'
      end as kind
    from public.store_events e
    join subs s on s.store_subscription_id = e.store_subscription_id and s.platform = e.platform
  )
  select jsonb_build_object(
    'active', (select count(*) from subs where status in ('active', 'grace_period') and expires_at > now()),
    'auto_renew_on', (select count(*) from subs
                      where status in ('active', 'grace_period') and expires_at > now() and auto_renew),
    'auto_renew_off', (select count(*) from subs
                       where status in ('active', 'grace_period') and expires_at > now() and not auto_renew),
    'billing_problem', (select count(*) from subs where status in ('grace_period', 'billing_retry', 'on_hold')),
    'totals', (select jsonb_build_object(
        'new', count(*) filter (where kind = 'new'),
        'renewed', count(*) filter (where kind = 'renewed'),
        'cancelled', count(*) filter (where kind = 'cancelled'),
        'restarted', count(*) filter (where kind = 'restarted'),
        'expired', count(*) filter (where kind = 'expired'),
        'refunded', count(*) filter (where kind = 'refunded'))
      from events where p_from is null or received_at >= p_from),
    'months', (select coalesce(jsonb_agg(jsonb_build_object(
        'month', m.month,
        'new', (select count(*) from events e where e.kind = 'new' and e.received_at >= m.month and e.received_at < m.month + interval '1 month'),
        'renewed', (select count(*) from events e where e.kind = 'renewed' and e.received_at >= m.month and e.received_at < m.month + interval '1 month'),
        'cancelled', (select count(*) from events e where e.kind = 'cancelled' and e.received_at >= m.month and e.received_at < m.month + interval '1 month'),
        'expired', (select count(*) from events e where e.kind = 'expired' and e.received_at >= m.month and e.received_at < m.month + interval '1 month'),
        'refunded', (select count(*) from events e where e.kind = 'refunded' and e.received_at >= m.month and e.received_at < m.month + interval '1 month')
      ) order by m.month), '[]'::jsonb)
      from public.admin_report_months(p_from) as m(month))
  ) into v_result;
  return v_result;
end;
$$;

-- 4. KEY registrations, ownership transfers and replacement registrations.
-- A registration or transfer whose reason starts with "replaces" put a
-- replacement KEY on the member's account.
create or replace function public.admin_report_keys(p_from timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;

  with events as (
    select e.created_at,
      case
        when e.kind in ('registered', 'transferred') and e.reason like 'replaces %' then 'replacement'
        when e.kind = 'registered' then 'registered'
        when e.kind = 'transferred' then 'transferred'
        when e.kind = 'replaced' then 'reported'
        else e.kind
      end as kind
    from public.key_events e
  )
  select jsonb_build_object(
    'totals', (select jsonb_build_object(
        'registered', count(*) filter (where kind = 'registered'),
        'transferred', count(*) filter (where kind = 'transferred'),
        'replacement', count(*) filter (where kind = 'replacement'),
        'reported', count(*) filter (where kind = 'reported'),
        'reactivated', count(*) filter (where kind = 'reactivated'),
        'transfer_requested', count(*) filter (where kind = 'transfer_requested'))
      from events where p_from is null or created_at >= p_from),
    'reasons', (select jsonb_build_object(
        'lost', count(*) filter (where replace_reason = 'lost'),
        'damaged', count(*) filter (where replace_reason = 'damaged'),
        'defective', count(*) filter (where replace_reason = 'defective'))
      from public.keys where replaced_at is not null and (p_from is null or replaced_at >= p_from)),
    'batches', (select coalesce(jsonb_agg(jsonb_build_object(
        'label', b.label,
        'is_test', b.is_test,
        'created_at', b.created_at,
        'quantity', b.quantity,
        'unregistered', (select count(*) from public.keys k where k.batch_id = b.id and k.status = 'unregistered'),
        'registered', (select count(*) from public.keys k where k.batch_id = b.id and k.status = 'registered'),
        'replaced', (select count(*) from public.keys k where k.batch_id = b.id and k.status = 'replaced')
      ) order by b.created_at desc), '[]'::jsonb)
      from public.key_batches b),
    'months', (select coalesce(jsonb_agg(jsonb_build_object(
        'month', m.month,
        'registered', (select count(*) from events e where e.kind = 'registered' and e.created_at >= m.month and e.created_at < m.month + interval '1 month'),
        'transferred', (select count(*) from events e where e.kind = 'transferred' and e.created_at >= m.month and e.created_at < m.month + interval '1 month'),
        'replacement', (select count(*) from events e where e.kind = 'replacement' and e.created_at >= m.month and e.created_at < m.month + interval '1 month')
      ) order by m.month), '[]'::jsonb)
      from public.admin_report_months(p_from) as m(month))
  ) into v_result;
  return v_result;
end;
$$;

-- 7. Introduce a Friend referrals and resulting conversions, and
-- 8. complimentary months earned, redeemed and outstanding.
-- One function: both pages read the same referral rows.
create or replace function public.admin_report_referrals(p_from timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;

  with rows as (
    select r.*,
      case
        when r.cancelled_at is not null then 'cancelled'
        when r.redeemed_at is not null then 'redeemed'
        when r.hold_until <= now() then 'earned'
        else 'pending'
      end as state
    from public.referrals r
  ),
  period as (
    select * from rows where p_from is null or created_at >= p_from
  )
  select jsonb_build_object(
    'introductions', (select jsonb_build_object(
        'total', count(*),
        'registration', count(*) filter (where source = 'registration'),
        'checkout', count(*) filter (where source = 'checkout'),
        'key_confirmed', count(*) filter (where key_confirmed_at is not null),
        'first_charge', count(*) filter (where first_charge_at is not null),
        'qualified', count(*) filter (where key_confirmed_at is not null and first_charge_at is not null),
        'cancelled', count(*) filter (where state = 'cancelled'),
        'referrers', count(distinct referrer_id))
      from period),
    -- Months as they stand today (all time), whatever the period.
    'months_now', (select jsonb_build_object(
        'waiting', coalesce(sum(months) filter (where state = 'pending' and hold_until is null), 0),
        'holding', coalesce(sum(months) filter (where state = 'pending' and hold_until is not null), 0),
        'outstanding', coalesce(sum(months) filter (where state = 'earned'), 0),
        'redeemed', coalesce(sum(months) filter (where state = 'redeemed'), 0),
        'redeemed_apple', coalesce(sum(months) filter (where state = 'redeemed' and redeemed_platform = 'apple'), 0),
        'redeemed_google', coalesce(sum(months) filter (where state = 'redeemed' and redeemed_platform = 'google'), 0),
        'cancelled', coalesce(sum(months) filter (where state = 'cancelled'), 0))
      from rows),
    -- Months that became earned / were redeemed inside the period.
    'months_period', (select jsonb_build_object(
        'earned', coalesce(sum(months) filter (where state <> 'cancelled' and hold_until <= now()
                                                and (p_from is null or hold_until >= p_from)), 0),
        'redeemed', coalesce(sum(months) filter (where redeemed_at is not null
                                                  and (p_from is null or redeemed_at >= p_from)), 0))
      from rows),
    'months', (select coalesce(jsonb_agg(jsonb_build_object(
        'month', m.month,
        'introductions', (select count(*) from rows r where r.created_at >= m.month and r.created_at < m.month + interval '1 month'),
        'qualified', (select count(*) from rows r where r.hold_until is not null
                       and greatest(r.key_confirmed_at, r.first_charge_at) >= m.month
                       and greatest(r.key_confirmed_at, r.first_charge_at) < m.month + interval '1 month'),
        'earned', (select coalesce(sum(r.months), 0) from rows r where r.state <> 'cancelled' and r.hold_until <= now()
                    and r.hold_until >= m.month and r.hold_until < m.month + interval '1 month'),
        'redeemed', (select coalesce(sum(r.months), 0) from rows r where r.redeemed_at >= m.month and r.redeemed_at < m.month + interval '1 month')
      ) order by m.month), '[]'::jsonb)
      from public.admin_report_months(p_from) as m(month))
  ) into v_result;
  return v_result;
end;
$$;

-- 9. Membership growth and retention.
create or replace function public.admin_report_growth(
  p_from timestamptz default null,
  p_include_test boolean default false
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;

  with subs as (
    select s.* from public.store_subscriptions s
    where p_include_test or s.environment = 'production'
  ),
  -- Each member who has ever paid: when they first subscribed, and whether
  -- they are a member now.
  payers as (
    select s.user_id,
      min(s.created_at) as first_paid,
      bool_or(s.status in ('active', 'grace_period') and s.expires_at > now()) as active_now,
      max(s.expires_at) as last_expiry
    from subs s
    group by s.user_id
  )
  select jsonb_build_object(
    'totals', jsonb_build_object(
      'new_accounts', (select count(*) from public.profiles where p_from is null or created_at >= p_from),
      'deleted_accounts', (select count(*) from public.profiles where deleted_at is not null
                           and (p_from is null or deleted_at >= p_from)),
      'new_premium', (select count(*) from payers where p_from is null or first_paid >= p_from),
      'lapsed', (select count(*) from payers where not active_now
                 and (p_from is null or last_expiry >= p_from))
    ),
    'retention', jsonb_build_object(
      'ever_paid', (select count(*) from payers),
      'still_premium', (select count(*) from payers where active_now)
    ),
    'months', (select coalesce(jsonb_agg(jsonb_build_object(
        'month', m.month,
        'new_accounts', (select count(*) from public.profiles p where p.created_at >= m.month and p.created_at < m.month + interval '1 month'),
        'deleted_accounts', (select count(*) from public.profiles p where p.deleted_at >= m.month and p.deleted_at < m.month + interval '1 month'),
        'new_premium', (select count(*) from payers x where x.first_paid >= m.month and x.first_paid < m.month + interval '1 month'),
        'lapsed', (select count(*) from payers x where not x.active_now and x.last_expiry >= m.month and x.last_expiry < m.month + interval '1 month'),
        'accounts_end', (select count(*) from public.profiles p where p.created_at < m.month + interval '1 month'
                          and (p.deleted_at is null or p.deleted_at >= m.month + interval '1 month'))
      ) order by m.month), '[]'::jsonb)
      from public.admin_report_months(p_from) as m(month))
  ) into v_result;
  return v_result;
end;
$$;

-- 10. Member experience and educational feedback: Brain De Fogger progress and
-- the feedback averages (the full answers are on the Feedback page).
create or replace function public.admin_report_education(p_from timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;

  select jsonb_build_object(
    'teaching', (select jsonb_build_object(
        'members', count(*),
        'new', count(*) filter (where status = 'new'),
        'started', count(*) filter (where status = 'started'),
        'skipped', count(*) filter (where status = 'skipped'),
        'completed', count(*) filter (where status = 'completed'),
        'average_lessons', round(coalesce(avg(cardinality(done_lessons)), 0), 1))
      from public.teaching_progress
      where p_from is null or saved_at >= p_from),
    -- How many members finished each of the 8 lessons (1-8).
    'lessons', (select coalesce(jsonb_agg(jsonb_build_object(
        'lesson', l + 1,
        'done', (select count(*) from public.teaching_progress t
                 where l::smallint = any (t.done_lessons) and (p_from is null or t.saved_at >= p_from))
      ) order by l), '[]'::jsonb)
      from generate_series(0, 7) as l),
    'feedback', (select jsonb_build_object(
        'replies', count(*),
        'app_ease', round(avg(app_ease), 1),
        'key_ease', round(avg(key_ease), 1),
        'method_understanding', round(avg(method_understanding), 1),
        'educational_benefit', round(avg(educational_benefit), 1),
        'aha_first_day', count(*) filter (where aha_time in ('first_session', 'first_day')),
        'aha_answered', count(aha_time))
      from public.feedback
      where p_from is null or created_at >= p_from)
  ) into v_result;
  return v_result;
end;
$$;

revoke execute on function public.admin_report_memberships(boolean) from public, anon;
revoke execute on function public.admin_report_subscriptions(timestamptz, boolean) from public, anon;
revoke execute on function public.admin_report_keys(timestamptz) from public, anon;
revoke execute on function public.admin_report_referrals(timestamptz) from public, anon;
revoke execute on function public.admin_report_growth(timestamptz, boolean) from public, anon;
revoke execute on function public.admin_report_education(timestamptz) from public, anon;
grant execute on function public.admin_report_memberships(boolean) to authenticated;
grant execute on function public.admin_report_subscriptions(timestamptz, boolean) to authenticated;
grant execute on function public.admin_report_keys(timestamptz) to authenticated;
grant execute on function public.admin_report_referrals(timestamptz) to authenticated;
grant execute on function public.admin_report_growth(timestamptz, boolean) to authenticated;
grant execute on function public.admin_report_education(timestamptz) to authenticated;
