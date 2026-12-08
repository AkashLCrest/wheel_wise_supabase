-- public.unregister_push_token(p_token text)
--
-- RPC: removes this device's FCM token (only if it is the signed-in member's).
-- App: lib/pushNotifications.ts (before sign out / account deletion).
--
-- Created in migration: 20261130110019_push_notifications
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.unregister_push_token(p_token text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  delete from public.push_tokens
  where token = p_token and user_id = (select auth.uid());
$function$;

revoke all on function public.unregister_push_token(text) from public, anon;
grant execute on function public.unregister_push_token(text) to authenticated;
