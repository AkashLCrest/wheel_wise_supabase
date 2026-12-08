// chat-notify: push notification for a new chat message.
//
//   POST .../functions/v1/chat-notify   { "message_id": "<uuid>" }
//   header x-push-secret: <PUSH_WEBHOOK_SECRET>
//
// Called by the messages_notify_push trigger (pg_net) for every new message.
// Notifies the other members of the chat, unless they deleted their account
// or turned chat notifications off (profiles.chat_notifications).
//
// For privacy the notification shows only the sender's name and the kind of
// message ("Sent you a message / photo / video"), never the text itself.
// The app opens that chat when the notification is tapped (data.type = chat).
//
// verify_jwt is off (the database calls it, not a member); the shared secret
// protects it instead.
import { admin, hasPushSecret, sendPush } from '../_shared/push.ts';
import { isUuid, json } from '../_shared/util.ts';

const BODY_KEY: Record<string, string> = {
  text: 'chatText',
  image: 'chatImage',
  video: 'chatVideo',
};

Deno.serve(async req => {
  if (req.method !== 'POST') {
    return json({ error: 'method_not_allowed' }, 405);
  }
  if (!hasPushSecret(req)) {
    return json({ error: 'unauthorized' }, 401);
  }
  let messageId: unknown;
  try {
    messageId = (await req.json()).message_id;
  } catch {
    // handled below
  }
  if (!isUuid(messageId)) {
    return json({ error: 'invalid_body' }, 400);
  }

  try {
    const { data: message, error } = await admin
      .from('messages')
      .select('conversation_id, sender_id, kind, deleted_at')
      .eq('id', messageId)
      .maybeSingle();
    if (error) {
      throw error;
    }
    if (!message || message.deleted_at) {
      return json({ ok: true, skipped: 'no_message' });
    }

    const [{ data: sender, error: senderError }, { data: members, error: membersError }] =
      await Promise.all([
        admin
          .from('profiles')
          .select('full_name, membership_id')
          .eq('id', message.sender_id)
          .maybeSingle(),
        admin
          .from('conversation_members')
          .select('user_id, profiles!inner(deleted_at, chat_notifications)')
          .eq('conversation_id', message.conversation_id)
          .neq('user_id', message.sender_id)
          .is('profiles.deleted_at', null)
          .eq('profiles.chat_notifications', true),
      ]);
    if (senderError || membersError) {
      throw senderError ?? membersError;
    }

    const recipients = (members ?? []).map(m => m.user_id);
    const result = await sendPush(recipients, texts => ({
      title: sender?.full_name ?? '',
      body: texts(BODY_KEY[message.kind] ?? 'chatText'),
      threadId: message.conversation_id,
      data: {
        type: 'chat',
        conversation_id: message.conversation_id,
        sender_id: message.sender_id,
        sender_name: sender?.full_name ?? '',
        sender_membership_id: sender?.membership_id ?? '',
      },
    }));
    return json({ ok: true, ...result });
  } catch (error) {
    console.error('chat-notify failed', error);
    return json({ error: 'server_error' }, 500);
  }
});
