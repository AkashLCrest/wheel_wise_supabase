-- public.request_key_transfer(p_key_number text, p_code text, p_note text)
--
-- RPC: ask for a KEY whose holder is unavailable (scratch-off code + note).
-- The holder has 14 days to object. Returns a result word (see the
-- migration). App: KeyScreen.
--
-- Created in migration: 20261208104309_key_transfer_requests
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.request_key_transfer(p_key_number text, p_code text, p_note text)
returns text
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_number text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  v_code text := regexp_replace(coalesce(p_code, ''), '[^0-9]', '', 'g');
  v_note text := btrim(coalesce(p_note, ''));
  v_key public.keys%rowtype;
  v_key_locked boolean;
  v_ends timestamptz := now() + interval '14 days';
begin
  if v_user is null then
    raise exception 'not signed in';
  end if;
  if v_number !~ '^WK[0-9]{6,}$' or char_length(v_code) <> 12 then
    return 'invalid_format';
  end if;
  if char_length(v_note) not between 1 and 1000 then
    return 'invalid_note';
  end if;
  -- Same limits as register_key.
  if (select count(*) from public.key_attempts a
      where a.user_id = v_user and a.created_at > now() - interval '1 hour') >= 5 then
    return 'too_many_attempts';
  end if;
  v_key_locked := (select count(*) from public.key_attempts a
      where a.key_number = v_number and a.created_at > now() - interval '1 day') >= 10;

  select * into v_key from public.keys k where k.key_number = v_number for update;
  if not found or extensions.crypt(v_code, v_key.code_hash) <> v_key.code_hash then
    if v_key_locked then
      return 'too_many_attempts';
    end if;
    insert into public.key_attempts (user_id, key_number) values (v_user, v_number);
    return 'wrong_code';
  end if;

  -- Right code from here on (not counted).
  -- 15-day reactivation is paused (Sam §4: a replaced KEY can't be registered
  -- again; see migration key_reactivation_paused). Uncomment to switch it back on.
  -- if v_key.status = 'replaced'
  --    and v_key.replaced_at <= now() - public.key_reactivate_after() then
  --   perform public.reactivate_key(v_number, null);
  --   return 'not_registered';
  -- end if;
  if v_key.status = 'replaced' then
    return 'key_replaced';
  end if;
  if v_key.status = 'unregistered' then
    return 'not_registered';
  end if;
  if v_key.owner_id = v_user then
    return 'own_key';
  end if;
  if exists (select 1 from public.keys k where k.owner_id = v_user and k.status = 'registered') then
    return 'has_key';
  end if;
  if exists (select 1 from public.key_transfer_requests r
             where r.requester_id = v_user and r.status = 'pending') then
    return 'already_requested';
  end if;
  if exists (select 1 from public.key_transfer_requests r
             where r.key_number = v_number and r.status = 'pending') then
    return 'request_open';
  end if;

  insert into public.key_transfer_requests
    (key_number, requester_id, holder_id, note, objection_ends_at)
  values (v_number, v_user, v_key.owner_id, v_note, v_ends);
  insert into public.key_events (key_number, kind, from_user, to_user, reason)
  values (v_number, 'transfer_requested', v_key.owner_id, v_user,
          'objection period until ' || to_char(v_ends at time zone 'UTC', 'DD Mon YYYY') || ' (UTC)');
  perform public.send_key_push(v_key.owner_id, 'keyTransferRequestTitle', 'keyTransferRequestBody', v_number);
  return 'requested';
end;
$$;

revoke all on function public.request_key_transfer(text, text, text) from public, anon;
grant execute on function public.request_key_transfer(text, text, text) to authenticated;
