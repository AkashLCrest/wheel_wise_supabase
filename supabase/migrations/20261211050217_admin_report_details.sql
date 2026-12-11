-- Reports: the members behind the figures (Dec 2026).
--
-- admin_report_details(report, from, include_test) returns one row per member
-- or event for a report (at most 1000, newest first), as a jsonb array:
--   memberships    every account: free or premium, plan, store, premium since, KEY
--   subscriptions  store events in the period, with the member (owners only)
--   keys           KEY registrations, transfers and replacements in the period
--   referrals      who introduced whom, and how far the friend has got
--   free-months    each referrer's months: waiting, in the hold, outstanding, used
--   growth         members who joined, became premium, lapsed or left in the period
--   experience     Brain De Fogger progress per member
-- Feedback is never linked to a member: it stays anonymised.

-- A member's name, email and membership number (internal helper).
create or replace function public.admin_report_person(p_user uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select case when p_user is null then null else jsonb_build_object(
    'name', nullif(btrim(p.full_name), ''),
    'email', coalesce(u.email::text, p.deleted_email),
    'membership_id', p.membership_id,
    'deleted', p.deleted_at is not null
  ) end
  from (select p_user as id) x
  left join public.profiles p on p.id = x.id
  left join auth.users u on u.id = x.id;
$$;

revoke execute on function public.admin_report_person(uuid) from public, anon, authenticated;

create or replace function public.admin_report_details(
  p_report text,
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
  if p_report = 'subscriptions' and public.admin_role() is distinct from 'owner' then
    raise exception 'only an owner can see subscription reports';
  end if;

  if p_report = 'memberships' then
    with subs as (
      select s.* from public.store_subscriptions s
      where p_include_test or s.environment = 'production'
    )
    select coalesce(jsonb_agg(row_data order by (row_data->>'premium')::boolean desc, row_data->>'joined' desc), '[]'::jsonb)
    into v_result
    from (
      select jsonb_build_object(
        'person', public.admin_report_person(p.id),
        'joined', p.created_at,
        'premium', live.user_id is not null,
        'plan', live.plan_id,
        'platform', live.platform,
        'expires_at', live.expires_at,
        'auto_renew', live.auto_renew,
        'premium_since', (select min(s.created_at) from subs s where s.user_id = p.id),
        'keys', (select string_agg(k.key_number, ', ' order by k.key_number) from public.keys k
                 where k.owner_id = p.id and k.status = 'registered')
      ) as row_data
      from public.profiles p
      left join lateral (
        select s.user_id, s.plan_id, s.platform, s.expires_at, s.auto_renew
        from subs s
        where s.user_id = p.id and s.status in ('active', 'grace_period') and s.expires_at > now()
        order by s.expires_at desc
        limit 1
      ) live on true
      where p.deleted_at is null
      order by p.created_at desc
      limit 1000
    ) x;

  elsif p_report = 'subscriptions' then
    select coalesce(jsonb_agg(jsonb_build_object(
        'at', e.received_at,
        'person', public.admin_report_person(s.user_id),
        'event', case
          when e.notification_type = 'SUBSCRIBED' or e.notification_type = '4' then 'new'
          when e.notification_type = 'DID_RENEW' or e.notification_type = '2' then 'renewed'
          when (e.notification_type = 'DID_CHANGE_RENEWAL_STATUS' and e.subtype = 'AUTO_RENEW_DISABLED')
            or e.notification_type = '3' then 'cancelled'
          when (e.notification_type = 'DID_CHANGE_RENEWAL_STATUS' and e.subtype = 'AUTO_RENEW_ENABLED')
            or e.notification_type in ('1', '7') then 'restarted'
          when e.notification_type = 'EXPIRED' or e.notification_type = '13' then 'expired'
          when e.notification_type in ('REFUND', 'REVOKE') or e.notification_type = '12' then 'refunded'
          else 'other'
        end,
        'platform', s.platform,
        'plan', s.plan_id,
        'test', s.environment = 'sandbox'
      ) order by e.received_at desc), '[]'::jsonb)
    into v_result
    from (
      select * from public.store_events
      where p_from is null or received_at >= p_from
      order by received_at desc
      limit 1000
    ) e
    join public.store_subscriptions s
      on s.store_subscription_id = e.store_subscription_id and s.platform = e.platform
    where p_include_test or s.environment = 'production';

  elsif p_report = 'keys' then
    select coalesce(jsonb_agg(jsonb_build_object(
        'at', e.created_at,
        'key_number', e.key_number,
        'event', case
          when e.kind in ('registered', 'transferred') and e.reason like 'replaces %' then 'replacement'
          when e.kind = 'replaced' then 'reported'
          else e.kind
        end,
        'from', public.admin_report_person(e.from_user),
        'to', public.admin_report_person(e.to_user),
        'reason', e.reason
      ) order by e.created_at desc, e.id desc), '[]'::jsonb)
    into v_result
    from (
      select * from public.key_events
      where p_from is null or created_at >= p_from
      order by created_at desc, id desc
      limit 1000
    ) e;

  elsif p_report = 'referrals' then
    select coalesce(jsonb_agg(jsonb_build_object(
        'at', r.created_at,
        'referrer', public.admin_report_person(r.referrer_id),
        'key_number', r.referrer_key_number,
        'friend', coalesce(public.admin_report_person(r.referred_id),
                           jsonb_build_object('name', null, 'email', r.checkout_email, 'membership_id', null, 'deleted', false)),
        'source', r.source,
        'key_confirmed_at', r.key_confirmed_at,
        'first_charge_at', r.first_charge_at,
        'hold_until', r.hold_until,
        'redeemed_at', r.redeemed_at,
        'redeemed_platform', r.redeemed_platform,
        'cancelled_at', r.cancelled_at,
        'cancel_reason', r.cancel_reason,
        'state', case
          when r.cancelled_at is not null then 'cancelled'
          when r.redeemed_at is not null then 'redeemed'
          when r.hold_until <= now() then 'earned'
          else 'pending'
        end
      ) order by r.created_at desc), '[]'::jsonb)
    into v_result
    from (
      select * from public.referrals
      where p_from is null or created_at >= p_from
      order by created_at desc
      limit 1000
    ) r;

  elsif p_report = 'free-months' then
    -- All time, like the "Months today" figures.
    with rows as (
      select r.*,
        case
          when r.cancelled_at is not null then 'cancelled'
          when r.redeemed_at is not null then 'redeemed'
          when r.hold_until <= now() then 'earned'
          else 'pending'
        end as state
      from public.referrals r
    )
    select coalesce(jsonb_agg(row_data order by (row_data->>'outstanding')::int desc, row_data->>'last' desc), '[]'::jsonb)
    into v_result
    from (
      select jsonb_build_object(
        'person', public.admin_report_person(referrer_id),
        'keys', string_agg(distinct referrer_key_number, ', '),
        'introductions', count(*),
        'waiting', coalesce(sum(months) filter (where state = 'pending' and hold_until is null), 0),
        'holding', coalesce(sum(months) filter (where state = 'pending' and hold_until is not null), 0),
        'outstanding', coalesce(sum(months) filter (where state = 'earned'), 0),
        'redeemed', coalesce(sum(months) filter (where state = 'redeemed'), 0),
        'cancelled', coalesce(sum(months) filter (where state = 'cancelled'), 0),
        'last', max(created_at)
      ) as row_data
      from rows
      group by referrer_id
      limit 1000
    ) x;

  elsif p_report = 'growth' then
    with subs as (
      select s.* from public.store_subscriptions s
      where p_include_test or s.environment = 'production'
    ),
    payers as (
      select s.user_id,
        min(s.created_at) as first_paid,
        bool_or(s.status in ('active', 'grace_period') and s.expires_at > now()) as active_now,
        max(s.expires_at) as last_expiry
      from subs s
      group by s.user_id
    )
    select coalesce(jsonb_agg(row_data order by row_data->>'joined' desc), '[]'::jsonb)
    into v_result
    from (
      select jsonb_build_object(
        'person', public.admin_report_person(p.id),
        'joined', p.created_at,
        'first_paid', x.first_paid,
        'ended', case when x.user_id is not null and not x.active_now then x.last_expiry end,
        'deleted_at', p.deleted_at,
        'status', case
          when p.deleted_at is not null then 'deleted'
          when x.active_now then 'premium'
          when x.user_id is not null then 'ended'
          else 'free'
        end
      ) as row_data
      from public.profiles p
      left join payers x on x.user_id = p.id
      where p_from is null
        or p.created_at >= p_from
        or p.deleted_at >= p_from
        or x.first_paid >= p_from
        or (not x.active_now and x.last_expiry >= p_from)
      order by p.created_at desc
      limit 1000
    ) y;

  elsif p_report = 'experience' then
    select coalesce(jsonb_agg(jsonb_build_object(
        'person', public.admin_report_person(t.user_id),
        'status', t.status,
        'lessons_done', cardinality(t.done_lessons),
        'lesson', t.lesson + 1,
        'saved_at', t.saved_at
      ) order by t.saved_at desc), '[]'::jsonb)
    into v_result
    from (
      select * from public.teaching_progress
      where p_from is null or saved_at >= p_from
      order by saved_at desc
      limit 1000
    ) t;

  else
    raise exception 'unknown report %', p_report;
  end if;

  return v_result;
end;
$$;

revoke execute on function public.admin_report_details(text, timestamptz, boolean) from public, anon;
grant execute on function public.admin_report_details(text, timestamptz, boolean) to authenticated;
