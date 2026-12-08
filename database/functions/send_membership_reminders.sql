-- public.send_membership_reminders()
--
-- "Membership ending soon": subscriptions with auto-renew off that end within
-- 3 days, once per paid period (store_subscriptions.expiry_reminder_for).
-- Run hourly by the pg_cron job 'membership-reminders'.
--
-- Created in migration: 20261201064045_membership_notifications
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.send_membership_reminders()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  due record;
begin
  for due in
    update public.store_subscriptions s
    set expiry_reminder_for = s.expires_at
    where s.status = 'active'
      and not s.auto_renew
      and s.expires_at > now()
      and s.expires_at <= now() + interval '3 days'
      and s.expiry_reminder_for is distinct from s.expires_at
    returning s.id, s.user_id, s.expires_at
  loop
    perform public.send_membership_push(due.user_id, due.id, due.expires_at, 'membershipEndingSoon');
  end loop;
end;
$function$
