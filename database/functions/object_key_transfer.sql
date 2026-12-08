-- public.object_key_transfer(p_request uuid)
--
-- RPC: the holder says the KEY is still theirs (until an administrator
-- decides). App: KeyScreen.
--
-- Created in migration: 20261208104309_key_transfer_requests
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.object_key_transfer(p_request uuid)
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
  select * into v_req from public.key_transfer_requests r
  where r.id = p_request and r.holder_id = v_user and r.status = 'pending'
  for update;
  if not found then
    raise exception 'no_request';
  end if;
  update public.key_transfer_requests set status = 'objected', decided_at = now()
  where id = p_request;
  insert into public.key_events (key_number, kind, from_user, to_user, reason)
  values (v_req.key_number, 'transfer_objected', v_user, v_req.requester_id,
          'the holder says the KEY is still theirs');
  perform public.send_key_push(v_req.requester_id, 'keyTransferObjectedTitle', 'keyTransferObjectedBody', v_req.key_number);
end;
$$;

revoke all on function public.object_key_transfer(uuid) from public, anon;
grant execute on function public.object_key_transfer(uuid) to authenticated;
