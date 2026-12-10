-- Introduce a Friend: applying earned months in the stores, platform wording
-- in the pushes, and KEY checkout attribution.
--
--   Google (automatic): the edge function apply-referral-months (hourly
--     pg_cron job 'referral-apply-google') defers the referrer's active Google
--     subscription by one month (purchases.subscriptionsv2.defer) for each
--     earned month, then calls referral_mark_applied().
--   Apple (one tap): the app asks the edge function referral-offer, which
--     claims an earned month (claim_referral_offer, sets offer_claimed_at) and
--     signs the promotional offer 'referral_free_month' (Free, 1 month). The
--     member confirms on Apple's sheet; when the offer shows up on their
--     subscription (store_subscriptions.store_data, saved by verify-purchase /
--     apple-notifications) the trigger store_subscriptions_referral_offer
--     marks the claimed month applied.
--   KEY checkout: the shop's server calls record_checkout_referral() with the
--     order reference, buyer email and the referrer's KEY number. The
--     introduction is linked to the buyer's account when it exists or when
--     they sign up with that email (link_checkout_referral).

-- 1. Columns ------------------------------------------------------------------

alter table public.referrals add column offer_claimed_at timestamptz;
comment on column public.referrals.offer_claimed_at is
  'Apple: when the member asked for the promotional offer for this month (referral-offer). Marked redeemed once the offer shows on their subscription.';

-- 2. Mark applied (Google job, Apple trigger) ---------------------------------

create function public.referral_mark_applied(p_referral uuid, p_platform text, p_ref text)
returns boolean
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_referrer uuid;
begin
  update public.referrals set
    redeemed_at = now(),
    redeemed_platform = p_platform,
    redeemed_ref = left(p_ref, 200)
  where id = p_referral
    and redeemed_at is null
    and cancelled_at is null
    and hold_until <= now()
  returning referrer_id into v_referrer;
  if v_referrer is null then
    return false;
  end if;
  perform public.send_referral_push(
    v_referrer,
    'referralAppliedTitle',
    case when p_platform = 'apple' then 'referralAppliedBodyApple' else 'referralAppliedBodyGoogle' end
  );
  return true;
end;
$$;

revoke all on function public.referral_mark_applied(uuid, text, text) from public, anon, authenticated;
grant execute on function public.referral_mark_applied(uuid, text, text) to service_role;

-- 3. Google: earned months to apply -------------------------------------------

-- Earned, not applied, referrer has an active Google subscription (the one
-- that runs longest). Oldest first.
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

-- A deferral moves expires_at on, which is not a renewal: no "Membership
-- renewed" push when the new date is one a referral month was applied to.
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

-- 4. Apple: claim a month, and spot the redeemed offer ------------------------

-- Service role (edge function referral-offer). Returns jsonb:
--   { result: 'ok', product_id, transaction_id }   sign the offer for these
--   { result: 'nothing_to_claim' }                 no earned month left
--   { result: 'no_subscription' }                  never subscribed on Apple
--                                                  (Apple only offers it to
--                                                  current or past subscribers)
--   { result: 'offer_pending' }                    a free month is already
--                                                  waiting for the next renewal
create function public.claim_referral_offer(p_user uuid)
returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_sub record;
  v_referral uuid;
begin
  perform 1 from public.profiles where id = p_user for update;

  select ss.product_id, ss.store_data into v_sub
  from public.store_subscriptions ss
  where ss.user_id = p_user and ss.platform = 'apple'
  order by ss.expires_at desc nulls last
  limit 1;
  if not found then
    return jsonb_build_object('result', 'no_subscription');
  end if;
  if v_sub.store_data #>> '{renewal,offerIdentifier}' = 'referral_free_month' then
    return jsonb_build_object('result', 'offer_pending');
  end if;

  -- Reuse an earlier claim the member didn't finish (sheet closed).
  select r.id into v_referral
  from public.referrals r
  where r.referrer_id = p_user
    and r.redeemed_at is null
    and r.cancelled_at is null
    and r.hold_until <= now()
  order by r.offer_claimed_at nulls last, r.hold_until
  limit 1;
  if v_referral is null then
    return jsonb_build_object('result', 'nothing_to_claim');
  end if;
  update public.referrals set offer_claimed_at = coalesce(offer_claimed_at, now())
  where id = v_referral;

  return jsonb_build_object(
    'result', 'ok',
    'product_id', v_sub.product_id,
    'transaction_id', v_sub.store_data #>> '{transaction,transactionId}'
  );
