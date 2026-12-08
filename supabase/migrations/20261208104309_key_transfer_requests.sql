-- KEY transfer when the holder is unavailable (item 22; Sam approved CREST's
-- procedure, reply §3: "the new holder submits a transfer request. The current
-- holder is notified and has 14 days to object. If they object, the KEY stays
-- with them. Only if there is no response can an authorised administrator
-- review the request through the dashboard.").
--
--   request_key_transfer(number, code, note)  the person with the book asks.
--       Evidence: the KEY's original scratch-off code (checked; wrong codes
--       count toward the same limits as registration) and a short note. They
--       must not hold a KEY themselves. The holder gets a push.
--   object_key_transfer(request)   the holder says the KEY is still theirs:
--       the request closes and the requester is told. Allowed until an
--       administrator decides (also after the 14 days).
--   cancel_key_transfer_request()  the requester withdraws.
--   get_my_transfer_request()      the requester's latest request.
--   get_my_key()                   now also returns the open request on the
--                                  member's KEY, if any.
--   admin_key_transfer_requests(filter)        Owner + Support: the list.
--   admin_decide_key_transfer(request, approve, note)
--       Owner + Support: approve (only after the 14 days, no objection) moves
--       the KEY to the requester like a transfer code would; reject closes it.
--       Both notify the requester; logged in admin_audit_log.
-- A pending request closes by itself when the KEY changes holder or status in
-- any other way (transfer code, replacement).

-- 1. Table ---------------------------------------------------------------------

create table public.key_transfer_requests (
  id uuid primary key default gen_random_uuid(),
  key_number text not null references public.keys (key_number),
  requester_id uuid not null references auth.users (id),
  holder_id uuid not null references auth.users (id),
  note text not null check (char_length(note) between 1 and 1000),
  status text not null default 'pending'
    check (status in ('pending', 'objected', 'approved', 'rejected', 'cancelled', 'closed')),
  objection_ends_at timestamptz not null,
  created_at timestamptz not null default now(),
  decided_at timestamptz,
  decided_by uuid references auth.users (id),
  decision_note text check (decision_note is null or char_length(decision_note) <= 1000)
);

create unique index key_transfer_requests_one_per_key_idx
  on public.key_transfer_requests (key_number) where status = 'pending';
create unique index key_transfer_requests_one_per_requester_idx
  on public.key_transfer_requests (requester_id) where status = 'pending';
create index key_transfer_requests_requester_idx
  on public.key_transfer_requests (requester_id, created_at desc);
create index key_transfer_requests_status_idx
  on public.key_transfer_requests (status, objection_ends_at);

alter table public.key_transfer_requests enable row level security;
revoke all on public.key_transfer_requests from anon, authenticated;

comment on table public.key_transfer_requests is
  'Requests to transfer a KEY whose holder is unavailable: 14-day objection period, then administrator review.';
comment on column public.key_transfer_requests.status is
  'pending = waiting (objection period, then review); objected = holder kept it; approved = KEY moved to requester; rejected = administrator refused; cancelled = requester withdrew; closed = the KEY changed in another way.';

alter table public.key_events drop constraint key_events_kind_check;
alter table public.key_events add constraint key_events_kind_check check (kind in (
  'registered', 'transferred', 'replaced', 'released', 'release_cancelled', 'reactivated',
  'transfer_requested', 'transfer_objected', 'transfer_rejected', 'transfer_cancelled'));

-- 2. Helpers -------------------------------------------------------------------

-- A KEY push notification to one member (translated texts in
-- _shared/push.ts; tapping it opens My KEY). Nothing is sent to a deleted
-- account or when the Vault secrets are missing.
create function public.send_key_push(
  p_user uuid, p_title_key text, p_body_key text, p_number text
)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  fn_url text;
  secret text;
