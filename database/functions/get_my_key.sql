-- public.get_my_key()
--
-- RPC: the member's current KEY (no row = none); release_expires_at is set
-- while a transfer code is open; request_* while someone has an open
-- transfer request for it. App: KeyScreen.
--
-- Created in migration: 20261207070121_key_registration; changed in
-- 20261208104309_key_transfer_requests (request_* columns).
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.get_my_key()
returns table (
  key_number text, registered_at timestamptz, release_expires_at timestamptz,
  request_id uuid, request_created_at timestamptz, request_objection_ends_at timestamptz
)
language sql stable security definer set search_path = ''
as $$
  select
    k.key_number,
    k.registered_at,
    case when k.transfer_expires_at > now() then k.transfer_expires_at end,
    r.id, r.created_at, r.objection_ends_at
  from public.keys k
  left join public.key_transfer_requests r
    on r.key_number = k.key_number and r.status = 'pending'
  where k.owner_id = (select auth.uid()) and k.status = 'registered';
$$;

revoke all on function public.get_my_key() from public, anon;
grant execute on function public.get_my_key() to authenticated;
