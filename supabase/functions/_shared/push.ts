// Push notifications through Firebase Cloud Messaging (HTTP v1 API).
//
// Secrets:
//   FCM_SERVICE_ACCOUNT   key file (JSON) of the Firebase project's service
//                         account (Firebase → Project settings → Service accounts)
//   PUSH_WEBHOOK_SECRET   shared secret the database trigger (and any other
//                         server caller) sends in the x-push-secret header;
//                         the same value is in Vault as 'push_webhook_secret'
//
// Each member gets the text in their own language (profiles.language). English
// and French are built in (like the app), plus the Introduce a Friend texts in
// Spanish; other languages come from the `push` section of their
// app_languages catalog. Missing keys fall back to English.
import { createClient } from 'npm:@supabase/supabase-js@2.118.0';

import { pemToDer, requireEnv, safeEqual, signJwt } from './util.ts';

export const admin = createClient(
  requireEnv('SUPABASE_URL'),
  requireEnv('SUPABASE_SERVICE_ROLE_KEY'),
  { auth: { persistSession: false, autoRefreshToken: false } },
);

/** Built-in texts. Same keys as the `push` section of an app_languages catalog. */
const TEXTS: Record<string, Record<string, string>> = {
  en: {
    chatText: 'Sent you a message',
    chatImage: 'Sent you a photo',
    chatVideo: 'Sent you a video',
    // Membership (sent by the database: migration membership_notifications).
    membershipRenewedTitle: 'Membership renewed',
    membershipRenewedBody: 'Your WHEEL WISE™ membership has renewed. Thank you for being a member.',
    membershipPaymentProblemTitle: 'Membership payment problem',
    membershipPaymentProblemBody:
      "We couldn't renew your WHEEL WISE™ membership. Please update your payment method in the App Store or Google Play to keep your access.",
    membershipEndingSoonTitle: 'Membership ending soon',
    membershipEndingSoonBody:
      'Your WHEEL WISE™ membership ends in less than 3 days and will not renew. Tap to keep your access.',
    membershipExpiredTitle: 'Membership expired',
    membershipExpiredBody: 'Your WHEEL WISE™ membership has ended. Tap to renew and keep practising.',
    // KEY (sent by the database: migration key_transfer_notification).
    keyTransferredTitle: 'Your KEY has been transferred',
    keyTransferredBody:
      'KEY {{number}} is now registered to its new holder. Your membership and rewards stay with you.',
    // KEY transfer requests (migration key_transfer_requests).
    keyTransferRequestTitle: 'Transfer request for your KEY',
    keyTransferRequestBody:
      'Someone has asked for KEY {{number}} to be transferred to them. If it is still yours, open My KEY and tap "This is still my KEY" within 14 days.',
    keyTransferObjectedTitle: 'Transfer request declined',
    keyTransferObjectedBody: 'The holder of KEY {{number}} says it is still theirs, so it stays with them.',
    keyTransferApprovedTitle: 'KEY transferred to you',
    keyTransferApprovedBody: 'Your request was approved. KEY {{number}} is now registered to your account.',
    keyTransferRejectedTitle: 'Transfer request not approved',
    keyTransferRejectedBody: 'Your request for KEY {{number}} was not approved.',
    // Free replacement for a defective KEY (migration key_free_replacement).
    keyReplacedFreeTitle: 'Your replacement KEY is registered',
    keyReplacedFreeBody: 'KEY {{number}} is now registered to your account, free of charge. Your old KEY can no longer be used.',
    // Introduce a Friend (migration referral_notifications). The friend is never named.
    referralUsedTitle: 'A friend used your KEY number',
    referralUsedBody:
      "A new member signed up with your KEY number. You'll earn a free month once their KEY purchase and first paid membership are confirmed and 30 days have passed.",
    referralHoldTitle: 'Your free month is on its way',
    referralHoldBody:
      "Your friend's KEY purchase and first paid membership are confirmed. Your free month will be earned in 30 days.",
    referralEarnedTitle: "You've earned a free month",
    referralEarnedBodyGoogle:
      'Thank you for introducing a friend to WHEEL WISE™. Your free month will be added to your membership automatically.',
    referralEarnedBodyApple:
      'Thank you for introducing a friend to WHEEL WISE™. Open Introduce a Friend and tap "Claim your free month" to add it.',
    referralEarnedBodyNoMembership:
      'Thank you for introducing a friend to WHEEL WISE™. Your free month is saved and will be applied once you have a Premium membership.',
    referralAppliedTitle: 'Free month added',
    referralAppliedBodyGoogle:
      'A free month has been added to your membership. Your next payment has moved back by one month.',
    referralAppliedBodyApple:
      'Your free month is confirmed. It applies from your next renewal date, so that month is free.',
  },
  fr: {
    chatText: 'Vous a envoyé un message',
    chatImage: 'Vous a envoyé une photo',
    chatVideo: 'Vous a envoyé une vidéo',
    membershipRenewedTitle: 'Abonnement renouvelé',
    membershipRenewedBody: 'Votre abonnement WHEEL WISE™ a été renouvelé. Merci de votre fidélité.',
    membershipPaymentProblemTitle: "Problème de paiement de l'abonnement",
    membershipPaymentProblemBody:
      "Nous n'avons pas pu renouveler votre abonnement WHEEL WISE™. Mettez à jour votre moyen de paiement dans l'App Store ou Google Play pour garder votre accès.",
    membershipEndingSoonTitle: 'Votre abonnement se termine bientôt',
    membershipEndingSoonBody:
      'Votre abonnement WHEEL WISE™ se termine dans moins de 3 jours et ne sera pas renouvelé. Touchez pour garder votre accès.',
    membershipExpiredTitle: 'Abonnement expiré',
    membershipExpiredBody:
      'Votre abonnement WHEEL WISE™ est terminé. Touchez pour le renouveler et continuer à vous entraîner.',
    keyTransferredTitle: 'Votre KEY a été transférée',
    keyTransferredBody:
      'La KEY {{number}} est maintenant enregistrée au nom de son nouveau détenteur. Votre abonnement et vos récompenses restent les vôtres.',
    keyTransferRequestTitle: 'Demande de transfert de votre KEY',
    keyTransferRequestBody:
      'Quelqu’un a demandé que la KEY {{number}} lui soit transférée. Si elle est toujours à vous, ouvrez Ma KEY et touchez « Cette KEY est toujours à moi » dans les 14 jours.',
    keyTransferObjectedTitle: 'Demande de transfert refusée',
    keyTransferObjectedBody: 'Le détenteur de la KEY {{number}} indique qu’elle est toujours à lui : elle lui reste.',
    keyTransferApprovedTitle: 'KEY transférée à votre nom',
    keyTransferApprovedBody: 'Votre demande a été approuvée. La KEY {{number}} est maintenant enregistrée sur votre compte.',
    keyTransferRejectedTitle: 'Demande de transfert non approuvée',
    keyTransferRejectedBody: 'Votre demande pour la KEY {{number}} n’a pas été approuvée.',
    keyReplacedFreeTitle: 'Votre KEY de remplacement est enregistrée',
    keyReplacedFreeBody: 'La KEY {{number}} est maintenant enregistrée sur votre compte, gratuitement. Votre ancienne KEY ne peut plus être utilisée.',
    referralUsedTitle: 'Un ami a utilisé votre numéro de KEY',
    referralUsedBody:
      'Un nouveau membre s’est inscrit avec votre numéro de KEY. Vous gagnerez un mois offert une fois son achat de KEY et son premier abonnement payant confirmés, puis 30 jours écoulés.',
    referralHoldTitle: 'Votre mois offert arrive',
    referralHoldBody:
      'L’achat de KEY et le premier abonnement payant de votre ami sont confirmés. Votre mois offert sera acquis dans 30 jours.',
    referralEarnedTitle: 'Vous avez gagné un mois offert',
    referralEarnedBodyGoogle:
      'Merci d’avoir présenté WHEEL WISE™ à un ami. Votre mois offert sera ajouté automatiquement à votre abonnement.',
    referralEarnedBodyApple:
      'Merci d’avoir présenté WHEEL WISE™ à un ami. Ouvrez Présenter un ami et touchez « Obtenir mon mois offert » pour l’ajouter.',
    referralEarnedBodyNoMembership:
      'Merci d’avoir présenté WHEEL WISE™ à un ami. Votre mois offert est conservé et sera appliqué dès que vous aurez un abonnement Premium.',
    referralAppliedTitle: 'Mois offert ajouté',
    referralAppliedBodyGoogle:
      'Un mois offert a été ajouté à votre abonnement. Votre prochain paiement est repoussé d’un mois.',
    referralAppliedBodyApple:
      'Votre mois offert est confirmé. Il s’applique à partir de votre prochaine date de renouvellement : ce mois-là est gratuit.',
  },
  // Spanish: only the Introduce a Friend texts so far; the rest fall back to English.
  es: {
    referralUsedTitle: 'Un amigo ha usado tu número de KEY',
    referralUsedBody:
      'Un nuevo miembro se ha registrado con tu número de KEY. Ganarás un mes gratis cuando se confirmen su compra de la KEY y su primer pago de membresía, y pasen 30 días.',
    referralHoldTitle: 'Tu mes gratis está en camino',
    referralHoldBody:
      'Se han confirmado la compra de la KEY y el primer pago de membresía de tu amigo. Ganarás tu mes gratis en 30 días.',
    referralEarnedTitle: 'Has ganado un mes gratis',
    referralEarnedBodyGoogle:
      'Gracias por presentar WHEEL WISE™ a un amigo. Tu mes gratis se añadirá automáticamente a tu membresía.',
    referralEarnedBodyApple:
      'Gracias por presentar WHEEL WISE™ a un amigo. Abre Presenta a un amigo y toca «Obtener mi mes gratis» para añadirlo.',
    referralEarnedBodyNoMembership:
      'Gracias por presentar WHEEL WISE™ a un amigo. Tu mes gratis queda guardado y se aplicará cuando tengas una membresía Premium.',
    referralAppliedTitle: 'Mes gratis añadido',
    referralAppliedBodyGoogle:
      'Se ha añadido un mes gratis a tu membresía. Tu próximo pago se ha retrasado un mes.',
    referralAppliedBodyApple:
      'Tu mes gratis está confirmado. Se aplica a partir de tu próxima fecha de renovación, así que ese mes es gratis.',
  },
};

