-- public.cancel_pending_referrals(p_referred uuid, p_reason text)
--
-- Internal: cancels the member's introduction while it is still pending
-- (hold not ended) and not redeemed. Used by the refund and account-deletion
-- triggers.
--
-- Created in migration: 20261208115219_referral_cancellations
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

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

-- Only the database runs this (no one may call it through the API).
revoke all on function public.cancel_pending_referrals(uuid, text) from public, anon, authenticated;
