-- Members' chat: safety and moderation (Phase 2 task 9, approved by Sam).
--
-- Members:
--   * report a message, or a member, with a reason (report_chat).
--   * accept the community rules before their first message (accept_chat_rules).
--   * see their own chat status: rules accepted, muted until, suspended, latest
--     unseen warning (my_chat_status / acknowledge_chat_warning).
-- Moderators (rows in chat_moderators, added by the team):
--   * see the open reports (moderation_queue) and only the reported message with
--     a few messages either side (moderation_report_context), never whole chats.
--   * dismiss, remove the message, warn, mute for N days or suspend
--     (moderate_report), and lift a mute / suspension (lift_chat_restriction).
--     Every action is logged in chat_moderation_actions with the moderator and date.
--
-- Auto-hide: a reported message is hidden at once ("under review") until a
-- moderator reviews it. Chats are one-to-one, so the other member is the only
-- person who can report a message: their first report is "several reports" here.
-- Dismiss shows it again; any other action removes it (soft delete, kept).

-- ---------------------------------------------------------------------------
-- Profile columns (not member-writable: profiles uses column grants).
alter table public.profiles
  add column chat_rules_accepted_at timestamptz,
  add column chat_muted_until timestamptz,
  add column chat_suspended_at timestamptz,
  add column chat_warning_seen_at timestamptz;

-- null = normal, 'under_review' = hidden after a report, 'removed' = removed by a moderator.
alter table public.messages
  add column moderation text check (moderation in ('under_review', 'removed'));

-- ---------------------------------------------------------------------------
create table public.chat_moderators (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.chat_moderators enable row level security;
comment on table public.chat_moderators is
  'Members who may moderate chat (Owner / Support admins). Added by the team; no member access.';

create function public.is_chat_moderator()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.chat_moderators where user_id = (select auth.uid()));
$$;

create table public.chat_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  reported_id uuid not null references public.profiles(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  message_id uuid references public.messages(id) on delete cascade,
  reason text not null check (reason in
    ('gambling_pressure', 'chasing_losses', 'harassment', 'spam', 'other')),
  details text check (details is null or char_length(details) <= 500),
  status text not null default 'open' check (status in ('open', 'dismissed', 'actioned')),
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references public.profiles(id) on delete set null,
  check (reporter_id <> reported_id)
);
-- One report per message per member; one open member report per pair.
create unique index chat_reports_message_once
  on public.chat_reports(reporter_id, message_id) where message_id is not null;
create unique index chat_reports_member_open_once
  on public.chat_reports(reporter_id, reported_id) where message_id is null and status = 'open';
create index chat_reports_open_idx on public.chat_reports(created_at) where status = 'open';
create index chat_reports_reported_idx on public.chat_reports(reported_id);
alter table public.chat_reports enable row level security;
comment on table public.chat_reports is
  'Chat reports. Members use report_chat(); moderators use moderation_queue() / moderate_report().';

create table public.chat_moderation_actions (
  id uuid primary key default gen_random_uuid(),
  moderator_id uuid references public.profiles(id) on delete set null,
  member_id uuid not null references public.profiles(id) on delete cascade,
  report_id uuid references public.chat_reports(id) on delete set null,
  message_id uuid references public.messages(id) on delete set null,
  action text not null check (action in
    ('dismiss', 'remove_message', 'warn', 'mute', 'suspend', 'unmute', 'unsuspend')),
  note text check (note is null or char_length(note) <= 1000),
  muted_until timestamptz,
  created_at timestamptz not null default now()
);
create index chat_moderation_actions_member_idx
  on public.chat_moderation_actions(member_id, created_at desc);
alter table public.chat_moderation_actions enable row level security;
comment on table public.chat_moderation_actions is
  'Audit log of every chat moderation action. Service role / moderator functions only.';

-- No policies on the three tables: everything goes through the functions below.

-- ---------------------------------------------------------------------------
-- Sending rules: rules accepted, not suspended, not muted.
create function public.can_send_chat()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.profiles
    where id = (select auth.uid())
      and chat_rules_accepted_at is not null
      and chat_suspended_at is null
      and (chat_muted_until is null or chat_muted_until <= now())
  );
$$;