export type Texts = (key: string, params?: Record<string, string>) => string;

export type PushContent = {
  title: string;
  body: string;
  /** Extra values for the app (strings only), e.g. which chat to open. */
  data?: Record<string, string>;
  /** Groups notifications: one chat = one thread / replaces the older one. */
  threadId?: string;
};

/** The x-push-secret header matches PUSH_WEBHOOK_SECRET. */
export function hasPushSecret(req: Request): boolean {
  return safeEqual(
    req.headers.get('x-push-secret') ?? '',
    requireEnv('PUSH_WEBHOOK_SECRET'),
  );
}

let cachedToken: { value: string; expiresAt: number } | null = null;
let projectId = '';

async function accessToken(): Promise<string> {
  if (cachedToken && cachedToken.expiresAt > Date.now() + 60_000) {
    return cachedToken.value;
  }
  const account = JSON.parse(requireEnv('FCM_SERVICE_ACCOUNT'));
  projectId = account.project_id;
  const tokenUri: string =
    account.token_uri ?? 'https://oauth2.googleapis.com/token';
  const key = await crypto.subtle.importKey(
    'pkcs8',
    pemToDer(account.private_key),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const now = Math.floor(Date.now() / 1000);
  const assertion = await signJwt(
    { alg: 'RS256', typ: 'JWT' },
    {
      iss: account.client_email,
      scope: 'https://www.googleapis.com/auth/firebase.messaging',
      aud: tokenUri,
      iat: now,
      exp: now + 3600,
    },
    key,
    { name: 'RSASSA-PKCS1-v1_5' },
  );
  const res = await fetch(tokenUri, {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion,
    }),
  });
  if (!res.ok) {
    throw new Error(`Firebase OAuth ${res.status}: ${await res.text()}`);
  }
  const body = await res.json();
  cachedToken = {
    value: body.access_token,
    expiresAt: Date.now() + body.expires_in * 1000,
  };
  return cachedToken.value;
}