begin
  if p_user is null or exists (
    select 1 from public.profiles p where p.id = p_user and p.deleted_at is not null
  ) then
    return;
  end if;
  select decrypted_secret into fn_url
  from vault.decrypted_secrets where name = 'push_function_url';
  select decrypted_secret into secret
  from vault.decrypted_secrets where name = 'push_webhook_secret';
  if fn_url is null or secret is null then
    return;
  end if;
  perform net.http_post(
    url := fn_url || '/send-notification',
    body := jsonb_build_object(
      'user_ids', jsonb_build_array(p_user),
      'title_key', p_title_key,
      'body_key', p_body_key,
      'params', jsonb_build_object('number', p_number),
      'data', jsonb_build_object('type', 'key')
    ),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-push-secret', secret
    )
  );
end;
$$;

revoke all on function public.send_key_push(uuid, text, text, text) from public, anon, authenticated;

-- Closes pending requests when the KEY changes holder or status otherwise.
create function public.close_key_transfer_requests()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  update public.key_transfer_requests set status = 'closed', decided_at = now()
  where key_number = new.key_number and status = 'pending';
  return new;
end;
$$;

revoke all on function public.close_key_transfer_requests() from public, anon, authenticated;

create trigger keys_close_transfer_requests
after update of owner_id, status on public.keys
for each row
when (new.owner_id is distinct from old.owner_id or new.status is distinct from old.status)
execute function public.close_key_transfer_requests();

-- 3. Members ---------------------------------------------------------------------

-- Result words:
--   requested          sent; the holder has 14 days to object
--   not_registered     right code, but nobody holds the KEY: register it
--   key_replaced       right code, but the KEY was reported lost or damaged
--   own_key            the member already holds this KEY
--   has_key            the member holds another KEY (give it away first)
--   already_requested  the member already has an open request
--   request_open       someone else already has an open request for this KEY
--   wrong_code / invalid_format / too_many_attempts   as in register_key
--   invalid_note       the note is empty or longer than 1000 characters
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

-- The holder keeps the KEY. Until an administrator decides.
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

-- The requester's latest request, while it is open or for 14 days after it
-- was objected to, rejected or closed. No row = nothing to show (also after
-- approval or after they cancelled it).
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

-- get_my_key: as before, plus the open transfer request on the KEY.
drop function public.get_my_key();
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

revoke all on function public.request_key_transfer(text, text, text) from public, anon;
revoke all on function public.object_key_transfer(uuid) from public, anon;
revoke all on function public.cancel_key_transfer_request() from public, anon;
revoke all on function public.get_my_transfer_request() from public, anon;
revoke all on function public.get_my_key() from public, anon;
grant execute on function public.request_key_transfer(text, text, text) to authenticated;
grant execute on function public.object_key_transfer(uuid) to authenticated;
grant execute on function public.cancel_key_transfer_request() to authenticated;
grant execute on function public.get_my_transfer_request() to authenticated;
grant execute on function public.get_my_key() to authenticated;

-- 4. Administrators --------------------------------------------------------------

