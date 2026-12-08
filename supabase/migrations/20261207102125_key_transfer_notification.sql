-- Item 22: tell the previous holder when their KEY is transferred.
--
-- When a new holder claims a KEY with the transfer code (register_key logs a
-- 'transferred' key_event), the previous holder gets a push notification
-- (keyTransferredTitle / keyTransferredBody in _shared/push.ts) through the
-- send-notification edge function. Tapping it opens My KEY.
--
-- Same Vault secrets as the chat and membership notifications. If either is
-- missing, nothing is sent and the transfer still completes.

create or replace function public.notify_key_transferred()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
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
$$;

revoke all on function public.notify_key_transferred() from public, anon, authenticated;

create trigger key_events_notify_transfer
after insert on public.key_events
for each row
when (new.kind = 'transferred')
execute function public.notify_key_transferred();