/** Texts for one language: built-in, then the app_languages catalog, then English. */
function textsFor(
  language: string,
  catalogs: Map<string, Record<string, string>>,
): Texts {
  const base = language.split('-')[0];
  const merged = {
    ...TEXTS.en,
    ...TEXTS[base],
    ...catalogs.get(base),
    ...TEXTS[language],
    ...catalogs.get(language),
  };
  return (key, params = {}) =>
    (merged[key] ?? key).replace(/\{\{(\w+)\}\}/g, (_, name) => params[name] ?? '');
}

/** Each member's language, and the `push` texts of any downloadable languages they use. */
async function loadLanguages(userIds: string[]) {
  const { data: profiles, error } = await admin
    .from('profiles')
    .select('id, language')
    .in('id', userIds);
  if (error) {
    throw error;
  }
  const languageOf = new Map<string, string>(
    (profiles ?? []).map(p => [p.id, p.language || 'en']),
  );
  const codes = [...new Set([...languageOf.values()].flatMap(l => [l, l.split('-')[0]]))];
  const { data: rows } = await admin
    .from('app_languages')
    .select('code, catalog')
    .eq('enabled', true)
    .in('code', codes);
  const catalogs = new Map<string, Record<string, string>>(
    (rows ?? []).map(r => [r.code, r.catalog?.push ?? {}]),
  );
  return (userId: string) => textsFor(languageOf.get(userId) ?? 'en', catalogs);
}

