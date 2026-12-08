-- public.format_key_code(code text)
--
-- Helper: '123456789012' -> '1234 5678 9012'. Not callable by members.
--
-- Created in migration: 20261207070121_key_registration
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.format_key_code(code text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select substr(code, 1, 4) || ' ' || substr(code, 5, 4) || ' ' || substr(code, 9, 4);
$function$;

revoke all on function public.format_key_code(text) from public, anon, authenticated;
