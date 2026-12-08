-- public.send_membership_push(p_user_id, p_subscription_id, p_until, p_key)
--
-- Sends one membership push (membership<Key>Title / Body) to a member through
-- the send-notification edge function (pg_net, async). Skips deleted accounts
-- and members who keep access after p_until through another subscription.
-- Called by: notify_membership_change(), send_membership_reminders().
--
-- Created in migration: 20261201064045_membership_notifications
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.send_membership_push(p_user_id uuid, p_subscription_id uuid, p_until timestamp with time zone, p_key text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  fn_url text;
  secret text;
begin
  if exists (
    select 1 from public.profiles p
    where p.id = p_user_id and p.deleted_at is not null
  ) then
    return;
  end if;
  if p_until is not null and exists (
    select 1 from public.store_subscriptions s
    where s.user_id = p_user_id
      and s.id <> p_subscription_id
      and s.status in ('active', 'grace_period')
      and s.expires_at > greatest(p_until, now())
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
      'user_ids', jsonb_build_array(p_user_id),
      'title_key', p_key || 'Title',
      'body_key', p_key || 'Body',
      'data', jsonb_build_object('type', 'membership')
    ),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-push-secret', secret
    )
  );
end;
$function$
