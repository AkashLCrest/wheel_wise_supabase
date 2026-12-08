-- Deactivated KEYs come back (item 22, decided 8 Dec 2026).
--
-- A KEY reported lost or damaged (status 'replaced') is reactivated 15 days
-- after it was deactivated, or earlier by an administrator (Owner or Support).
-- Reactivated means unregistered again with no holder: whoever has the book
-- registers it with its original scratch-off code, like a new KEY. The old
-- replacement record (replaced_at, replaced_by, replace_reason) is kept as
-- history, and a 'reactivated' event is added.
--
-- The 15 days are applied:
--   * hourly by the pg_cron job 'reactivate-keys' (keeps the dashboard right);
--   * by register_key() when someone registers a KEY that is due (exact);
--   * at once by admin_reactivate_key() (logged in admin_audit_log).

-- 1. The rule ----------------------------------------------------------------

create function public.key_reactivate_after()
returns interval
language sql immutable set search_path = ''
as $$ select interval '15 days' $$;

comment on function public.key_reactivate_after() is
  'How long a lost or damaged KEY stays deactivated before it can be registered again.';

alter table public.key_events drop constraint key_events_kind_check;
alter table public.key_events add constraint key_events_kind_check check (kind in (
  'registered', 'transferred', 'replaced', 'released', 'release_cancelled', 'reactivated'));

-- Reactivates one deactivated KEY. p_admin = the administrator, or null when
-- automatic. Returns false when the KEY isn't deactivated.
create function public.reactivate_key(p_key_number text, p_admin uuid)
returns boolean
language plpgsql volatile set search_path = ''
as $$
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
$$;

revoke all on function public.reactivate_key(text, uuid) from public, anon, authenticated;

-- Every KEY whose 15 days are up. Returns how many were reactivated.
create function public.reactivate_due_keys()
returns int
language plpgsql volatile set search_path = ''
as $$
declare
  v_number text;
  v_count int := 0;
begin
  for v_number in
    select k.key_number from public.keys k
    where k.status = 'replaced'
      and k.replaced_at <= now() - public.key_reactivate_after()
  loop
    if public.reactivate_key(v_number, null) then
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end;
$$;

revoke all on function public.reactivate_due_keys() from public, anon, authenticated;

select cron.schedule('reactivate-keys', '7 * * * *', 'select public.reactivate_due_keys()');

-- 2. Administrators ------------------------------------------------------------

-- Owner + Support: reactivate a deactivated KEY now. Logged.
create function public.admin_reactivate_key(p_key_number text)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_number text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  if not public.reactivate_key(v_number, (select auth.uid())) then
    raise exception 'This KEY is not deactivated.';
  end if;
  insert into public.admin_audit_log (admin_id, action, details)
  values ((select auth.uid()), 'key_reactivated', jsonb_build_object('key_number', v_number));
end;
$$;

revoke all on function public.admin_reactivate_key(text) from public, anon;
grant execute on function public.admin_reactivate_key(text) to authenticated;

-- admin_key_detail: as before, plus reactivates_at (when a deactivated KEY
-- comes back on its own).
create or replace function public.admin_key_detail(p_key_number text)
returns jsonb
language plpgsql
stable security definer
set search_path to ''
as $$
declare
  v_number text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  result jsonb;
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  select jsonb_build_object(
    'key_number', k.key_number,
    'status', k.status,
    'created_at', k.created_at,
    'registered_at', k.registered_at,
    'replaced_at', k.replaced_at,
    'replaced_by', k.replaced_by,
    'replace_reason', k.replace_reason,
    'reactivates_at', case when k.status = 'replaced'
      then k.replaced_at + public.key_reactivate_after() end,
    'replaces', (select o.key_number from public.keys o where o.replaced_by = k.key_number limit 1),
    'transfer_open', k.transfer_code_hash is not null and k.transfer_expires_at > now(),
    'transfer_expires_at', case when k.transfer_expires_at > now() then k.transfer_expires_at end,
    'code_stored', k.code_encrypted is not null,
    'batch', case when b.id is null then null else
      jsonb_build_object('label', b.label, 'created_at', b.created_at,
                         'first_key', b.first_key, 'last_key', b.last_key,
                         'qr_base', b.qr_base, 'is_test', b.is_test) end,
    'owner', case when k.owner_id is null then null else
      jsonb_build_object('id', k.owner_id, 'name', p.full_name, 'email', u.email,
                         'membership_id', p.membership_id,
                         'deleted', p.deleted_at is not null) end,
    'events', coalesce((
      select jsonb_agg(jsonb_build_object(
               'kind', e.kind, 'reason', e.reason, 'created_at', e.created_at,
               'from_name', fp.full_name, 'from_email', fu.email,
               'to_name', tp.full_name, 'to_email', tu.email)
             order by e.created_at desc, e.id desc)
      from public.key_events e
      left join public.profiles fp on fp.id = e.from_user
      left join auth.users fu on fu.id = e.from_user
      left join public.profiles tp on tp.id = e.to_user
      left join auth.users tu on tu.id = e.to_user
      where e.key_number = k.key_number), '[]'::jsonb)
  ) into result
  from public.keys k
  left join public.profiles p on p.id = k.owner_id
  left join auth.users u on u.id = k.owner_id
  left join public.key_batches b on b.id = k.batch_id
  where k.key_number = v_number;
  return result;
end;
$$;

-- 3. Members -----------------------------------------------------------------

-- register_key: as in 20261208091444_key_register_fixes, plus a deactivated
-- KEY whose 15 days are up is reactivated first, so it registers like a new
-- KEY even before the hourly job has run. key_replaced now means "deactivated
-- for less than 15 days".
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
  -- A deactivated KEY whose 15 days are up comes back as a new KEY.
  if v_key.status = 'replaced'
     and v_key.replaced_at <= now() - public.key_reactivate_after() then
    perform public.reactivate_key(v_number, null);
    select * into v_key from public.keys k where k.key_number = v_number;
  end if;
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
  'unregistered = never used, or reactivated; registered = held by owner_id; replaced = reported lost/damaged, comes back 15 days after replaced_at (or earlier by an administrator).';
