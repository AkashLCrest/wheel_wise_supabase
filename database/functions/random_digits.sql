-- public.random_digits(n integer)
--
-- Helper: n random digits from a secure random source (no modulo bias). Used by
-- generate_keys() and release_key(). Not callable by members.
--
-- Created in migration: 20261207070121_key_registration
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.random_digits(n integer)
 RETURNS text
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  result text := '';
  b int;
begin
  while char_length(result) < n loop
    b := get_byte(extensions.gen_random_bytes(1), 0);
    if b < 250 then
      result := result || (b % 10)::text;
    end if;
  end loop;
  return result;
end;
$function$;

revoke all on function public.random_digits(int) from public, anon, authenticated;
