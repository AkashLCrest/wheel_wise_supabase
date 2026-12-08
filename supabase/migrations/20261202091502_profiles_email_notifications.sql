-- Email notification preference, switched on and off in the app (Profile,
-- next to Chat notifications). On by default.
alter table public.profiles
  add column email_notifications boolean not null default true;
grant update (email_notifications) on public.profiles to authenticated;

comment on column public.profiles.email_notifications is
  'Off = no notification emails for this member.';
