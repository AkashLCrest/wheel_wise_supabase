// send-notification: sends a push notification to chosen members. Server use
// only (other edge functions, database triggers, the team), for notifications
// other than chat.
//
//   POST .../functions/v1/send-notification
//   header x-push-secret: <PUSH_WEBHOOK_SECRET>
//   {
//     "user_ids": ["<uuid>", ...],          // up to 500
//     // either translated texts (keys in the `push` section of the catalogs,
//     // translated per member; {{name}} values from "params"):
//     "title_key": "membershipRenewedTitle",
//     "body_key": "membershipRenewedBody",
//     "params": { "plan": "Monthly" },
//     // or the same literal text for everyone:
//     "title": "...", "body": "...",
//     "data": { "type": "membership" }     // optional, strings only; the app
//                                           // reads data.type when tapped
//   }
//
// Replies { ok, sent, failed, removed } (devices reached / errors / dead
// tokens deleted).
//
// verify_jwt is off; the shared secret protects it instead.
import { hasPushSecret, sendPush } from '../_shared/push.ts';
import { isUuid, json } from '../_shared/util.ts';

const MAX_USERS = 500;

function isStringRecord(value: unknown): value is Record<string, string> {
  return (
    typeof value === 'object' &&
    value !== null &&
    !Array.isArray(value) &&
    Object.values(value).every(v => typeof v === 'string')
  );
}

Deno.serve(async req => {
  if (req.method !== 'POST') {
    return json({ error: 'method_not_allowed' }, 405);
  }
  if (!hasPushSecret(req)) {
    return json({ error: 'unauthorized' }, 401);
  }

  // deno-lint-ignore no-explicit-any
  let input: any;
  try {
    input = await req.json();
  } catch {
    return json({ error: 'invalid_body' }, 400);
  }
  const userIds = input?.user_ids;
  const params = input?.params ?? {};
  const data = input?.data ?? {};
  const hasKeys = typeof input?.title_key === 'string' && typeof input?.body_key === 'string';
  const hasText = typeof input?.title === 'string' && typeof input?.body === 'string';
  if (
    !Array.isArray(userIds) ||
    userIds.length === 0 ||
    userIds.length > MAX_USERS ||
    !userIds.every(isUuid) ||
    !(hasKeys || hasText) ||
    !isStringRecord(params) ||
    !isStringRecord(data)
  ) {
    return json({ error: 'invalid_body' }, 400);
  }

  try {
    const result = await sendPush([...new Set(userIds as string[])], texts => ({
      title: hasKeys ? texts(input.title_key, params) : input.title,
      body: hasKeys ? texts(input.body_key, params) : input.body,
      data,
      threadId: data.type,
    }));
    return json({ ok: true, ...result });
  } catch (error) {
    console.error('send-notification failed', error);
    return json({ error: 'server_error' }, 500);
  }
});
