-- DUMMY membership data, for seeing how App Store subscriptions are stored and
-- shown in the app WITHOUT a real purchase (e.g. while the Paid Apps Agreement
-- is not Active, or on a simulator with the local .storekit file).
--
-- Every row it writes is marked as dummy:
--   store_subscriptions.store_subscription_id = 'DUMMY-2000000000000001'
--   store_events.payload ->> 'dummy' = 'true'
-- so the clean-up step at the bottom removes exactly these rows.
--
-- The rows have the same shape as the ones the edge functions write
-- (verify-purchase, apple-notifications). Run ONE step at a time in the SQL
-- editor, then pull to refresh / reopen the Membership screen in the app.
--
-- Test account: change the email below to use another one.

-- ---------------------------------------------------------------------------
-- Step 1. SUBSCRIBED (INITIAL_BUY): Monthly, active, renews automatically.
--   App: "You're a member", "Renews on <date>".
-- ---------------------------------------------------------------------------
with u as (select id from auth.users where email = 'test@yopmail.com')
insert into public.store_subscriptions
  (user_id, platform, store_subscription_id, product_id, plan_id, status,
   expires_at, auto_renew, environment, store_data)
select u.id, 'apple', 'DUMMY-2000000000000001', 'com.wheelwise.membership.monthly',
       'monthly', 'active', now() + interval '1 month', true, 'sandbox',
       jsonb_build_object(
         'dummy', true,
         'transaction', jsonb_build_object(
           'originalTransactionId', 'DUMMY-2000000000000001',
           'transactionId', 'DUMMY-2000000000000001',
           'productId', 'com.wheelwise.membership.monthly',
           'bundleId', 'com.crest.wheelwise.demo',
           'appAccountToken', u.id,
           'environment', 'Sandbox',
           'purchaseDate', (extract(epoch from now()) * 1000)::bigint,
           'expiresDate', (extract(epoch from now() + interval '1 month') * 1000)::bigint),
         'renewalInfo', jsonb_build_object('autoRenewStatus', 1,
           'autoRenewProductId', 'com.wheelwise.membership.monthly'))
from u
on conflict (platform, store_subscription_id) do update
  set status = excluded.status, expires_at = excluded.expires_at,
      auto_renew = excluded.auto_renew, product_id = excluded.product_id,
      plan_id = excluded.plan_id, store_data = excluded.store_data;

insert into public.store_events (platform, notification_type, subtype, store_subscription_id, outcome, payload)
values ('apple', 'SUBSCRIBED', 'INITIAL_BUY', 'DUMMY-2000000000000001', 'saved:active',
        jsonb_build_object('dummy', true, 'notification', jsonb_build_object(
          'notificationType', 'SUBSCRIBED', 'subtype', 'INITIAL_BUY', 'version', '2.0',
          'data', jsonb_build_object('bundleId', 'com.crest.wheelwise.demo', 'environment', 'Sandbox'))));

-- ---------------------------------------------------------------------------
-- Step 2. DID_RENEW: the next month was paid; expiry moves one month on.
--   App: same, with the later renewal date.
-- ---------------------------------------------------------------------------
update public.store_subscriptions
   set expires_at = expires_at + interval '1 month', status = 'active'
 where store_subscription_id = 'DUMMY-2000000000000001';

insert into public.store_events (platform, notification_type, subtype, store_subscription_id, outcome, payload)
values ('apple', 'DID_RENEW', null, 'DUMMY-2000000000000001', 'saved:active',
        jsonb_build_object('dummy', true, 'notification', jsonb_build_object(
          'notificationType', 'DID_RENEW', 'version', '2.0',
          'data', jsonb_build_object('bundleId', 'com.crest.wheelwise.demo', 'environment', 'Sandbox'))));

-- ---------------------------------------------------------------------------
-- Step 3. DID_CHANGE_RENEWAL_PREF (UPGRADE): Monthly -> Annual.
--   App: "Your Annual membership ... is active".
-- ---------------------------------------------------------------------------
update public.store_subscriptions
   set product_id = 'com.wheelwise.membership.annual', plan_id = 'annual',
       expires_at = now() + interval '1 year'
 where store_subscription_id = 'DUMMY-2000000000000001';

