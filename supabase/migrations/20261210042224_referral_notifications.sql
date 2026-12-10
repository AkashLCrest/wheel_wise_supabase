-- Introduce a Friend: push notifications to the referrer (texts in
-- _shared/push.ts; data.type 'referral' opens Introduce a Friend). No names:
-- the friend is never identified.
--   referralUsed      a new member gave their KEY number (trigger on insert)
--   referralHold      both the KEY purchase and the first paid charge are
--                     confirmed: the 30-day hold started (trigger on update)
--   referralEarned    the hold ended: the month is earned (hourly pg_cron job
--                     'referral-earned', once per introduction)

alter table public.referrals add column earned_notified_at timestamptz;
comment on column public.referrals.earned_notified_at is
  'When the referrer was told the month was earned (send_referral_earned_pushes).';

-- Internal: one referral push to one member. Skips deleted accounts.
create function public.send_referral_push(p_user uuid, p_title_key text, p_body_key text)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  fn_url text;
  secret text;
begin
  if p_user is null or exists (
    select 1 from public.profiles p where p.id = p_user and p.deleted_at is not null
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
      'user_ids', jsonb_build_array(p_user),
      'title_key', p_title_key,
      'body_key', p_body_key,
      'data', jsonb_build_object('type', 'referral')
    ),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-push-secret', secret
    )
  );
end;
$$;

revoke all on function public.send_referral_push(uuid, text, text) from public, anon, authenticated;

-- Trigger function: "a friend used your number" and "the 30-day hold started".
create function public.notify_referral_change()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if new.cancelled_at is not null then
    return new;
  end if;
  if tg_op = 'INSERT' then
    perform public.send_referral_push(new.referrer_id, 'referralUsedTitle', 'referralUsedBody');
  elsif old.hold_until is null and new.hold_until is not null then
    perform public.send_referral_push(new.referrer_id, 'referralHoldTitle', 'referralHoldBody');
  end if;
  return new;
end;
$$;

revoke all on function public.notify_referral_change() from public, anon, authenticated;

-- Plain "after update": hold_until is set by the before trigger
-- referrals_set_hold, so "update of hold_until" would never fire.
create trigger referrals_notify_push
  after insert or update on public.referrals
  for each row execute function public.notify_referral_change();

-- "Your free month is earned": introductions whose hold ended, once each.
create function public.send_referral_earned_pushes()
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  due record;
begin
  for due in
    update public.referrals r
    set earned_notified_at = now()
    where r.hold_until <= now()
      and r.cancelled_at is null
      and r.earned_notified_at is null
    returning r.referrer_id
  loop
    perform public.send_referral_push(due.referrer_id, 'referralEarnedTitle', 'referralEarnedBody');
  end loop;
end;
$$;

revoke all on function public.send_referral_earned_pushes() from public, anon, authenticated;

select cron.schedule('referral-earned', '15 * * * *', 'select public.send_referral_earned_pushes()');
