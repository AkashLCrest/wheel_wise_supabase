-- public.reactivate_key(p_key_number text, p_admin uuid)
--
-- Internal: puts a deactivated (replaced) KEY back to unregistered with no
-- holder and logs a 'reactivated' event. p_admin null = automatic. Returns
-- false when the KEY isn't deactivated. Used by reactivate_due_keys(),
-- register_key() and admin_reactivate_key().
--
-- Created in migration: 20261208094432_key_reactivation
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.reactivate_key(p_key_number text, p_admin uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_old_owner uuid;
begin
  select k.owner_id into v_old_owner from public.keys k
  where k.key_number = p_key_number and k.status = 'replaced'
  for update;
  if not found then
    return false;
  end if;
  update public.keys set
    status = 'unregistered',
    owner_id = null,
    registered_at = null,
    transfer_code_hash = null,
    transfer_expires_at = null
  where key_number = p_key_number;
  insert into public.key_events (key_number, kind, from_user, reason)
  values (
    p_key_number,
    'reactivated',
    v_old_owner,
    case when p_admin is null then 'automatically, 15 days after it was deactivated'
         else 'by an administrator' end
  );
  return true;
end;
$function$;

revoke all on function public.reactivate_key(text, uuid) from public, anon, authenticated;
