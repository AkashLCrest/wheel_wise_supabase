-- Members' chat: a moderator's action reaches the member's app at once.
--   * profiles joins the realtime publication. Members can read only their own
--     row (RLS), so each app hears only about its own profile: a mute,
--     suspension or lift changes it, and the app reloads my_chat_status().
--   * a warning doesn't change any profile column, so moderate_report touches
--     the member's profile (updated_at) to send the same signal.

alter publication supabase_realtime add table public.profiles;

create or replace function public.moderate_report(report uuid, action text, note text default null, mute_days integer default null)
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
  elsif action = 'warn' then
    -- No column changes; this only tells the member's app (see the header).
    update public.profiles set updated_at = now() where id = r.reported_id;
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
