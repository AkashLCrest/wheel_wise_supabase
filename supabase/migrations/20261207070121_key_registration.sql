-- KEY registration (Phase 2, item 22).
--
-- Every physical WHEEL WISE KEY has:
--   * a visible KEY number (WK100001, ...), printed on the KEY and in its QR,
--     quoted for Introduce a Friend referrals;
--   * a concealed 12-digit registration code under a scratch-off label,
--     used once to register the KEY to a member's account.
--
-- The team creates KEYs with generate_keys(n) in the SQL editor, which returns
-- the codes in plain text once (export as CSV for the printer). Only a bcrypt
-- hash of each code is stored.
--
-- Members use the RPCs below:
--   register_key(key_number, code, replace, reason)  register a new KEY, claim
--       a transferred KEY (code = the transfer code), or replace a lost or
--       damaged KEY (replace = true).
--   release_key()            owner gives the KEY away: returns a one-time
--                            transfer code for the new holder (30 days).
--   cancel_key_release()     owner cancels that transfer code.
--   get_my_key()             the member's current KEY.
--
-- Wrong codes are limited: 5 failed attempts per account per hour and
-- 10 per KEY per day. register_key returns a result word instead of raising,
-- so failed attempts are recorded.

-- 1. Tables ------------------------------------------------------------------

create sequence public.key_number_seq start 100001;

create table public.keys (
  key_number text primary key check (key_number ~ '^WK[0-9]{6,}$'),
  code_hash text not null,
  status text not null default 'unregistered'
    check (status in ('unregistered', 'registered', 'replaced')),
  owner_id uuid references auth.users (id),
  registered_at timestamptz,
  transfer_code_hash text,
  transfer_expires_at timestamptz,
  replaced_at timestamptz,
  replaced_by text references public.keys (key_number),
  replace_reason text check (replace_reason in ('lost', 'damaged')),
  created_at timestamptz not null default now(),
  check ((status = 'unregistered') = (owner_id is null))
);

create index keys_owner_idx on public.keys (owner_id);
-- A member holds at most one registered KEY.
create unique index keys_one_per_member_idx on public.keys (owner_id)
  where status = 'registered';

comment on table public.keys is
  'Physical WHEEL WISE KEYs: visible number, hashed scratch-off code, current holder.';
comment on column public.keys.code_hash is
  'bcrypt hash of the concealed 12-digit registration code (used once).';
comment on column public.keys.status is
  'unregistered = never used; registered = held by owner_id; replaced = lost/damaged, permanently dead.';
comment on column public.keys.transfer_code_hash is
  'bcrypt hash of the one-time transfer code from release_key(); null when no transfer is open.';
comment on column public.keys.replaced_by is 'The KEY that replaced this one.';

create table public.key_events (
  id bigint generated always as identity primary key,
  key_number text not null references public.keys (key_number),
  kind text not null check (kind in (
    'registered', 'transferred', 'replaced', 'released', 'release_cancelled')),
  from_user uuid references auth.users (id),
  to_user uuid references auth.users (id),
  reason text,
  created_at timestamptz not null default now()
);

create index key_events_key_idx on public.key_events (key_number);

comment on table public.key_events is
  'History of every KEY registration, transfer and replacement (for the admin dashboard).';

create table public.key_attempts (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users (id),
  key_number text not null,
  created_at timestamptz not null default now()
);

create index key_attempts_user_idx on public.key_attempts (user_id, created_at);
create index key_attempts_key_idx on public.key_attempts (key_number, created_at);

comment on table public.key_attempts is
  'Failed KEY registration attempts, for the attempt limits.';

-- Only the RPCs below (security definer) and the team touch these tables.
alter table public.keys enable row level security;
alter table public.key_events enable row level security;
alter table public.key_attempts enable row level security;
revoke all on public.keys, public.key_events, public.key_attempts
  from anon, authenticated;
revoke all on sequence public.key_number_seq from anon, authenticated;

-- 2. Helpers -----------------------------------------------------------------

-- n random digits from a secure random source (no modulo bias).
create function public.random_digits(n int)
returns text
language plpgsql
volatile
set search_path to ''
as $$
declare
  result text := '';
  b int;
begin
  while char_length(result) < n loop
    b := get_byte(extensions.gen_random_bytes(1), 0);
    if b < 250 then
      result := result || (b % 10)::text;
    end if;
  end loop;
  return result;
end;
$$;

-- 123456789012 -> '1234 5678 9012'
create function public.format_key_code(code text)
returns text
language sql
immutable
set search_path to ''
as $$
  select substr(code, 1, 4) || ' ' || substr(code, 5, 4) || ' ' || substr(code, 9, 4);
