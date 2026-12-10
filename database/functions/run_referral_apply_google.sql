-- public.run_referral_apply_google()
--
-- Calls the edge function apply-referral-months when Google months are due.
-- Run hourly by the pg_cron job 'referral-apply-google'.
--
-- Last changed in migration: 20261210045337_referral_store_rewards
-- Reference copy (as in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.run_referral_apply_google()
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  fn_url text;
  secret text;
begin
  if not exists (select 1 from public.referral_months_due_google()) then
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
    url := fn_url || '/apply-referral-months',
    body := '{}'::jsonb,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', secret),
    timeout_milliseconds := 60000
  );
end;
$$;

revoke all on function public.run_referral_apply_google() from public, anon, authenticated;
