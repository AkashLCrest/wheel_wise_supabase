// apply-referral-months: Introduce a Friend on Android. Adds each earned
// complimentary month to the referrer's active Google Play subscription by
// deferring its next billing date one calendar month
// (purchases.subscriptionsv2.defer), then marks the month applied
// (referral_mark_applied, which sends the "free month added" push).
//
// Called hourly by the pg_cron job 'referral-apply-google'
// (run_referral_apply_google, only when there is something to apply).
//   POST .../functions/v1/apply-referral-months
//   header x-push-secret: <PUSH_WEBHOOK_SECRET>
// Replies { applied, failed }.
//
// verify_jwt is off; the shared secret protects it instead. Members whose
// active subscription is on Apple claim their months in the app instead
// (referral-offer); members with no active subscription keep them
// outstanding until they subscribe.
import { admin, saveFromNotification } from '../_shared/db.ts';
import {
  deferGoogleSubscriptionOneMonth,
  fetchGoogleSubscription,
} from '../_shared/google.ts';
import { hasPushSecret } from '../_shared/push.ts';
import { json } from '../_shared/util.ts';

type Due = { referral_id: string; user_id: string; purchase_token: string };

Deno.serve(async req => {
  if (req.method !== 'POST') {
    return json({ error: 'method_not_allowed' }, 405);
  }
  if (!hasPushSecret(req)) {
    return json({ error: 'unauthorized' }, 401);
  }

  const { data, error } = await admin.rpc('referral_months_due_google');
  if (error) {
    console.error('referral_months_due_google failed', error);
    return json({ error: 'server_error' }, 500);
  }

  let applied = 0;
  let failed = 0;
  // One at a time: each deferral re-reads the subscription (fresh etag).
  for (const due of (data ?? []) as Due[]) {
    try {
      const newExpiry = await deferGoogleSubscriptionOneMonth(due.purchase_token);
      // Mark first, so the saved row's later expiry isn't announced as a renewal.
      const { error: markError } = await admin.rpc('referral_mark_applied', {
        p_referral: due.referral_id,
        p_platform: 'google',
        p_ref: `defer:${newExpiry}`,
      });
      if (markError) {
        // The month WAS added in Google Play: log loudly for support.
        console.error(
          `Deferred ${due.purchase_token} to ${newExpiry} but couldn't mark referral ${due.referral_id}`,
          markError,
        );
        failed++;
        continue;
      }
      applied++;
      // Save the new expiry now (the deferral notification from Google does too).
      try {
        await saveFromNotification(await fetchGoogleSubscription(due.purchase_token));
      } catch (saveError) {
        console.error('Saving the deferred subscription failed', saveError);
      }
    } catch (deferError) {
      console.error(`Deferral failed for referral ${due.referral_id}`, deferError);
      failed++;
    }
  }
  return json({ applied, failed });
});
