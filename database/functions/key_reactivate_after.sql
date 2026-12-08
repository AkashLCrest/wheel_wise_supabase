-- public.key_reactivate_after()
--
-- How long a lost or damaged KEY stays deactivated before it can be
-- registered again (15 days).
--
-- Created in migration: 20261208094432_key_reactivation
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.key_reactivate_after()
 RETURNS interval
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$ select interval '15 days' $function$;
