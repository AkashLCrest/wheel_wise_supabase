-- KEYs in the admin dashboard (WheelUI_Web /admin → KEYs).
--
--   Owner:   generate a batch of KEYs (admin_generate_key_batch). The plain
--            registration codes are returned once, for the printer's CSV, and
--            never stored (only bcrypt hashes, as before). Each batch is
--            recorded in key_batches and logged in admin_audit_log.
--   Owner + Support: list batches with their status counts
--            (admin_key_batches), look up KEYs by number or member
--            (admin_find_keys), and see one KEY with its history
--            (admin_key_detail).
--
-- A batch is capped at 250 KEYs so the bcrypt hashing finishes well inside the
-- API's 8-second statement limit (~19 ms per KEY); bigger print runs are made
-- as several batches.

create table public.key_batches (
  id uuid primary key default gen_random_uuid(),
  label text not null check (char_length(btrim(label)) between 1 and 100),
  quantity int not null check (quantity between 1 and 250),
  first_key text not null,
  last_key text not null,
  qr_base text not null,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.key_batches enable row level security;
revoke all on public.key_batches from anon, authenticated;
comment on table public.key_batches is
  'Each batch of KEYs generated from the admin dashboard (codes are never stored).';

alter table public.keys add column batch_id uuid references public.key_batches(id);
create index keys_batch_idx on public.keys(batch_id);

create function public.is_admin()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.admin_users where user_id = (select auth.uid()));
$$;

-- Owner: make a batch. Returns the codes once (for the printer CSV).
create function public.admin_generate_key_batch(
  p_count int,
  p_label text,
  p_qr_base text default 'https://xgujbqsqipsuiibsmcvy.supabase.co/functions/v1/qr'
)
returns table (key_number text, registration_code text, qr_url text)
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_batch uuid := gen_random_uuid();
  v_first text;
  v_last text;
  v_base text := btrim(coalesce(p_qr_base, ''));
  rec record;
begin
  if not public.is_owner() then
    raise exception 'not an owner';
  end if;
  if p_count is null or p_count < 1 or p_count > 250 then
    raise exception 'count must be between 1 and 250';
  end if;
  if char_length(btrim(coalesce(p_label, ''))) not between 1 and 100 then
    raise exception 'label required';
  end if;
  if v_base !~ '^https://[^\s?#]+$' then
    raise exception 'qr address must start with https:// and have no ? or #';
  end if;

  -- The batch row first (keys reference it); the range is filled in after.
  insert into public.key_batches (id, label, quantity, first_key, last_key, qr_base, created_by)
  values (v_batch, btrim(p_label), p_count, '', '', v_base, (select auth.uid()));

  -- One statement per KEY, so each update sees the row generate_keys inserted.
  for rec in select * from public.generate_keys(p_count, v_base) loop
    update public.keys k set batch_id = v_batch where k.key_number = rec.key_number;
    key_number := rec.key_number;
    registration_code := rec.registration_code;
    qr_url := rec.qr_url;
    return next;
  end loop;

  select min(k.key_number), max(k.key_number) into v_first, v_last
  from public.keys k where k.batch_id = v_batch;
  update public.key_batches set first_key = v_first, last_key = v_last where id = v_batch;

  insert into public.admin_audit_log (admin_id, action, details)
  values ((select auth.uid()), 'keys_generated',
          jsonb_build_object('batch_id', v_batch, 'label', btrim(p_label),
                             'quantity', p_count, 'first_key', v_first, 'last_key', v_last));
end;
$$;

-- Owner + Support: batches, newest first, with how many KEYs are in each state.
create function public.admin_key_batches()
returns table (
  batch_id uuid,
  label text,
  quantity int,
  first_key text,
  last_key text,
  qr_base text,
  created_at timestamptz,
  created_by_name text,
  unregistered int,
  registered int,
  replaced int
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  return query
  select b.id, b.label, b.quantity, b.first_key, b.last_key, b.qr_base, b.created_at,
         p.full_name,
         count(*) filter (where k.status = 'unregistered')::int,
         count(*) filter (where k.status = 'registered')::int,
         count(*) filter (where k.status = 'replaced')::int
  from public.key_batches b
  left join public.profiles p on p.id = b.created_by
  left join public.keys k on k.batch_id = b.id
  group by b.id, p.full_name
  order by b.created_at desc;
end;
$$;

-- Owner + Support: up to 50 KEYs matching a KEY number (or part of one), or a
-- holder's email, name or membership ID.
create function public.admin_find_keys(p_query text)
returns table (
  key_number text,
  status text,
  owner_id uuid,
  owner_name text,
  owner_email text,
  owner_membership_id text,
  registered_at timestamptz,
  transfer_open boolean,
  batch_label text,
  created_at timestamptz
)
language plpgsql stable security definer set search_path = ''
as $$
declare
  q text := btrim(coalesce(p_query, ''));
  key_q text := upper(regexp_replace(q, '[^A-Za-z0-9]', '', 'g'));
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  if char_length(q) < 2 then
    raise exception 'query too short';
  end if;
  return query
  select k.key_number, k.status, k.owner_id, p.full_name, u.email::text, p.membership_id,
         k.registered_at,
         k.transfer_code_hash is not null and k.transfer_expires_at > now(),
         b.label, k.created_at
  from public.keys k
  left join public.profiles p on p.id = k.owner_id
  left join auth.users u on u.id = k.owner_id
  left join public.key_batches b on b.id = k.batch_id
  where (key_q <> '' and k.key_number like '%' || key_q || '%')
     or (k.owner_id is not null and (
           u.email ilike '%' || q || '%'
        or p.full_name ilike '%' || q || '%'
        or p.membership_id ilike '%' || q || '%'))
  order by k.key_number
  limit 50;
end;
$$;

-- Owner + Support: one KEY and its full history (as JSON, newest event first).
create function public.admin_key_detail(p_key_number text)
returns jsonb
language plpgsql stable security definer set search_path = ''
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
    'replaces', (select o.key_number from public.keys o where o.replaced_by = k.key_number limit 1),
    'transfer_open', k.transfer_code_hash is not null and k.transfer_expires_at > now(),
    'transfer_expires_at', case when k.transfer_expires_at > now() then k.transfer_expires_at end,
    'batch', case when b.id is null then null else
      jsonb_build_object('label', b.label, 'created_at', b.created_at,
                         'first_key', b.first_key, 'last_key', b.last_key) end,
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
  return result; -- null when no such KEY
end;
$$;

revoke execute on function public.is_admin() from public, anon;
revoke execute on function public.admin_generate_key_batch(int, text, text) from public, anon;
revoke execute on function public.admin_key_batches() from public, anon;
revoke execute on function public.admin_find_keys(text) from public, anon;
revoke execute on function public.admin_key_detail(text) from public, anon;
grant execute on function public.is_admin() to authenticated;
grant execute on function public.admin_generate_key_batch(int, text, text) to authenticated;
grant execute on function public.admin_key_batches() to authenticated;
grant execute on function public.admin_find_keys(text) to authenticated;
grant execute on function public.admin_key_detail(text) to authenticated;
