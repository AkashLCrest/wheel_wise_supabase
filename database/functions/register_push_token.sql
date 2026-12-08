-- public.register_push_token(p_token text, p_platform text)
--
-- RPC: saves this device's FCM token for the signed-in member. A device
-- belongs to whoever signed in on it last, so an existing row is taken over.
-- App: lib/pushNotifications.ts (after sign-in, and when FCM refreshes the token).
--
-- Created in migration: 20261130110019_push_notifications
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.register_push_token(p_token text, p_platform text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if auth.uid() is null then
    raise exception 'Not signed in';
  end if;
  insert into public.push_tokens (token, user_id, platform)
  values (p_token, auth.uid(), p_platform)
  on conflict (token) do update
    set user_id = excluded.user_id,
        platform = excluded.platform,
        updated_at = now();
end;
$function$;

revoke all on function public.register_push_token(text, text) from public, anon;
grant execute on function public.register_push_token(text, text) to authenticated;
