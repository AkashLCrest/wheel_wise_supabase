-- Admin dashboard accounts and roles (Phase 2 task 6, Sam: Owner + Support).
--
--   owner    full control, including administrator accounts, billing and settings.
--   support  members, KEYs, transfers, replacements, disputes and chat moderation;
--            no billing or settings.
--
-- Every administrator signs in with their own account (no shared logins). Owners
-- add administrators from the dashboard (edge function admin-users, which can
-- create the account), change roles and remove them. The last owner can't be
-- removed or demoted. Account and role changes are logged in admin_audit_log.
--
-- Replaces chat_moderators (empty): both roles may moderate chat.
-- The first owner is added once by the team in the SQL editor:
--   insert into public.admin_users (user_id, role) values ('<user id>', 'owner');

create table public.admin_users (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  role text not null check (role in ('owner', 'support')),
  created_at timestamptz not null default now(),
  created_by uuid references public.profiles(id) on delete set null
);
alter table public.admin_users enable row level security;
comment on table public.admin_users is
  'Admin dashboard accounts and their role (owner / support). Owners manage it through list_admins, set_admin_role, remove_admin and the admin-users edge function.';

create table public.admin_audit_log (
  id uuid primary key default gen_random_uuid(),
  admin_id uuid references public.profiles(id) on delete set null,
  action text not null,
  target_id uuid references public.profiles(id) on delete set null,
  details jsonb not null default '{}',
  created_at timestamptz not null default now()
);
create index admin_audit_log_created_idx on public.admin_audit_log(created_at desc);
alter table public.admin_audit_log enable row level security;
comment on table public.admin_audit_log is
  'Audit trail of administrator account and role changes (and later other admin actions). Chat moderation actions are in chat_moderation_actions.';

revoke all on public.admin_users, public.admin_audit_log from anon, authenticated;

-- ---------------------------------------------------------------------------
create function public.admin_role()
returns text
language sql stable security definer set search_path = ''
as $$
  select role from public.admin_users where user_id = (select auth.uid());
$$;

create function public.is_owner()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.admin_users
                 where user_id = (select auth.uid()) and role = 'owner');
$$;

-- Both roles moderate chat.
create or replace function public.is_chat_moderator()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.admin_users where user_id = (select auth.uid()));
$$;

drop table public.chat_moderators;

-- ---------------------------------------------------------------------------
-- Owner functions.

create function public.list_admins()
returns table (
  user_id uuid,
  email text,
  full_name text,
  role text,
  created_at timestamptz,
  added_by_name text,
  last_sign_in_at timestamptz,
  password_set boolean
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_owner() then
    raise exception 'not an owner';
  end if;
  return query
  select a.user_id, u.email::text, p.full_name, a.role, a.created_at, ab.full_name,
         u.last_sign_in_at, u.encrypted_password is not null and u.encrypted_password <> ''
  from public.admin_users a
  join public.profiles p on p.id = a.user_id
  join auth.users u on u.id = a.user_id
  left join public.profiles ab on ab.id = a.created_by
  order by a.role, p.full_name;
end;
$$;

create function public.set_admin_role(target uuid, new_role text)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  old_role text;
begin
  if not public.is_owner() then
    raise exception 'not an owner';
  end if;
  if new_role not in ('owner', 'support') then
    raise exception 'invalid role';
  end if;
  select role into old_role from public.admin_users where user_id = target for update;
  if old_role is null then
    raise exception 'not an administrator';
  end if;
  if old_role = new_role then
    return;
  end if;
  if old_role = 'owner'
     and (select count(*) from public.admin_users where role = 'owner') <= 1 then
    raise exception 'last_owner';
  end if;
  update public.admin_users set role = new_role where user_id = target;
  insert into public.admin_audit_log (admin_id, action, target_id, details)
  values ((select auth.uid()), 'admin_role_changed', target,
          jsonb_build_object('from', old_role, 'to', new_role));
end;
$$;

create function public.remove_admin(target uuid)
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  old_role text;
begin
  if not public.is_owner() then
    raise exception 'not an owner';
  end if;
  select role into old_role from public.admin_users where user_id = target for update;
  if old_role is null then
    raise exception 'not an administrator';
  end if;
  if old_role = 'owner'
     and (select count(*) from public.admin_users where role = 'owner') <= 1 then
    raise exception 'last_owner';
  end if;
  delete from public.admin_users where user_id = target;
  insert into public.admin_audit_log (admin_id, action, target_id, details)
  values ((select auth.uid()), 'admin_removed', target, jsonb_build_object('role', old_role));
end;
$$;

create function public.admin_audit_entries(max_rows integer default 100)
returns table (
  id uuid,
  created_at timestamptz,
  action text,
  details jsonb,
  admin_name text,
  target_name text,
  target_email text
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_owner() then
    raise exception 'not an owner';
  end if;
  return query
  select l.id, l.created_at, l.action, l.details, ap.full_name, tp.full_name, tu.email::text
  from public.admin_audit_log l
  left join public.profiles ap on ap.id = l.admin_id
  left join public.profiles tp on tp.id = l.target_id
  left join auth.users tu on tu.id = l.target_id
  order by l.created_at desc
  limit least(greatest(coalesce(max_rows, 100), 1), 500);
end;
$$;

-- For the admin-users edge function (service role only): the account id for
-- an email, or null.
create function public.find_user_id_by_email(lookup text)
returns uuid
language sql stable security definer set search_path = ''
as $$
  select id from auth.users where lower(email) = lower(btrim(lookup)) limit 1;
$$;

-- ---------------------------------------------------------------------------
-- Grants.
revoke execute on function public.admin_role() from public, anon;
revoke execute on function public.is_owner() from public, anon;
revoke execute on function public.list_admins() from public, anon;
revoke execute on function public.set_admin_role(uuid, text) from public, anon;
revoke execute on function public.remove_admin(uuid) from public, anon;
revoke execute on function public.admin_audit_entries(integer) from public, anon;
revoke execute on function public.find_user_id_by_email(text) from public, anon, authenticated;

grant execute on function public.admin_role() to authenticated;
grant execute on function public.is_owner() to authenticated;
grant execute on function public.list_admins() to authenticated;
grant execute on function public.set_admin_role(uuid, text) to authenticated;
grant execute on function public.remove_admin(uuid) to authenticated;
grant execute on function public.admin_audit_entries(integer) to authenticated;
grant execute on function public.find_user_id_by_email(text) to service_role;
