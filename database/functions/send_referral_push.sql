-- public.send_referral_push(p_user uuid, p_title_key text, p_body_key text)
--
-- Internal: a referral push notification to one member through
-- send-notification (texts in _shared/push.ts; data.type 'referral' opens
-- Introduce a Friend). Skips deleted accounts.
--
-- Created in migration: 20261210042224_referral_notifications
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.send_referral_push(p_user uuid, p_title_key text, p_body_key text)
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
      'data', jsonb_build_object('type', 'referral')
    ),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-push-secret', secret
    )
  );
end;
$$;

revoke all on function public.send_referral_push(uuid, text, text) from public, anon, authenticated;
