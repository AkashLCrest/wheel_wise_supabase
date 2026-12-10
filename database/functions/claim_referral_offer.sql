-- public.claim_referral_offer(p_user uuid)
--
-- Service role (referral-offer): claims one earned month for Apple's
-- promotional offer; answers ok (product_id, transaction_id) |
-- nothing_to_claim | no_subscription | offer_pending.
--
-- Last changed in migration: 20261210045337_referral_store_rewards
-- Reference copy (as in the migration). Do not apply this file;
-- change functions with a new migration.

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
