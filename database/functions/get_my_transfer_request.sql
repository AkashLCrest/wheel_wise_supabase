-- public.get_my_transfer_request()
--
-- RPC: the requester's latest request, while open or for 14 days after it was
-- objected to, rejected or closed. App: KeyScreen.
--
-- Created in migration: 20261208104309_key_transfer_requests
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.get_my_transfer_request()
returns table (
  id uuid, key_number text, status text, created_at timestamptz,
  objection_ends_at timestamptz, decided_at timestamptz
)
language sql stable security definer set search_path = ''
as $$
  select l.id, l.key_number, l.status, l.created_at, l.objection_ends_at, l.decided_at
  from (
    select r.* from public.key_transfer_requests r
    where r.requester_id = (select auth.uid())
    order by r.created_at desc
    limit 1
  ) l
  where l.status = 'pending'
     or (l.status in ('objected', 'rejected', 'closed') and l.decided_at > now() - interval '14 days');
$$;

revoke all on function public.get_my_transfer_request() from public, anon;
grant execute on function public.get_my_transfer_request() to authenticated;
