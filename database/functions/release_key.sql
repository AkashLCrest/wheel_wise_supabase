-- public.release_key()
--
-- RPC: owner gives their KEY away; returns a one-time transfer code (30 days).
-- App: KeyScreen.
--
-- Created in migration: 20261207070121_key_registration
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.release_key()
 RETURNS TABLE(transfer_code text, expires_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
  v_number text;
  v_code text := public.random_digits(12);
  v_expires timestamptz := now() + interval '30 days';
begin
  if v_user is null then
    raise exception 'not signed in';
  end if;
  update public.keys set
    transfer_code_hash = extensions.crypt(v_code, extensions.gen_salt('bf', 8)),
    transfer_expires_at = v_expires
  where owner_id = v_user and status = 'registered'
  returning key_number into v_number;
  if v_number is null then
    raise exception 'no_key';
  end if;
  insert into public.key_events (key_number, kind, from_user)
  values (v_number, 'released', v_user);
  transfer_code := public.format_key_code(v_code);
  expires_at := v_expires;
  return next;
end;
$function$;

revoke all on function public.release_key() from public, anon;
grant execute on function public.release_key() to authenticated;
