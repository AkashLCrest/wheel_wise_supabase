-- public.get_my_key()
--
-- RPC: the member's current KEY (no row = none); release_expires_at is set
-- while a transfer code is open. App: KeyScreen.
--
-- Created in migration: 20261207070121_key_registration
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.get_my_key()
 RETURNS TABLE(key_number text, registered_at timestamp with time zone, release_expires_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select
    k.key_number,
    k.registered_at,
    case when k.transfer_expires_at > now() then k.transfer_expires_at end
  from public.keys k
  where k.owner_id = (select auth.uid()) and k.status = 'registered';
$function$;

revoke all on function public.get_my_key() from public, anon;
grant execute on function public.get_my_key() to authenticated;
