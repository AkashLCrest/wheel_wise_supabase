-- Chat moderation screens in the admin dashboard (WheelUI_Web /admin).
-- Adds what the screens read beyond chat_moderation:
--   * moderation_restricted_members(): members muted or suspended now.
--   * moderation_action_log(): the audit trail, newest first.
--   * moderators may open photos / videos shown in a report's context
--     (the reported message ± 5), and nothing else in chat-media.

create function public.moderation_restricted_members()
returns table (
  member_id uuid,
  full_name text,
  membership_id text,
  muted_until timestamptz,
  suspended_at timestamptz
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_chat_moderator() then
    raise exception 'not a moderator';
  end if;
  return query
  select p.id, p.full_name, p.membership_id,
         case when p.chat_muted_until > now() then p.chat_muted_until end,
         p.chat_suspended_at
  from public.profiles p
  where p.chat_suspended_at is not null or p.chat_muted_until > now()
  order by coalesce(p.chat_suspended_at, p.chat_muted_until) desc;
end;
$$;

create function public.moderation_action_log(max_rows integer default 200)
returns table (
  action_id uuid,
  created_at timestamptz,
  action text,
  note text,
  muted_until timestamptz,
  moderator_name text,
  member_id uuid,
  member_name text,
  member_membership_id text,
  report_id uuid,
  report_reason text
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_chat_moderator() then
    raise exception 'not a moderator';
  end if;
  return query
  select a.id, a.created_at, a.action, a.note, a.muted_until,
         mp.full_name, a.member_id, p.full_name, p.membership_id,
         a.report_id, r.reason
  from public.chat_moderation_actions a
  join public.profiles p on p.id = a.member_id
  left join public.profiles mp on mp.id = a.moderator_id
  left join public.chat_reports r on r.id = a.report_id
  order by a.created_at desc
  limit least(greatest(coalesce(max_rows, 200), 1), 1000);
end;
$$;

-- True when the file belongs to a message in the context of a report in that
-- conversation (path: <conversation_id>/<sender_id>/<file>).
create function public.moderator_can_view_chat_file(path text)
returns boolean
language plpgsql stable security definer set search_path = ''
as $$
declare
  conv uuid;
begin
  if not public.is_chat_moderator() then
    return false;
  end if;
  begin
    conv := (storage.foldername(path))[1]::uuid;
  exception when others then
    return false;
  end;
  return exists (
    select 1
    from public.chat_reports r,
         lateral public.moderation_report_context(r.id) c
    where r.conversation_id = conv
      and path = any(c.attachment_paths)
  );
end;
$$;

create policy "moderators read reported chat files" on storage.objects
  for select to authenticated using (
    bucket_id = 'chat-media'
    and public.moderator_can_view_chat_file(name)
  );

revoke execute on function public.moderation_restricted_members() from public, anon;
revoke execute on function public.moderation_action_log(integer) from public, anon;
revoke execute on function public.moderator_can_view_chat_file(text) from public, anon;
grant execute on function public.moderation_restricted_members() to authenticated;
grant execute on function public.moderation_action_log(integer) to authenticated;
grant execute on function public.moderator_can_view_chat_file(text) to authenticated;