$$;

revoke all on function public.random_digits(int) from public, anon, authenticated;
revoke all on function public.format_key_code(text) from public, anon, authenticated;

-- 3. Team: create KEYs -------------------------------------------------------

-- Run in the SQL editor: select * from public.generate_keys(20);
-- then export the result as CSV for the printer. The codes are not stored and
-- cannot be shown again.
create function public.generate_keys(
  p_count int,
  p_qr_base text default 'https://xgujbqsqipsuiibsmcvy.supabase.co/functions/v1/qr'
)
returns table (key_number text, registration_code text, qr_url text)
language plpgsql
volatile
set search_path to ''
as $$
declare
  v_number text;
  v_code text;
begin
  if p_count is null or p_count < 1 or p_count > 10000 then
    raise exception 'count must be between 1 and 10000';
  end if;
  for i in 1..p_count loop
    v_number := 'WK' || nextval('public.key_number_seq')::text;
    v_code := public.random_digits(12);
    insert into public.keys (key_number, code_hash)
    values (v_number, extensions.crypt(v_code, extensions.gen_salt('bf', 8)));
    key_number := v_number;
    registration_code := public.format_key_code(v_code);
    qr_url := p_qr_base || '?k=' || v_number;
    return next;
  end loop;
end;
$$;

revoke all on function public.generate_keys(int, text) from public, anon, authenticated;

-- 4. Members ------------------------------------------------------------------

-- Result words:
--   registered        new KEY registered to the member
--   replaced          new KEY registered; the member's old KEY is now dead
--   transferred       KEY claimed with a transfer code
--   has_key           member already holds another KEY: ask whether this one
--                     replaces it (call again with p_replace = true)
--   own_key           member already holds this KEY
--   already_registered  correct original code, but the KEY is already
--                     registered (ask the holder for a transfer code)
--   key_replaced      correct code, but the KEY was reported lost/damaged
--   wrong_code        unknown KEY number or wrong code (counted)
--   invalid_format    not a KEY number / not 12 digits (not counted)
--   too_many_attempts attempt limit reached; try again later
create function public.register_key(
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
begin
  if v_user is null then
    raise exception 'not signed in';
  end if;
  if v_number !~ '^WK[0-9]{6,}$' or char_length(v_code) <> 12 then
    return 'invalid_format';
  end if;
  if (select count(*) from public.key_attempts a
      where a.user_id = v_user and a.created_at > now() - interval '1 hour') >= 5
     or (select count(*) from public.key_attempts a
      where a.key_number = v_number and a.created_at > now() - interval '1 day') >= 10 then
    return 'too_many_attempts';
  end if;

  select * into v_key from public.keys k where k.key_number = v_number for update;
  if not found then
    insert into public.key_attempts (user_id, key_number) values (v_user, v_number);
    return 'wrong_code';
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
    insert into public.key_attempts (user_id, key_number) values (v_user, v_number);
    return 'wrong_code';
  end if;

  -- The member's current KEY, if any.
  select k.key_number into v_old from public.keys k
  where k.owner_id = v_user and k.status = 'registered'
  for update;
  if v_old is not null then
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

-- Owner releases their KEY: returns a new one-time transfer code (shown once,
-- valid 30 days). The KEY stays theirs until the new holder enters the code.
-- Calling again replaces the previous code.
create function public.release_key()
returns table (transfer_code text, expires_at timestamptz)
language plpgsql
volatile
security definer
set search_path to ''
as $$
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
$$;

create function public.cancel_key_release()
returns void
language plpgsql
volatile
security definer
set search_path to ''
as $$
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
$$;

-- The member's current KEY (no row = none). release_expires_at is set while a
-- transfer code is open.
create function public.get_my_key()
returns table (key_number text, registered_at timestamptz, release_expires_at timestamptz)
language sql
stable
security definer
set search_path to ''
as $$
  select
    k.key_number,
    k.registered_at,
    case when k.transfer_expires_at > now() then k.transfer_expires_at end
  from public.keys k
  where k.owner_id = (select auth.uid()) and k.status = 'registered';
$$;

revoke all on function public.register_key(text, text, boolean, text) from public, anon;
revoke all on function public.release_key() from public, anon;
revoke all on function public.cancel_key_release() from public, anon;
revoke all on function public.get_my_key() from public, anon;
grant execute on function public.register_key(text, text, boolean, text) to authenticated;
grant execute on function public.release_key() to authenticated;
grant execute on function public.cancel_key_release() to authenticated;
grant execute on function public.get_my_key() to authenticated;