-- Owner + Support. p_filter: 'ready' (objection period over, waiting for a
-- decision), 'waiting' (still in the objection period), 'closed' (everything
-- else, newest first), null = all.
create function public.admin_key_transfer_requests(p_filter text default 'ready')
returns table (
  id uuid, key_number text, status text, ready boolean,
  created_at timestamptz, objection_ends_at timestamptz, note text,
  requester_id uuid, requester_name text, requester_email text,
  requester_membership_id text, requester_has_key boolean,
  holder_id uuid, holder_name text, holder_email text, holder_deleted boolean,
  holder_last_sign_in timestamptz,
  decided_at timestamptz, decided_by_name text, decision_note text
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  return query
  select
    r.id, r.key_number, r.status,
    r.status = 'pending' and r.objection_ends_at <= now(),
    r.created_at, r.objection_ends_at, r.note,
    r.requester_id, rp.full_name, ru.email::text, rp.membership_id,
    exists (select 1 from public.keys k where k.owner_id = r.requester_id and k.status = 'registered'),
    r.holder_id, hp.full_name, hu.email::text, hp.deleted_at is not null, hu.last_sign_in_at,
    r.decided_at, dp.full_name, r.decision_note
  from public.key_transfer_requests r
  left join public.profiles rp on rp.id = r.requester_id
  left join auth.users ru on ru.id = r.requester_id
  left join public.profiles hp on hp.id = r.holder_id
  left join auth.users hu on hu.id = r.holder_id
  left join public.profiles dp on dp.id = r.decided_by
  where p_filter is null
     or (p_filter = 'ready' and r.status = 'pending' and r.objection_ends_at <= now())
     or (p_filter = 'waiting' and r.status = 'pending' and r.objection_ends_at > now())
     or (p_filter = 'closed' and r.status <> 'pending')
  order by
    case when r.status = 'pending' then r.objection_ends_at end asc nulls last,
    r.decided_at desc nulls last
  limit 200;
end;
$$;

create function public.admin_decide_key_transfer(p_request uuid, p_approve boolean, p_note text default null)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_admin uuid := auth.uid();
  v_req public.key_transfer_requests%rowtype;
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  if char_length(v_note) > 1000 then
    raise exception 'The note can be at most 1000 characters.';
  end if;
  select * into v_req from public.key_transfer_requests r where r.id = p_request for update;
  if not found or v_req.status <> 'pending' then
    raise exception 'This request is no longer open.';
  end if;

  if not coalesce(p_approve, false) then
    update public.key_transfer_requests set
      status = 'rejected', decided_at = now(), decided_by = v_admin, decision_note = v_note
    where id = p_request;
    insert into public.key_events (key_number, kind, from_user, to_user, reason)
    values (v_req.key_number, 'transfer_rejected', v_req.holder_id, v_req.requester_id,
            'request rejected by an administrator');
    insert into public.admin_audit_log (admin_id, action, details)
    values (v_admin, 'key_transfer_rejected',
            jsonb_build_object('key_number', v_req.key_number, 'request', p_request));
    perform public.send_key_push(v_req.requester_id, 'keyTransferRejectedTitle', 'keyTransferRejectedBody', v_req.key_number);
    return;
  end if;

  if v_req.objection_ends_at > now() then
    raise exception 'The holder can object until %. Approve after that.',
      to_char(v_req.objection_ends_at at time zone 'UTC', 'DD Mon YYYY HH24:MI') || ' UTC';
  end if;
  perform 1 from public.keys k
  where k.key_number = v_req.key_number and k.owner_id = v_req.holder_id and k.status = 'registered'
  for update;
  if not found then
    raise exception 'The KEY is no longer held by the same member.';
  end if;
  if exists (select 1 from public.keys k
             where k.owner_id = v_req.requester_id and k.status = 'registered') then
    raise exception 'The requester now holds another KEY. They must give it away first.';
  end if;

  -- Decide first, so the keys trigger doesn't close this request.
  update public.key_transfer_requests set
    status = 'approved', decided_at = now(), decided_by = v_admin, decision_note = v_note
  where id = p_request;
  update public.keys set
    owner_id = v_req.requester_id,
    registered_at = now(),
    transfer_code_hash = null,
    transfer_expires_at = null
  where key_number = v_req.key_number;
  -- 'transferred' also tells the previous holder (key_events_notify_transfer).
  insert into public.key_events (key_number, kind, from_user, to_user, reason)
  values (v_req.key_number, 'transferred', v_req.holder_id, v_req.requester_id,
          'transfer request approved by an administrator after the 14-day objection period');
  insert into public.admin_audit_log (admin_id, action, details)
  values (v_admin, 'key_transfer_approved',
          jsonb_build_object('key_number', v_req.key_number, 'request', p_request));
  perform public.send_key_push(v_req.requester_id, 'keyTransferApprovedTitle', 'keyTransferApprovedBody', v_req.key_number);
end;
$$;

revoke all on function public.admin_key_transfer_requests(text) from public, anon;
revoke all on function public.admin_decide_key_transfer(uuid, boolean, text) from public, anon;
grant execute on function public.admin_key_transfer_requests(text) to authenticated;
grant execute on function public.admin_decide_key_transfer(uuid, boolean, text) to authenticated;
