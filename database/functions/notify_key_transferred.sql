-- public.notify_key_transferred()
--
-- Trigger function: push notification to the previous holder when their KEY
-- is claimed with a transfer code (keyTransferredTitle / Body, data.type 'key').
-- Fired by: trigger key_events_notify_transfer (key_events, after insert, kind 'transferred').
--
-- Created in migration: 20261207102125_key_transfer_notification
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.notify_key_transferred()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  fn_url text;
  secret text;
begin
  if new.kind <> 'transferred' or new.from_user is null then
    return new;
  end if;
  if exists (
    select 1 from public.profiles p
    where p.id = new.from_user and p.deleted_at is not null
  ) then
    return new;
  end if;

  select decrypted_secret into fn_url
  from vault.decrypted_secrets where name = 'push_function_url';
  select decrypted_secret into secret
  from vault.decrypted_secrets where name = 'push_webhook_secret';
  if fn_url is null or secret is null then
    return new;
  end if;

  perform net.http_post(
    url := fn_url || '/send-notification',
    body := jsonb_build_object(
      'user_ids', jsonb_build_array(new.from_user),
      'title_key', 'keyTransferredTitle',
      'body_key', 'keyTransferredBody',
      'params', jsonb_build_object('number', new.key_number),
      'data', jsonb_build_object('type', 'key')
    ),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-push-secret', secret
    )
  );
  return new;
end;
$function$
