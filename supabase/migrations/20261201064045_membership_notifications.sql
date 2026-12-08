-- Membership push notifications (renewal / expiry).
--
-- Sent through the send-notification edge function (texts translated per
-- member, data.type = 'membership' so a tap opens the Membership screen):
--
-- * renewed          the store renewed the subscription (expires_at moved on
--                    while it was active or recovering from a payment problem)
-- * payment problem  a renewal payment failed (active → grace_period /
--                    billing_retry / on_hold)
-- * ending soon      auto-renew is off and the paid period ends within 3 days
--                    (hourly pg_cron job; once per paid period, remembered in
--                    store_subscriptions.expiry_reminder_for)
-- * expired          the subscription ended (it had been active or in a
--                    payment problem)
--
-- Not sent: a new purchase or buying again (the member is in the app),
-- refunds, Google plan changes ('replaced'), deleted accounts, and "ending
-- soon" / "expired" while another of the member's subscriptions keeps access
-- for longer.
--
-- Uses the same Vault secrets as the chat notifications ('push_function_url',
-- 'push_webhook_secret'); nothing is sent if either is missing.

create extension if not exists pg_cron with schema pg_catalog;

alter table public.store_subscriptions
  add column expiry_reminder_for timestamptz;

comment on column public.store_subscriptions.expiry_reminder_for is
  'expires_at the "membership ending soon" notification was sent for (one reminder per paid period).';

-- Sends one membership notification to a member through send-notification
-- (pg_net, asynchronous). Skips deleted accounts and members who keep access
-- after `p_until` through another subscription (pass null to never skip).
create function public.send_membership_push(
  p_user_id uuid,
  p_subscription_id uuid,
  p_until timestamptz,
  p_key text
)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  fn_url text;
  secret text;
begin
  if exists (
    select 1 from public.profiles p
    where p.id = p_user_id and p.deleted_at is not null
  ) then
    return;
  end if;
  if p_until is not null and exists (
    select 1 from public.store_subscriptions s
    where s.user_id = p_user_id
      and s.id <> p_subscription_id
      and s.status in ('active', 'grace_period')
      and s.expires_at > greatest(p_until, now())
  ) then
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
    url := fn_url || '/send-notification',
    body := jsonb_build_object(
      'user_ids', jsonb_build_array(p_user_id),
      'title_key', p_key || 'Title',
      'body_key', p_key || 'Body',
      'data', jsonb_build_object('type', 'membership')
    ),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-push-secret', secret
    )
  );
end;
$$;
revoke all on function public.send_membership_push(uuid, uuid, timestamptz, text)
  from public, anon, authenticated;

-- Trigger: store notifications change status / expires_at; tell the member.
create function public.notify_membership_change()
returns trigger
language plpgsql security definer set search_path = ''
as $$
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
$$;
revoke all on function public.notify_membership_change() from public, anon, authenticated;

create trigger store_subscriptions_notify_push
  after update on public.store_subscriptions
  for each row
  when (old.status is distinct from new.status
        or old.expires_at is distinct from new.expires_at)
  execute function public.notify_membership_change();

-- Hourly: "ending soon" for subscriptions that won't renew and end within 3
-- days. Each paid period gets one reminder (turning auto-renew off again
-- later in the same period doesn't repeat it).
create function public.send_membership_reminders()
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  due record;
begin
  for due in
    update public.store_subscriptions s
    set expiry_reminder_for = s.expires_at
    where s.status = 'active'
      and not s.auto_renew
      and s.expires_at > now()
      and s.expires_at <= now() + interval '3 days'
      and s.expiry_reminder_for is distinct from s.expires_at
    returning s.id, s.user_id, s.expires_at
  loop
    perform public.send_membership_push(due.user_id, due.id, due.expires_at, 'membershipEndingSoon');
  end loop;
end;
$$;
revoke all on function public.send_membership_reminders() from public, anon, authenticated;

select cron.schedule(
  'membership-reminders',
  '0 * * * *',
  'select public.send_membership_reminders()'
);