end;
$$;

revoke all on function public.claim_referral_offer(uuid) from public, anon, authenticated;
grant execute on function public.claim_referral_offer(uuid) to service_role;

-- The offer newly appears on the subscription: waiting for the next renewal
-- (active subscriber), or on a new transaction (lapsed subscriber who bought
-- again with it). Marks the member's claimed month applied.
create function public.referral_offer_redeemed()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  v_new_pending boolean := coalesce(
    new.store_data #>> '{renewal,offerIdentifier}' = 'referral_free_month', false);
  v_old_pending boolean := tg_op = 'UPDATE' and coalesce(
    old.store_data #>> '{renewal,offerIdentifier}' = 'referral_free_month', false);
  v_new_txn boolean := coalesce(
    new.store_data #>> '{transaction,offerIdentifier}' = 'referral_free_month', false)
    and (tg_op = 'INSERT'
         or new.store_data #>> '{transaction,transactionId}'
            is distinct from old.store_data #>> '{transaction,transactionId}');
  v_referral uuid;
begin
  if new.platform <> 'apple' or v_old_pending or not (v_new_pending or v_new_txn) then
    return new;
  end if;
  select r.id into v_referral
  from public.referrals r
  where r.referrer_id = new.user_id
    and r.offer_claimed_at is not null
    and r.redeemed_at is null
    and r.cancelled_at is null
  order by r.offer_claimed_at
  limit 1;
  if v_referral is not null then
    perform public.referral_mark_applied(
      v_referral, 'apple',
      new.store_subscription_id || ':' || coalesce(new.store_data #>> '{transaction,transactionId}', ''));
  end if;
  return new;
end;
$$;

revoke all on function public.referral_offer_redeemed() from public, anon, authenticated;

create trigger store_subscriptions_referral_offer
  after insert or update of store_data on public.store_subscriptions
  for each row execute function public.referral_offer_redeemed();

-- 5. "Month earned" push in the member's platform wording ---------------------

CREATE OR REPLACE FUNCTION public.send_referral_earned_pushes()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  due record;
  v_platform text;
begin
  for due in
    update public.referrals r
    set earned_notified_at = now()
    where r.hold_until <= now()
      and r.cancelled_at is null
      and r.earned_notified_at is null
    returning r.referrer_id
  loop
    -- The store of the member's latest subscription, if any.
    select ss.platform into v_platform
    from public.store_subscriptions ss
    where ss.user_id = due.referrer_id
    order by ss.expires_at desc nulls last
    limit 1;
    perform public.send_referral_push(
      due.referrer_id,
      'referralEarnedTitle',
      case v_platform
        when 'google' then 'referralEarnedBodyGoogle'
        when 'apple' then 'referralEarnedBodyApple'
        else 'referralEarnedBodyNoMembership'
      end
    );
  end loop;
end;
$function$;

-- 6. KEY checkout attribution -------------------------------------------------

-- Links an unlinked checkout introduction made with the member's email.
-- First attribution wins: nothing happens if the member already has one.
-- Like the registration step, only before their first paid charge.
create function public.link_checkout_referral(p_user uuid)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_email text;
  v_ref public.referrals%rowtype;
  v_key_at timestamptz;
begin
  select lower(u.email) into v_email from auth.users u where u.id = p_user;
  if v_email is null
     or exists (select 1 from public.referrals
                where referred_id = p_user and cancelled_at is null)
     or exists (select 1 from public.store_subscriptions where user_id = p_user) then
    return;
  end if;
  select * into v_ref
  from public.referrals r
  where r.source = 'checkout'
    and r.referred_id is null
    and r.cancelled_at is null
    and r.checkout_email = v_email
  order by r.created_at
  limit 1
  for update;
  if not found then
    return;
  end if;
  if v_ref.referrer_id = p_user then
    update public.referrals set cancelled_at = now(), cancel_reason = 'own_key'
    where id = v_ref.id;
    return;
  end if;
  select min(e.created_at) into v_key_at
  from public.key_events e
  where e.to_user = p_user and e.kind = 'registered';
  update public.referrals set referred_id = p_user, key_confirmed_at = v_key_at
  where id = v_ref.id;
end;
$$;

revoke all on function public.link_checkout_referral(uuid) from public, anon, authenticated;

-- Server use only (the shop's checkout, with the service role key), once the
-- order is paid. Returns: applied | invalid_format | not_found | own_key
-- | duplicate | invalid_order.
create function public.record_checkout_referral(
  p_checkout_ref text, p_email text, p_key_number text
)
returns text
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_number text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  v_order text := nullif(btrim(coalesce(p_checkout_ref, '')), '');
  v_email text := lower(nullif(btrim(coalesce(p_email, '')), ''));
  v_referrer uuid;
  v_buyer uuid;
begin
  if v_order is null or char_length(v_order) > 200
     or v_email is null or v_email !~ '^[^@\s]+@[^@\s]+$' then
    return 'invalid_order';
  end if;
  if v_number !~ '^WK[0-9]{6,}$' then
    return 'invalid_format';
  end if;
  if exists (select 1 from public.referrals where checkout_ref = v_order) then
    return 'duplicate';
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
  -- The buyer may already have an account.
  select u.id into v_buyer from auth.users u where lower(u.email) = v_email;
  if v_buyer = v_referrer then
    return 'own_key';
  end if;

  insert into public.referrals (referrer_id, referrer_key_number, source, checkout_ref, checkout_email)
  values (v_referrer, v_number, 'checkout', v_order, v_email);

  if v_buyer is not null then
    perform public.link_checkout_referral(v_buyer);
  end if;
  return 'applied';
end;
$$;

revoke all on function public.record_checkout_referral(text, text, text) from public, anon, authenticated;
grant execute on function public.record_checkout_referral(text, text, text) to service_role;

-- Sign-up: a checkout introduction made with the new member's email comes
-- first; then the KEY number typed on the form (record_referral answers
-- already_referred if the checkout one was linked).
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, full_name, language)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'full_name', ''),
    coalesce(new.raw_user_meta_data ->> 'language', 'en')
  );
  -- Introduce a Friend. Never blocks the sign-up.
  begin
    perform public.link_checkout_referral(new.id);
  exception when others then
    null;
  end;
  if coalesce(new.raw_user_meta_data ->> 'referral_key', '') <> '' then
    begin
      perform public.record_referral(new.id, new.raw_user_meta_data ->> 'referral_key');
    exception when others then
      null;
    end;
  end if;
  return new;
end;
$$;

-- 7. Jobs ---------------------------------------------------------------------

-- Calls apply-referral-months (same Vault secrets as the push functions).
create function public.run_referral_apply_google()
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  fn_url text;
  secret text;
begin
  if not exists (select 1 from public.referral_months_due_google()) then
    return;
  end if;
  select decrypted_secret into fn_url
  from vault.decrypted_secrets where name = 'push_function_url';
  select decrypted_secret into secret
  from vault.decrypted_secrets where name = 'push_webhook_secret';
  if fn_url is null or secret is null then
    return;
  end if;
  perform net.http_post(
    url := fn_url || '/apply-referral-months',
    body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', secret),
    timeout_milliseconds := 60000
  );
end;
$$;

revoke all on function public.run_referral_apply_google() from public, anon, authenticated;

select cron.schedule('referral-apply-google', '30 * * * *', 'select public.run_referral_apply_google()');
