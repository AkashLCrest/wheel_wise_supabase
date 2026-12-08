-- public.reactivate_due_keys()
--
-- Reactivates every KEY deactivated more than 15 days ago; returns how many.
-- Was run hourly by the pg_cron job 'reactivate-keys' (at :07); that job is
-- unscheduled by 20261208103851_key_reactivation_paused, so nothing calls it now.
--
-- Created in migration: 20261208094432_key_reactivation
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.reactivate_due_keys()
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_number text;
  v_count int := 0;
begin
  for v_number in
    select k.key_number from public.keys k
    where k.status = 'replaced'
      and k.replaced_at <= now() - public.key_reactivate_after()
  loop
    if public.reactivate_key(v_number, null) then
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end;
$function$;

revoke all on function public.reactivate_due_keys() from public, anon, authenticated;
