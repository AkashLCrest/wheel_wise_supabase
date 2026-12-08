// deno-lint-ignore-file no-explicit-any -- request JSON from the dashboard
// admin-users: administrator accounts, managed by an owner from the admin
// dashboard (WheelUI_Web /admin → Admin users). This is the only way to create
// an administrator account (the first owner was created directly in Supabase).
//
// Called with the owner's session (verify_jwt on), from the browser (CORS).
//
// Add an administrator:
//   { action: 'add', email, role: 'owner' | 'support', fullName?, password? }
//   → { result: 'created' | 'granted' }
//   created  no account had this email: one is made with the password the owner
//            chose (hidden from the members' list, messages off). The owner gives
//            the new administrator their email and password.
//   granted  an existing account (e.g. a member) gets the role and keeps its
//            own password (password is ignored).
// Set another administrator's password (no email reset for administrators):
//   { action: 'set_password', userId, password } → { result: 'updated' }
//
// Errors: 401 unauthorized · 403 not_owner · 400 invalid_email / invalid_role /
//         weak_password / invalid_body · 404 not_admin · 409 already_admin · 500 failed
// Role changes and removals are database functions (set_admin_role, remove_admin).
import { admin } from '../_shared/db.ts';
import { isUuid } from '../_shared/util.ts';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function reply(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, 'Content-Type': 'application/json' },
  });
}

const EMAIL = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const MIN_PASSWORD_LENGTH = 8;

function validPassword(value: unknown): value is string {
  return (
    typeof value === 'string' &&
    value.length >= MIN_PASSWORD_LENGTH &&
    value.length <= 72
  );
}

async function audit(adminId: string, action: string, targetId: string, details: object) {
  await admin.from('admin_audit_log').insert({
    admin_id: adminId,
    action,
    target_id: targetId,
    details,
  });
}

Deno.serve(async req => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: CORS });
  }
  if (req.method !== 'POST') {
    return reply({ error: 'method_not_allowed' }, 405);
  }

  const jwt = req.headers.get('Authorization')?.replace(/^Bearer\s+/i, '');
  const { data: auth } = jwt
    ? await admin.auth.getUser(jwt)
    : { data: { user: null } };
  const callerId = auth?.user?.id;
  if (!callerId) {
    return reply({ error: 'unauthorized' }, 401);
  }

  const { data: caller } = await admin
    .from('admin_users')
    .select('role')
    .eq('user_id', callerId)
    .maybeSingle();
  if (caller?.role !== 'owner') {
    return reply({ error: 'not_owner' }, 403);
  }

  let body: any;
  try {
    body = await req.json();
  } catch {
    return reply({ error: 'invalid_body' }, 400);
  }

  try {
    if (body?.action === 'set_password') {
      return await setPassword(callerId, body);
    }
    if (body?.action === 'add' || body?.action === undefined) {
      return await addAdmin(callerId, body);
    }
    return reply({ error: 'invalid_body' }, 400);
  } catch (error) {
    console.error('admin-users failed', (error as Error)?.message ?? error);
    return reply({ error: 'failed' }, 500);
  }
});

async function addAdmin(callerId: string, body: any): Promise<Response> {
  const email = typeof body?.email === 'string' ? body.email.trim().toLowerCase() : '';
  const role = body?.role;
  const fullName =
    typeof body?.fullName === 'string' ? body.fullName.trim().slice(0, 100) : '';
  if (!EMAIL.test(email) || email.length > 254) {
    return reply({ error: 'invalid_email' }, 400);
  }
  if (role !== 'owner' && role !== 'support') {
    return reply({ error: 'invalid_role' }, 400);
  }

  const { data: existingId, error: findError } = await admin.rpc(
    'find_user_id_by_email',
    { lookup: email },
  );
  if (findError) throw findError;

  let userId = existingId as string | null;
  const created = !userId;
  if (!userId) {
    if (!validPassword(body?.password)) {
      return reply({ error: 'weak_password' }, 400);
    }
    const { data, error } = await admin.auth.admin.createUser({
      email,
      password: body.password,
      email_confirm: true,
      user_metadata: { full_name: fullName },
    });
    if (error || !data.user) throw error ?? new Error('createUser failed');
    userId = data.user.id;
    // An admin-only account isn't a member: keep it out of members' chat.
    const { error: profileError } = await admin
      .from('profiles')
      .update({ show_in_member_list: false, allow_messages: false })
      .eq('id', userId);
    if (profileError) throw profileError;
  } else {
    const { data: already } = await admin
      .from('admin_users')
      .select('role')
      .eq('user_id', userId)
      .maybeSingle();
    if (already) {
      return reply({ error: 'already_admin', role: already.role }, 409);
    }
  }

  const { error: insertError } = await admin
    .from('admin_users')
    .insert({ user_id: userId, role, created_by: callerId });
  if (insertError) throw insertError;

  await audit(callerId, 'admin_added', userId, { role, new_account: created });
  return reply({ result: created ? 'created' : 'granted' });
}

async function setPassword(callerId: string, body: any): Promise<Response> {
  const userId = body?.userId;
  if (!isUuid(userId)) {
    return reply({ error: 'invalid_body' }, 400);
  }
  if (!validPassword(body?.password)) {
    return reply({ error: 'weak_password' }, 400);
  }
  // Only administrator accounts: an owner can't take over a member's account.
  const { data: target } = await admin
    .from('admin_users')
    .select('role')
    .eq('user_id', userId)
    .maybeSingle();
  if (!target) {
    return reply({ error: 'not_admin' }, 404);
  }
  const { error } = await admin.auth.admin.updateUserById(userId, {
    password: body.password,
  });
  if (error) throw error;
  await audit(callerId, 'admin_password_set', userId, {});
  return reply({ result: 'updated' });
}
