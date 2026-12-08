-- Languages added without an app release (A14). The app ships English and
-- French; any other language (or a fix to a bundled one) is a row here. The
-- app downloads enabled rows at start-up, keeps a copy on the phone for
-- offline use, and lists them in the language picker.
--
-- * code      BCP-47 language tag, e.g. es, de, pt-BR
-- * name      the language's own name, shown in the picker (Español)
-- * catalog   translations in the same shape as the app's en.json; keys left
--             out fall back to English, so a partial catalog is fine
-- * enabled   off = draft, not sent to the app yet
create table public.app_languages (
  code       text primary key
             check (code ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$'),
  name       text not null check (char_length(name) between 1 and 40),
  catalog    jsonb not null default '{}'::jsonb
             check (jsonb_typeof(catalog) = 'object'),
  enabled    boolean not null default false,
  updated_at timestamptz not null default now()
);

comment on table public.app_languages is
  'Translations the app downloads at start-up, so a language can be added or corrected without an app release.';
comment on column public.app_languages.code is 'BCP-47 language tag (es, de, pt-BR).';
comment on column public.app_languages.name is 'The language''s own name, shown in the language picker (Español).';
comment on column public.app_languages.catalog is
  'Translations in the shape of the app''s en.json. Missing keys fall back to English.';
comment on column public.app_languages.enabled is 'Off = draft: the app does not download it.';

create trigger app_languages_set_updated_at
  before update on public.app_languages
  for each row execute function public.set_updated_at();

alter table public.app_languages enable row level security;

-- Anyone can read enabled languages (the sign-up screen needs them before
-- sign-in). Only the team (dashboard / service role) adds or changes them.
create policy "Anyone can read enabled languages" on public.app_languages
  for select to anon, authenticated
  using (enabled);

revoke all on public.app_languages from anon, authenticated;
grant select on public.app_languages to anon, authenticated;
