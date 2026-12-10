-- Introduce a Friend (referral rewards). Sam approved (Dec 2026), subject to
-- testing on both platforms:
--   * complimentary months applied automatically on Android, one-tap on Apple;
--   * the same entitlement on both platforms, no limit on introductions;
--   * a 30-day hold after BOTH the qualifying KEY purchase and the referred
--     member's first paid Premium charge are confirmed;
--   * members see pending, earned, redeemed and outstanding months;
--   * the referrer's visible KEY number is accepted at KEY checkout and at APP
--     registration, with safeguards against duplicate/conflicting attribution.
--
-- One row per introduction. Its state comes from the dates (no status column,
-- no scheduled job):
--   cancelled  cancelled_at set (refund, fraud, conflict found later)
--   redeemed   redeemed_at set (months applied in the store)
--   earned     hold_until <= now(), not redeemed  -> "outstanding"
--   pending    otherwise (waiting for the KEY, the first charge or the hold)
--
--   apply_referral(key_number)  APP registration: the new member enters the
--       referrer's KEY number. Accepted only before their first paid charge.
--   get_my_referrals()          the member's referrer and their introductions
--       with month totals per state.
-- Triggers fill in the confirmations:
--   key_events 'registered' for the referred member  -> key_confirmed_at
--       (a new or replacement KEY; a transferred second-hand KEY is not a
--       purchase and does not count)
--   store_subscriptions becomes 'active' for them    -> first_charge_at
--   both set -> hold_until = the later one + 30 days.
-- KEY checkout does not exist yet: source/checkout_ref/checkout_email hold its
-- attribution when it is built (one referral per order).

-- 1. Table ---------------------------------------------------------------------

create table public.referrals (
  id uuid primary key default gen_random_uuid(),
  referrer_id uuid not null references auth.users (id),
  referrer_key_number text not null references public.keys (key_number),
  referred_id uuid references auth.users (id),
  source text not null default 'registration'
    check (source in ('registration', 'checkout')),
  checkout_ref text unique,
  checkout_email text,
  months smallint not null default 1 check (months between 1 and 12),
  key_confirmed_at timestamptz,
  first_charge_at timestamptz,
  hold_until timestamptz,
  redeemed_at timestamptz,
  redeemed_platform text check (redeemed_platform in ('apple', 'google')),
  redeemed_ref text,
  cancelled_at timestamptz,
  cancel_reason text check (cancel_reason is null or char_length(cancel_reason) <= 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (referred_id is null or referred_id <> referrer_id),
  check (source = 'checkout' or referred_id is not null),
  check (source = 'registration' or checkout_ref is not null),
  check ((redeemed_at is null) = (redeemed_platform is null))
);

-- A member is introduced by one referrer only: the first attribution wins.
create unique index referrals_one_per_referred_idx
  on public.referrals (referred_id) where cancelled_at is null;
create index referrals_referrer_idx on public.referrals (referrer_id, created_at desc);

alter table public.referrals enable row level security;
revoke all on public.referrals from anon, authenticated;

comment on table public.referrals is
  'Introduce a Friend: one row per introduction and its complimentary months. State: cancelled / redeemed / earned (hold_until passed) / pending. Members use apply_referral and get_my_referrals.';
comment on column public.referrals.referrer_key_number is
  'The visible KEY number the new member (or checkout) gave; it identified the referrer.';
comment on column public.referrals.months is
  'Complimentary months this introduction earns.';
comment on column public.referrals.key_confirmed_at is
  'When the referred member''s qualifying KEY purchase was confirmed (new or replacement KEY registered).';
comment on column public.referrals.first_charge_at is
  'When the referred member''s first paid Premium subscription charge was confirmed.';
comment on column public.referrals.hold_until is
  'Later of key_confirmed_at / first_charge_at + 30 days; the months are earned after this.';
comment on column public.referrals.redeemed_ref is
  'Store reference of the applied months (Google Play deferral / Apple offer redemption).';

-- 2. Hold date and updated_at --------------------------------------------------

create function public.referral_set_hold()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.hold_until := case
    when new.key_confirmed_at is not null and new.first_charge_at is not null
      then greatest(new.key_confirmed_at, new.first_charge_at) + interval '30 days'
  end;
  new.updated_at := now();
  return new;
end;
$$;

create trigger referrals_set_hold
  before insert or update on public.referrals
  for each row execute function public.referral_set_hold();

-- 3. Confirmations ------------------------------------------------------------

-- A new or replacement KEY registered by the referred member (not a transfer).
create function public.referral_key_confirmed()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.referrals set key_confirmed_at = new.created_at
  where referred_id = new.to_user
    and cancelled_at is null
    and key_confirmed_at is null;
  return new;
end;
$$;

create trigger key_events_referral
  after insert on public.key_events
  for each row when (new.kind = 'registered' and new.to_user is not null)
  execute function public.referral_key_confirmed();

-- The referred member's first paid Premium charge (there is no free trial:
-- a subscription that becomes active has been paid).
create function public.referral_first_charge()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.referrals set first_charge_at = now()
  where referred_id = new.user_id
    and cancelled_at is null
    and first_charge_at is null;
  return new;
end;
$$;

create trigger store_subscriptions_referral
  after insert or update of status on public.store_subscriptions
  for each row when (new.status = 'active')
  execute function public.referral_first_charge();

-- 4. Member RPCs --------------------------------------------------------------

-- APP registration: the new member gives their referrer's KEY number.
-- Returns: applied | invalid_format | not_found | own_key | already_referred
--          | too_late
create function public.apply_referral(p_key_number text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_number text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  v_referrer uuid;
  v_key_at timestamptz;
begin
  if v_user is null then
    raise exception 'not signed in';
  end if;
  if v_number !~ '^WK[0-9]{6,}$' then
    return 'invalid_format';
  end if;

  -- One referrer per member. Lock the member's rows against a parallel call.
  perform 1 from public.profiles where id = v_user for update;
  if exists (select 1 from public.referrals
             where referred_id = v_user and cancelled_at is null) then
    return 'already_referred';
  end if;
  -- Only before the member's first paid charge (it is a registration step).
  if exists (select 1 from public.store_subscriptions where user_id = v_user) then
    return 'too_late';
  end if;

  select k.owner_id into v_referrer
  from public.keys k
  join public.profiles p on p.id = k.owner_id
  where k.key_number = v_number
    and k.status = 'registered'
    and p.deleted_at is null;
  if v_referrer is null then
    return 'not_found';
  end if;
  if v_referrer = v_user then
    return 'own_key';
  end if;

  -- A KEY the member registered before entering the number still counts.
  select min(e.created_at) into v_key_at
  from public.key_events e
  where e.to_user = v_user and e.kind = 'registered';

  insert into public.referrals (referrer_id, referrer_key_number, referred_id, key_confirmed_at)
  values (v_referrer, v_number, v_user, v_key_at);
  return 'applied';
end;
$$;

-- The member's own referral picture: who introduced them (KEY number only)
-- and the introductions they made, with month totals per state.
create function public.get_my_referrals()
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
      from mine where state <> 'cancelled'), '[]'::jsonb)
  );
$$;

revoke all on function public.apply_referral(text) from public, anon;
revoke all on function public.get_my_referrals() from public, anon;
revoke all on function public.referral_key_confirmed() from public, anon, authenticated;
revoke all on function public.referral_first_charge() from public, anon, authenticated;
grant execute on function public.apply_referral(text) to authenticated;
grant execute on function public.get_my_referrals() to authenticated;
