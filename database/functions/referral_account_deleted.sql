-- public.referral_account_deleted()
--
-- Trigger function: the referred member deleted their account: cancel their
-- pending introduction.
-- Fired by: profiles_referral_deleted.
--
-- Created in migration: 20261208115219_referral_cancellations
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.referral_account_deleted()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.cancel_pending_referrals(new.id, 'account_deleted');
  return new;
end;
$$;

revoke all on function public.referral_account_deleted() from public, anon, authenticated;
