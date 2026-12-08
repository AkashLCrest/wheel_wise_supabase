-- public.send_key_push(p_user uuid, p_title_key text, p_body_key text, p_number text)
--
-- Internal: a KEY push notification to one member through send-notification
-- (texts in _shared/push.ts; data.type 'key' opens My KEY). Skips deleted
-- accounts.
--
-- Created in migration: 20261208104309_key_transfer_requests
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.send_key_push(
  p_user uuid, p_title_key text, p_body_key text, p_number text
)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  fn_url text;
  secret text;
begin
  if p_user is null or exists (
    select 1 from public.profiles p where p.id = p_user and p.deleted_at is not null
  ) then
    return;
  end if;
  select decrypted_secret into fn_url
  from vault.decrypted_secrets where name = 'push_function_url';
  select decrypted_secret into secret
  from vault.decrypted_secrets where name = 'push_webhook_secret';
  if fn_url is null or secret is null then
    return;
  end if;
  perform net.http_post(
    url := fn_url || '/send-notification',
    body := jsonb_build_object(
      'user_ids', jsonb_build_array(p_user),
      'title_key', p_title_key,
      'body_key', p_body_key,
      'params', jsonb_build_object('number', p_number),
      'data', jsonb_build_object('type', 'key')
    ),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-push-secret', secret
    )
  );
end;
$$;

revoke all on function public.send_key_push(uuid, text, text, text) from public, anon, authenticated;
