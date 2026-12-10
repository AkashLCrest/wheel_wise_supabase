// referral-offer: Introduce a Friend on iPhone / iPad. The member taps
// "Claim your free month"; this claims one of their earned months
// (claim_referral_offer) and signs Apple's promotional offer
// 'referral_free_month' (Free, 1 month) for their subscription. The app then
// opens Apple's purchase sheet with it; the member confirms with one tap.
// The month is marked applied when the offer shows on their subscription
// (trigger store_subscriptions_referral_offer).
//
// Called with the member's session (verify_jwt on). No body.
// Reply (200):
//   { result: 'ok', productId, offerId, jws }  open the sheet with these
//   { result: 'nothing_to_claim' }             no earned month left
//   { result: 'no_subscription' }              Apple only gives promotional
//                                              offers to current or past
//                                              subscribers
//   { result: 'offer_pending' }                a free month already waits for
//                                              the next renewal
import { REFERRAL_OFFER_ID, signPromotionalOffer } from '../_shared/apple.ts';
import { admin } from '../_shared/db.ts';
import { json } from '../_shared/util.ts';

Deno.serve(async req => {
  if (req.method !== 'POST') {
    return json({ error: 'method_not_allowed' }, 405);
  }
  const jwt = req.headers.get('Authorization')?.replace(/^Bearer\s+/i, '');
  const { data: auth } = jwt
    ? await admin.auth.getUser(jwt)
    : { data: { user: null } };
  const userId = auth?.user?.id;
  if (!userId) {
    return json({ error: 'unauthorized' }, 401);
  }

  try {
    const { data, error } = await admin.rpc('claim_referral_offer', {
      p_user: userId,
    });
    if (error) {
      throw error;
    }
    if (data?.result !== 'ok') {
      return json({ result: data?.result ?? 'nothing_to_claim' });
    }
    const jws = await signPromotionalOffer(
      data.product_id,
      REFERRAL_OFFER_ID,
      data.transaction_id ?? null,
    );
    return json({
      result: 'ok',
      productId: data.product_id,
      offerId: REFERRAL_OFFER_ID,
      jws,
    });
  } catch (error) {
    console.error('referral-offer failed', error);
    return json({ error: 'server_error' }, 500);
  }
});
