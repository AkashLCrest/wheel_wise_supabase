-- public.notify_referral_change()
--
-- Trigger function: push to the referrer when a friend used their KEY number
-- (insert) and when the 30-day hold started (hold_until set).
-- Fired by: trigger referrals_notify_push (referrals, after insert or update).
--
-- Created in migration: 20261210042224_referral_notifications
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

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
