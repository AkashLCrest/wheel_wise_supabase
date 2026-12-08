-- public.notify_new_message()
--
-- Trigger function: calls the chat-notify edge function for the new message
-- (pg_net, asynchronous: sending a message never waits for it). Reads the
-- edge function base URL and shared secret from Vault ('push_function_url',
-- 'push_webhook_secret'); does nothing if either is missing.
-- Fired by: trigger messages_notify_push (messages, after insert).
--
-- Created in migration: 20261130110019_push_notifications
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.notify_new_message()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  fn_url text;
  secret text;
begin
  select decrypted_secret into fn_url
  from vault.decrypted_secrets where name = 'push_function_url';
  select decrypted_secret into secret
  from vault.decrypted_secrets where name = 'push_webhook_secret';
  if fn_url is null or secret is null then
    return new;
  end if;
  perform net.http_post(
    url := fn_url || '/chat-notify',
    body := jsonb_build_object('message_id', new.id),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-push-secret', secret
    )
  );
  return new;
end;
$function$;

revoke all on function public.notify_new_message() from public, anon, authenticated;