drop policy "members send messages as themselves" on public.messages;
create policy "members send messages as themselves" on public.messages
  for insert to authenticated
  with check (
    sender_id = (select auth.uid())
    and moderation is null
    and public.is_conversation_member(conversation_id)
    and not public.is_blocked_in_conversation(conversation_id)
    and not public.is_messaging_off_in_conversation(conversation_id)
    and public.can_send_chat()
  );

drop policy "chat members upload to their own folder" on storage.objects;
create policy "chat members upload to their own folder" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'chat-media'
    and (storage.foldername(name))[2] = (select auth.uid())::text
    and public.is_chat_folder_member((storage.foldername(name))[1])
    and not public.is_blocked_in_conversation(((storage.foldername(name))[1])::uuid)
    and not public.is_messaging_off_in_conversation(((storage.foldername(name))[1])::uuid)
    and public.can_send_chat()
  );

-- Editing: same rules, and a reported message can't be changed.
create or replace function public.edit_message(msg uuid, new_body text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  m public.messages;
  cleaned text := nullif(btrim(coalesce(new_body, '')), '');
begin
  select * into m from public.messages
  where id = msg and sender_id = (select auth.uid());
  if not found then
    raise exception 'not your message';
  end if;
  if m.deleted_at is not null then
    raise exception 'message deleted';
  end if;
  if m.moderation is not null then
    raise exception 'under_review';
  end if;
  if public.is_blocked_in_conversation(m.conversation_id) then
    raise exception 'blocked';
  end if;
  if public.is_messaging_off_in_conversation(m.conversation_id) then
    raise exception 'messages_off';
  end if;
  if not public.can_send_chat() then
    raise exception 'chat_restricted';
  end if;
  if m.kind = 'text' and cleaned is null then
    raise exception 'empty message';
  end if;
  if char_length(cleaned) > 1000 then
    raise exception 'message too long';
  end if;

  update public.messages
  set body = cleaned, edited_at = now()
  where id = msg and body is distinct from cleaned;
end;
$$;

-- ---------------------------------------------------------------------------
-- Member functions.

create function public.accept_chat_rules()
returns void
language sql security definer set search_path = ''
as $$
  update public.profiles set chat_rules_accepted_at = now()
  where id = (select auth.uid()) and chat_rules_accepted_at is null;
$$;

create function public.my_chat_status()
returns table (
  rules_accepted boolean,
  muted_until timestamptz,
  suspended boolean,
  warning_id uuid,
  warning_note text,
  warned_at timestamptz
)
language sql stable security definer set search_path = ''
as $$
  select p.chat_rules_accepted_at is not null,
         case when p.chat_muted_until > now() then p.chat_muted_until end,
         p.chat_suspended_at is not null,
         w.id, w.note, w.created_at
  from public.profiles p
  left join lateral (
    select a.id, a.note, a.created_at from public.chat_moderation_actions a
    where a.member_id = p.id and a.action = 'warn'
      and a.created_at > coalesce(p.chat_warning_seen_at, '-infinity')
    order by a.created_at desc limit 1
  ) w on true
  where p.id = (select auth.uid());
$$;

create function public.acknowledge_chat_warning()
returns void
language sql security definer set search_path = ''
as $$
  update public.profiles set chat_warning_seen_at = now() where id = (select auth.uid());
$$;

-- Report a member (msg null) or one of their messages. Returns the report id.
create function public.report_chat(member uuid, reason text, details text default null, msg uuid default null)
returns uuid
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  conv uuid;
  report uuid;
begin
  if me is null then
    raise exception 'not signed in';
  end if;
  if msg is not null then
    select m.conversation_id into conv from public.messages m
    where m.id = msg and m.sender_id = member and m.deleted_at is null
      and exists (select 1 from public.conversation_members cm
                  where cm.conversation_id = m.conversation_id and cm.user_id = me);
  else
    select c.id into conv from public.conversations c
    where c.direct_key = least(me::text, member::text) || ':' || greatest(me::text, member::text);
  end if;
  if conv is null then
    raise exception 'invalid report';
  end if;

  insert into public.chat_reports (reporter_id, reported_id, conversation_id, message_id, reason, details)
  values (me, member, conv, msg, reason, nullif(btrim(coalesce(details, '')), ''))
  on conflict do nothing
  returning id into report;

  -- Hidden until reviewed (see the header).
  if msg is not null then
    update public.messages set moderation = 'under_review'
    where id = msg and moderation is null;
  end if;
  return report;
end;
$$;

-- ---------------------------------------------------------------------------
-- Moderator functions.

create function public.moderation_queue()
returns table (
  report_id uuid,
  created_at timestamptz,
  reason text,
  details text,
  reporter_id uuid,
  reporter_name text,
  reporter_membership_id text,
  reported_id uuid,
  reported_name text,
  reported_membership_id text,
  message_id uuid,
  message_kind text,
  message_body text,
  open_reports_against_member integer,
  reported_muted_until timestamptz,
  reported_suspended boolean
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_chat_moderator() then
    raise exception 'not a moderator';
  end if;
  return query
  select r.id, r.created_at, r.reason, r.details,
         rp.id, rp.full_name, rp.membership_id,
         dp.id, dp.full_name, dp.membership_id,
         m.id, m.kind, m.body,
         (select count(distinct o.reporter_id)::int from public.chat_reports o
          where o.reported_id = r.reported_id and o.status = 'open'),
         dp.chat_muted_until, dp.chat_suspended_at is not null
  from public.chat_reports r
  join public.profiles rp on rp.id = r.reporter_id
  join public.profiles dp on dp.id = r.reported_id
  left join public.messages m on m.id = r.message_id
  where r.status = 'open'
  order by r.created_at;
end;
$$;

-- The reported message with up to 5 messages either side (member report: the
-- 10 messages before the report). Nothing else from the conversation.
create function public.moderation_report_context(report uuid)
returns table (
  message_id uuid,
  sender_id uuid,
  sender_name text,
  kind text,
  body text,
  attachment_paths text[],
  created_at timestamptz,
  deleted boolean,
  is_reported boolean
)
language plpgsql stable security definer set search_path = ''
as $$
declare
  r public.chat_reports;
  pivot timestamptz;
begin
  if not public.is_chat_moderator() then
    raise exception 'not a moderator';
  end if;
  select * into r from public.chat_reports where id = report;
  if not found then
    raise exception 'report not found';
  end if;
  select coalesce((select m.created_at from public.messages m where m.id = r.message_id), r.created_at)
  into pivot;

  return query
  with picked as (
    (select * from public.messages m
     where m.conversation_id = r.conversation_id and m.created_at < pivot
     order by m.created_at desc limit case when r.message_id is null then 10 else 5 end)
    union all
    (select * from public.messages m where m.id = r.message_id)
    union all
    (select * from public.messages m
     where r.message_id is not null
       and m.conversation_id = r.conversation_id and m.created_at > pivot
     order by m.created_at limit 5)
  )
  select p.id, p.sender_id, pr.full_name, p.kind, p.body,
         array(select a.storage_path from public.message_attachments a where a.message_id = p.id),
         p.created_at, p.deleted_at is not null, p.id = r.message_id
  from picked p
  join public.profiles pr on pr.id = p.sender_id
  order by p.created_at;
end;
$$;

-- action: 'dismiss' | 'remove_message' | 'warn' | 'mute' | 'suspend'.
-- Everything but dismiss removes the reported message (if any).
create function public.moderate_report(report uuid, action text, note text default null, mute_days integer default null)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  r public.chat_reports;
  muted_to timestamptz;
begin
  if not public.is_chat_moderator() then
    raise exception 'not a moderator';
  end if;
  if action not in ('dismiss', 'remove_message', 'warn', 'mute', 'suspend') then
    raise exception 'invalid action';
  end if;
  select * into r from public.chat_reports where id = report for update;
  if not found or r.status <> 'open' then
    raise exception 'report not open';
  end if;

  if action = 'dismiss' then
    update public.messages set moderation = null
    where id = r.message_id and moderation = 'under_review';
  elsif r.message_id is not null then
    update public.messages set moderation = 'removed', deleted_at = coalesce(deleted_at, now())
    where id = r.message_id;
  end if;

  if action = 'mute' then
    if mute_days is null or mute_days < 1 or mute_days > 365 then
      raise exception 'mute_days must be 1-365';
    end if;
    muted_to := now() + make_interval(days => mute_days);
    update public.profiles set chat_muted_until = muted_to where id = r.reported_id;
  elsif action = 'suspend' then
    update public.profiles set chat_suspended_at = now() where id = r.reported_id;
  end if;

  update public.chat_reports
  set status = case when action = 'dismiss' then 'dismissed' else 'actioned' end,
      reviewed_at = now(), reviewed_by = me
  where id = report;

  insert into public.chat_moderation_actions
    (moderator_id, member_id, report_id, message_id, action, note, muted_until)
  values (me, r.reported_id, report, r.message_id, action, nullif(btrim(coalesce(note, '')), ''), muted_to);
end;
$$;

-- action: 'unmute' | 'unsuspend'.
create function public.lift_chat_restriction(member uuid, action text, note text default null)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if not public.is_chat_moderator() then
    raise exception 'not a moderator';
  end if;
  if action = 'unmute' then
    update public.profiles set chat_muted_until = null where id = member;
  elsif action = 'unsuspend' then
    update public.profiles set chat_suspended_at = null where id = member;
  else
    raise exception 'invalid action';
  end if;
  insert into public.chat_moderation_actions (moderator_id, member_id, action, note)
  values ((select auth.uid()), member, action, nullif(btrim(coalesce(note, '')), ''));
end;
$$;

-- ---------------------------------------------------------------------------
-- Inbox: don't preview a hidden message's text.
drop function public.list_conversations();
create function public.list_conversations()
returns table (
  conversation_id uuid, member_id uuid, full_name text, membership_id text,
  member_allow_messages boolean, last_message_id uuid, last_message_kind text,
  last_message_body text, last_message_sender_id uuid, last_message_at timestamptz,
  unread_count integer, last_message_hidden boolean
)
language sql stable security definer set search_path = ''
as $$
  select c.id, p.id, p.full_name, p.membership_id, p.allow_messages,
         m.id, m.kind, case when m.moderation is null then m.body end,
         m.sender_id, m.created_at,
         (select count(*)::int from public.messages u
          where u.conversation_id = c.id
            and u.sender_id <> mine.user_id
            and u.deleted_at is null
            and u.created_at > mine.last_read_at
            and u.created_at > coalesce(mine.cleared_at, '-infinity')),
         m.moderation is not null
  from public.conversation_members mine
  join public.conversations c on c.id = mine.conversation_id
  join public.conversation_members other
    on other.conversation_id = c.id and other.user_id <> mine.user_id
  join public.profiles p on p.id = other.user_id
  left join lateral (
    select * from public.messages
    where conversation_id = c.id and deleted_at is null
      and created_at > coalesce(mine.cleared_at, '-infinity')
    order by created_at desc limit 1
  ) m on true
  where mine.user_id = (select auth.uid()) and c.kind = 'direct'
    and (m.id is not null or (mine.cleared_at is not null and mine.removed_at is null))
  order by c.last_message_at desc;
$$;

-- ---------------------------------------------------------------------------
-- Grants.
revoke all on public.chat_moderators, public.chat_reports, public.chat_moderation_actions
  from anon, authenticated;

revoke execute on function public.is_chat_moderator() from public, anon;
revoke execute on function public.can_send_chat() from public, anon;
revoke execute on function public.accept_chat_rules() from public, anon;
revoke execute on function public.my_chat_status() from public, anon;
revoke execute on function public.acknowledge_chat_warning() from public, anon;
revoke execute on function public.report_chat(uuid, text, text, uuid) from public, anon;
revoke execute on function public.moderation_queue() from public, anon;
revoke execute on function public.moderation_report_context(uuid) from public, anon;
revoke execute on function public.moderate_report(uuid, text, text, integer) from public, anon;
revoke execute on function public.lift_chat_restriction(uuid, text, text) from public, anon;
revoke execute on function public.list_conversations() from public, anon;

grant execute on function public.is_chat_moderator() to authenticated;
grant execute on function public.can_send_chat() to authenticated;
grant execute on function public.accept_chat_rules() to authenticated;
grant execute on function public.my_chat_status() to authenticated;
grant execute on function public.acknowledge_chat_warning() to authenticated;
grant execute on function public.report_chat(uuid, text, text, uuid) to authenticated;
grant execute on function public.moderation_queue() to authenticated;
grant execute on function public.moderation_report_context(uuid) to authenticated;
grant execute on function public.moderate_report(uuid, text, text, integer) to authenticated;
grant execute on function public.lift_chat_restriction(uuid, text, text) to authenticated;
grant execute on function public.list_conversations() to authenticated;