type SendResult = 'sent' | 'dead' | 'failed';

async function sendToToken(token: string, content: PushContent): Promise<SendResult> {
  const auth = await accessToken();
  const res = await fetch(
    `https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`,
    {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${auth}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        message: {
          token,
          notification: { title: content.title, body: content.body },
          data: content.data ?? {},
          android: {
            priority: 'high',
            notification: { tag: content.threadId, sound: 'default' },
          },
          apns: {
            payload: {
              aps: { sound: 'default', 'thread-id': content.threadId },
            },
          },
        },
      }),
    },
  );
  if (res.ok) {
    return 'sent';
  }
  const text = await res.text();
  // The app was uninstalled / the token expired, or it belongs to another
  // Firebase project: the token will never work again.
  if (
    res.status === 404 ||
    text.includes('UNREGISTERED') ||
    text.includes('SENDER_ID_MISMATCH')
  ) {
    return 'dead';
  }
  console.error(`FCM ${res.status}: ${text}`);
  return 'failed';
}

/**
 * Sends a notification to every device of the given members. `build` makes
 * the content for one member, with texts in that member's language. Dead
 * tokens are deleted. Returns how many devices it reached.
 */
export async function sendPush(
  userIds: string[],
  build: (texts: Texts, userId: string) => PushContent,
): Promise<{ sent: number; failed: number; removed: number }> {
  const result = { sent: 0, failed: 0, removed: 0 };
  if (userIds.length === 0) {
    return result;
  }
  const { data: tokens, error } = await admin
    .from('push_tokens')
    .select('token, user_id')
    .in('user_id', userIds);
  if (error) {
    throw error;
  }
  if (!tokens?.length) {
    return result;
  }

  const textsOf = await loadLanguages([...new Set(tokens.map(t => t.user_id))]);
  const outcomes = await Promise.all(
    tokens.map(async t => {
      const outcome = await sendToToken(t.token, build(textsOf(t.user_id), t.user_id));
      return { token: t.token, outcome };
    }),
  );

  const dead = outcomes.filter(o => o.outcome === 'dead').map(o => o.token);
  if (dead.length) {
    await admin.from('push_tokens').delete().in('token', dead);
  }
  for (const o of outcomes) {
    if (o.outcome === 'sent') result.sent++;
    else if (o.outcome === 'dead') result.removed++;
    else result.failed++;
  }
  return result;
}
