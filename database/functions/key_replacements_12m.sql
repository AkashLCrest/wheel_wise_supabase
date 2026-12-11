-- public.key_replacements_12m(p_user uuid)
--
-- Internal: KEYs the member reported lost or damaged in the last 12 months
-- (free replacements of defective KEYs, issued by an administrator, are not
-- counted). 2 or more = flagged for review in the dashboard (admin_find_keys
-- owner_flagged / status 'flagged', admin_key_detail owner.flagged). Blocks
-- nothing.
--
-- Created in migration: 20261211054935_key_replacement_flag
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.key_replacements_12m(p_user uuid)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select count(*)::integer
  from public.key_events e
  where e.from_user = p_user
    and e.kind = 'replaced'
    and e.created_at > now() - interval '12 months'
    and e.reason not like 'defective%';
$function$;

revoke all on function public.key_replacements_12m(uuid) from public, anon, authenticated;
