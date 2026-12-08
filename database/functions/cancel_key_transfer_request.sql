-- public.cancel_key_transfer_request()
--
-- RPC: the requester withdraws their open request. App: KeyScreen.
--
-- Created in migration: 20261208104309_key_transfer_requests
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.cancel_key_transfer_request()
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_req public.key_transfer_requests%rowtype;
begin
  if v_user is null then
    raise exception 'not signed in';
  end if;
  update public.key_transfer_requests set status = 'cancelled', decided_at = now()
  where requester_id = v_user and status = 'pending'
  returning * into v_req;
  if v_req.id is not null then
    insert into public.key_events (key_number, kind, from_user, to_user, reason)
    values (v_req.key_number, 'transfer_cancelled', v_req.holder_id, v_user,
            'withdrawn by the requester');
  end if;
end;
$$;

revoke all on function public.cancel_key_transfer_request() from public, anon;
grant execute on function public.cancel_key_transfer_request() to authenticated;
