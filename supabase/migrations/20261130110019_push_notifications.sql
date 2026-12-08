-- Push notifications (Firebase Cloud Messaging).
--
-- * push_tokens         one row per device (FCM registration token). A device
--                       belongs to whoever signed in on it last. Written only
--                       through register_push_token / unregister_push_token
--                       and by the edge functions (dead tokens are removed).
-- * profiles.chat_notifications
--                       off = no push for new chat messages (default on).
-- * notify_new_message  trigger: each new message calls the chat-notify edge
--                       function (pg_net, async: never slows down sending).
--                       Reads the function URL and shared secret from Vault
--                       ('push_function_url', 'push_webhook_secret'); does
--                       nothing if either is missing.

create extension if not exists pg_net;

create table public.push_tokens (
  token      text primary key check (char_length(token) between 1 and 4096),
  user_id    uuid not null references auth.users (id) on delete cascade,
  platform   text not null check (platform in ('ios', 'android')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index push_tokens_user_id_idx on public.push_tokens (user_id);

alter table public.push_tokens enable row level security;
-- No policies: members use the two functions below; edge functions use the service role.

comment on table public.push_tokens is
  'FCM device tokens, one row per device, owned by the member who signed in on it last. Service role only; members use register_push_token / unregister_push_token.';

-- Saves this device's token for the signed-in member (takes it over from
-- whoever used the device before).
create function public.register_push_token(p_token text, p_platform text)
returns void
language plpgsql security definer set search_path = ''
as $$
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
$$;
revoke all on function public.register_push_token(text, text) from public, anon;
grant execute on function public.register_push_token(text, text) to authenticated;

-- Removes this device's token (sign out / delete account).
create function public.unregister_push_token(p_token text)
returns void
language sql security definer set search_path = ''
as $$
  delete from public.push_tokens
  where token = p_token and user_id = (select auth.uid());
$$;
revoke all on function public.unregister_push_token(text) from public, anon;
grant execute on function public.unregister_push_token(text) to authenticated;

alter table public.profiles
  add column chat_notifications boolean not null default true;
grant update (chat_notifications) on public.profiles to authenticated;

comment on column public.profiles.chat_notifications is
  'Off = no push notification for new chat messages.';

create function public.notify_new_message()
returns trigger
language plpgsql security definer set search_path = ''
as $$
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
$$;
revoke all on function public.notify_new_message() from public, anon, authenticated;

create trigger messages_notify_push
  after insert on public.messages
  for each row execute function public.notify_new_message();