insert into public.store_events (platform, notification_type, subtype, store_subscription_id, outcome, payload)
values ('apple', 'DID_CHANGE_RENEWAL_PREF', 'UPGRADE', 'DUMMY-2000000000000001', 'saved:active',
        jsonb_build_object('dummy', true, 'notification', jsonb_build_object(
          'notificationType', 'DID_CHANGE_RENEWAL_PREF', 'subtype', 'UPGRADE', 'version', '2.0',
          'data', jsonb_build_object('bundleId', 'com.crest.wheelwise.demo', 'environment', 'Sandbox'))));

-- ---------------------------------------------------------------------------
-- Step 4. DID_CHANGE_RENEWAL_STATUS (AUTO_RENEW_DISABLED): member cancelled.
--   Access continues until expires_at. App: "Ends on <date>. It won't renew."
-- ---------------------------------------------------------------------------
update public.store_subscriptions
   set auto_renew = false
 where store_subscription_id = 'DUMMY-2000000000000001';

insert into public.store_events (platform, notification_type, subtype, store_subscription_id, outcome, payload)
values ('apple', 'DID_CHANGE_RENEWAL_STATUS', 'AUTO_RENEW_DISABLED', 'DUMMY-2000000000000001', 'saved:active',
        jsonb_build_object('dummy', true, 'notification', jsonb_build_object(
          'notificationType', 'DID_CHANGE_RENEWAL_STATUS', 'subtype', 'AUTO_RENEW_DISABLED', 'version', '2.0',
          'data', jsonb_build_object('bundleId', 'com.crest.wheelwise.demo', 'environment', 'Sandbox'))));

-- ---------------------------------------------------------------------------
-- Step 5a. DID_FAIL_TO_RENEW (GRACE_PERIOD): payment problem, still has access.
--   App: the "problem with your payment" message.
-- ---------------------------------------------------------------------------
update public.store_subscriptions
   set status = 'grace_period', auto_renew = true, expires_at = now() + interval '6 days'
 where store_subscription_id = 'DUMMY-2000000000000001';

insert into public.store_events (platform, notification_type, subtype, store_subscription_id, outcome, payload)
values ('apple', 'DID_FAIL_TO_RENEW', 'GRACE_PERIOD', 'DUMMY-2000000000000001', 'saved:grace_period',
        jsonb_build_object('dummy', true, 'notification', jsonb_build_object(
          'notificationType', 'DID_FAIL_TO_RENEW', 'subtype', 'GRACE_PERIOD', 'version', '2.0',
          'data', jsonb_build_object('bundleId', 'com.crest.wheelwise.demo', 'environment', 'Sandbox'))));

-- ---------------------------------------------------------------------------
-- Step 5b. EXPIRED (VOLUNTARY): the period ended. Access is gone.
--   App: back to the plans screen.
-- ---------------------------------------------------------------------------
update public.store_subscriptions
   set status = 'expired', auto_renew = false, expires_at = now() - interval '1 minute'
 where store_subscription_id = 'DUMMY-2000000000000001';

insert into public.store_events (platform, notification_type, subtype, store_subscription_id, outcome, payload)
values ('apple', 'EXPIRED', 'VOLUNTARY', 'DUMMY-2000000000000001', 'saved:expired',
        jsonb_build_object('dummy', true, 'notification', jsonb_build_object(
          'notificationType', 'EXPIRED', 'subtype', 'VOLUNTARY', 'version', '2.0',
          'data', jsonb_build_object('bundleId', 'com.crest.wheelwise.demo', 'environment', 'Sandbox'))));

-- ---------------------------------------------------------------------------
-- Look at what is stored.
-- ---------------------------------------------------------------------------
select platform, product_id, plan_id, status, expires_at, auto_renew, environment, updated_at
  from public.store_subscriptions where store_subscription_id = 'DUMMY-2000000000000001';

select received_at, notification_type, subtype, outcome
  from public.store_events where payload ->> 'dummy' = 'true' order by id;

-- ---------------------------------------------------------------------------
-- Clean up: removes only the dummy rows.
-- ---------------------------------------------------------------------------
delete from public.store_subscriptions where store_subscription_id = 'DUMMY-2000000000000001';
delete from public.store_events where payload ->> 'dummy' = 'true';
