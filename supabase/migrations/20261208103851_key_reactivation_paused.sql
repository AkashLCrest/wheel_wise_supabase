-- Automatic 15-day KEY reactivation paused (8 Dec 2026).
--
-- Sam's approved procedure (reply §4) says a replaced KEY "cannot be
-- registered or reactivated by anyone, including the original member". Until
-- he approves otherwise, KEYs reported lost or damaged stay deactivated:
--   * the hourly pg_cron job 'reactivate-keys' is unscheduled;
--   * register_key() no longer reactivates a KEY whose 15 days are up (the
--     code is left in place, commented out).
-- Kept for later: key_reactivate_after(), reactivate_key(),
-- reactivate_due_keys() and admin_reactivate_key() (no dashboard button).
--
-- To switch it back on: schedule the job again
--   select cron.schedule('reactivate-keys', '7 * * * *', 'select public.reactivate_due_keys()');
-- and uncomment the block in register_key() and request_key_transfer().

select cron.unschedule('reactivate-keys');

create or replace function public.register_key(
  p_key_number text,
  p_code text,
  p_replace boolean default false,
  p_reason text default null
)
returns text
language plpgsql
volatile
security definer
set search_path to ''
as $$
declare
  v_user uuid := auth.uid();
  v_number text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  v_code text := regexp_replace(coalesce(p_code, ''), '[^0-9]', '', 'g');
  v_key public.keys%rowtype;
  v_old text;
  v_mode text;
  v_key_locked boolean;
begin
  if v_user is null then
    raise exception 'not signed in';
  end if;
  if v_number !~ '^WK[0-9]{6,}$' or char_length(v_code) <> 12 then
    return 'invalid_format';
  end if;
  if (select count(*) from public.key_attempts a
      where a.user_id = v_user and a.created_at > now() - interval '1 hour') >= 5 then
    return 'too_many_attempts';
  end if;
  -- 10 wrong codes a day on one KEY stop further wrong guesses only; a
  -- correct code always goes through (KEY numbers are public).
  v_key_locked := (select count(*) from public.key_attempts a
      where a.key_number = v_number and a.created_at > now() - interval '1 day') >= 10;

  select * into v_key from public.keys k where k.key_number = v_number for update;
  if not found then
    if v_key_locked then
      return 'too_many_attempts';
    end if;
    insert into public.key_attempts (user_id, key_number) values (v_user, v_number);
    return 'wrong_code';
  end if;
  -- 15-day reactivation is paused (see migration key_reactivation_paused).
  -- Uncomment to switch it back on.
  -- if v_key.status = 'replaced'
  --    and v_key.replaced_at <= now() - public.key_reactivate_after() then
  --   perform public.reactivate_key(v_number, null);
  --   select * into v_key from public.keys k where k.key_number = v_number;
  -- end if;
  if v_key.owner_id = v_user and v_key.status = 'registered' then
    return 'own_key';
  end if;

  if v_key.status = 'unregistered'
     and extensions.crypt(v_code, v_key.code_hash) = v_key.code_hash then
    v_mode := 'new';
  elsif v_key.status = 'registered'
     and v_key.transfer_code_hash is not null
     and v_key.transfer_expires_at > now()
     and extensions.crypt(v_code, v_key.transfer_code_hash) = v_key.transfer_code_hash then
    v_mode := 'transfer';
  elsif extensions.crypt(v_code, v_key.code_hash) = v_key.code_hash then
    return case when v_key.status = 'replaced' then 'key_replaced' else 'already_registered' end;
  else
    if v_key_locked then
      return 'too_many_attempts';
    end if;
    insert into public.key_attempts (user_id, key_number) values (v_user, v_number);
    return 'wrong_code';
  end if;

  -- The member's current KEY, if any.
  select k.key_number into v_old from public.keys k
  where k.owner_id = v_user and k.status = 'registered'
  for update;
  if v_old is not null then
    if v_mode = 'transfer' then
      return 'transfer_has_key';
    end if;
    if not coalesce(p_replace, false) then
      return 'has_key';
    end if;
    if p_reason is null or p_reason not in ('lost', 'damaged') then
      raise exception 'reason must be lost or damaged';
    end if;
    update public.keys set
      status = 'replaced',
      replaced_at = now(),
      replaced_by = v_number,
      replace_reason = p_reason,
      transfer_code_hash = null,
      transfer_expires_at = null
    where key_number = v_old;
    insert into public.key_events (key_number, kind, from_user, reason)
    values (v_old, 'replaced', v_user, p_reason || ', replaced by ' || v_number);
  end if;

  update public.keys set
    status = 'registered',
    owner_id = v_user,
    registered_at = now(),
    transfer_code_hash = null,
    transfer_expires_at = null
  where key_number = v_number;

  insert into public.key_events (key_number, kind, from_user, to_user, reason)
  values (
    v_number,
    case when v_mode = 'transfer' then 'transferred' else 'registered' end,
    case when v_mode = 'transfer' then v_key.owner_id end,
    v_user,
    case when v_old is not null then 'replaces ' || v_old end
  );

  if v_mode = 'transfer' then
    return 'transferred';
  end if;
  return case when v_old is not null then 'replaced' else 'registered' end;
end;
$$;

comment on column public.keys.status is
  'unregistered = never used (or reactivated by an administrator); registered = held by owner_id; replaced = reported lost/damaged, permanently deactivated (automatic 15-day reactivation paused).';
