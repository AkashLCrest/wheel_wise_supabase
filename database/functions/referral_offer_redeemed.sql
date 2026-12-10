-- public.referral_offer_redeemed()
--
-- Trigger function: the 'referral_free_month' offer newly appears on an Apple
-- subscription -> the member's claimed month is marked applied.
-- Fired by: trigger store_subscriptions_referral_offer.
--
-- Last changed in migration: 20261210045337_referral_store_rewards
-- Reference copy (as in the migration). Do not apply this file;
-- change functions with a new migration.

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
