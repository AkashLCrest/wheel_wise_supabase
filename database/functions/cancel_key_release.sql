-- public.cancel_key_release()
--
-- RPC: owner cancels an open transfer code. App: KeyScreen.
--
-- Created in migration: 20261207070121_key_registration
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.cancel_key_release()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user uuid := auth.uid();
  v_number text;
begin
  if v_user is null then
    raise exception 'not signed in';
  end if;
  update public.keys set transfer_code_hash = null, transfer_expires_at = null
  where owner_id = v_user and status = 'registered' and transfer_code_hash is not null
  returning key_number into v_number;
  if v_number is not null then
    insert into public.key_events (key_number, kind, from_user)
    values (v_number, 'release_cancelled', v_user);
  end if;
end;
$function$;

revoke all on function public.cancel_key_release() from public, anon;
grant execute on function public.cancel_key_release() to authenticated;
