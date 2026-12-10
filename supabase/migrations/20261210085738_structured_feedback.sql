-- Structured feedback (Sam, Dec 2026). The Feedback screen becomes one optional,
-- structured survey: ease of the APP and the KEY, time to the "Aha!" moment,
-- understanding of the observation method, educational benefit, edition used,
-- practice or real money, a voluntarily reported outcome, time and spend, and
-- suggestions. Every answer is optional (at least one must be given), the
-- money answers are ranges with "prefer not to say", and new rows need the
-- member's consent to anonymised, aggregated use. Open to any signed-in user.
--
-- Rows sent before this change (topic + rating + message) are kept: topic and
-- rating become optional, message now holds the suggestions text.
--
--   admin_feedback(status)            Owner + Support: answers, newest first
--       (latest 2000), WITHOUT who sent them (anonymised).
--   admin_set_feedback_status(id, s)  Owner + Support: new / reviewed / closed.

alter table public.feedback
  alter column topic drop not null,
  alter column rating drop not null,
  alter column message drop not null,
  drop constraint if exists feedback_message_check,
  add constraint feedback_message_check
    check (message is null or (char_length(btrim(message)) > 0 and char_length(message) <= 2000)),
  add column app_ease smallint check (app_ease between 1 and 5),
  add column key_used boolean,
  add column key_ease smallint check (key_ease between 1 and 5),
  add column aha_time text check (aha_time in ('first_session', 'first_day', 'first_week', 'longer', 'not_yet')),
  add column method_understanding smallint check (method_understanding between 1 and 5),
  add column educational_benefit smallint check (educational_benefit between 1 and 5),
  add column editions text[] check (editions <@ array['european', 'american', 'triple_zero']::text[]),
  add column play_type text check (play_type in ('practice', 'real_money', 'both', 'prefer_not')),
  add column outcome text check (outcome in ('gain', 'loss', 'break_even', 'prefer_not')),
  add column time_spent text check (time_spent in ('under_5h', '5_20h', '20_50h', 'over_50h', 'prefer_not')),
  add column spend text check (spend in ('none', 'under_100', '100_500', '500_2000', 'over_2000', 'prefer_not')),
  add column consent_at timestamptz,
  -- A KEY rating only when the KEY was used; an outcome only for real-money play.
  add constraint feedback_key_ease_needs_key check (key_ease is null or key_used is true),
  add constraint feedback_outcome_needs_real_money check (outcome is null or play_type in ('real_money', 'both')),
  -- Structured rows (no old topic) need consent and at least one answer.
  add constraint feedback_structured_consent check (topic is not null or consent_at is not null),
  add constraint feedback_structured_answer check (
    topic is not null or num_nonnulls(
      app_ease, key_used, aha_time, method_understanding, educational_benefit,
      nullif(editions, '{}'), play_type, time_spent, spend, message) > 0);

comment on table public.feedback is
  'Structured feedback from the app (any signed-in user). Users only insert their own rows; the team reads them anonymised through admin_feedback(). Rows with a topic are from the older simple form.';
comment on column public.feedback.topic is 'Older simple form only (bug / idea / wheel / teaching / other). Null for structured feedback.';
comment on column public.feedback.rating is 'Older simple form only: how helpful the app is so far, 1-5.';
comment on column public.feedback.message is 'Suggestions for future improvements (older rows: the free-text message).';
comment on column public.feedback.app_ease is 'Ease of understanding the APP, 1-5.';
comment on column public.feedback.key_used is 'Has used the physical KEY. false = has not used one yet.';
comment on column public.feedback.key_ease is 'Ease of navigating and using the KEY, 1-5 (only when key_used).';
comment on column public.feedback.aha_time is 'Time to the "Aha!" moment: first_session, first_day, first_week, longer, not_yet.';
comment on column public.feedback.method_understanding is 'Understanding of the observation method, 1-5.';
comment on column public.feedback.educational_benefit is 'Perceived educational benefit, 1-5.';
comment on column public.feedback.editions is 'Wheel editions used: european, american, triple_zero.';
comment on column public.feedback.play_type is 'practice, real_money, both or prefer_not.';
comment on column public.feedback.outcome is 'Voluntarily reported outcome (real-money play only): gain, loss, break_even, prefer_not.';
comment on column public.feedback.time_spent is 'Time put into the reported experience: under_5h, 5_20h, 20_50h, over_50h, prefer_not.';
comment on column public.feedback.spend is 'Money spent on the reported experience, US$ or equivalent: none, under_100, 100_500, 500_2000, over_2000, prefer_not.';
comment on column public.feedback.consent_at is 'When the user agreed that their answers may be used anonymised and aggregated.';

-- ---------------------------------------------------------------------------
create function public.admin_feedback(p_status text default 'new')
returns table (
  id uuid, created_at timestamptz, status text, language text, platform text,
  topic text, rating smallint, message text,
  app_ease smallint, key_used boolean, key_ease smallint, aha_time text,
  method_understanding smallint, educational_benefit smallint, editions text[],
  play_type text, outcome text, time_spent text, spend text
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  return query
  select f.id, f.created_at, f.status, f.language, f.platform,
    f.topic, f.rating, f.message,
    f.app_ease, f.key_used, f.key_ease, f.aha_time,
    f.method_understanding, f.educational_benefit, f.editions,
    f.play_type, f.outcome, f.time_spent, f.spend
  from public.feedback f
  where coalesce(p_status, 'all') = 'all' or f.status = p_status
  order by f.created_at desc
  limit 2000;
end;
$$;

create function public.admin_set_feedback_status(p_feedback uuid, p_status text)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  if p_status not in ('new', 'reviewed', 'closed') then
    raise exception 'Unknown status.';
  end if;
  update public.feedback set status = p_status where id = p_feedback;
  if not found then
    raise exception 'Feedback not found.';
  end if;
end;
$$;

revoke all on function public.admin_feedback(text), public.admin_set_feedback_status(uuid, text) from public, anon;
grant execute on function public.admin_feedback(text), public.admin_set_feedback_status(uuid, text) to authenticated;
