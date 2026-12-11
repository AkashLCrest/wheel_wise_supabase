-- Flag repeated KEY replacements for review (CREST response to Sam, item 4:
-- "Unusual repeated replacements on one account are flagged for review").
--
-- A member is flagged when they reported 2 or more KEYs lost or damaged in the
-- last 12 months. Free replacements of defective KEYs (issued by an
-- administrator) don't count. The flag is for review only: it blocks nothing.
--   * key_replacements_12m(user): the count (internal).
--   * admin_find_keys(): new columns owner_replacements + owner_flagged, and
--     p_status 'flagged' lists the KEYs of flagged members.
--   * admin_key_detail(): owner.replacements + owner.flagged.

-- 1. The count ---------------------------------------------------------------------

create function public.key_replacements_12m(p_user uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::integer
  from public.key_events e
  where e.from_user = p_user
    and e.kind = 'replaced'
    and e.created_at > now() - interval '12 months'
    and e.reason not like 'defective%';
$$;

comment on function public.key_replacements_12m(uuid) is
  'KEYs the member reported lost or damaged in the last 12 months (defective KEYs replaced by an administrator are not counted). 2 or more = flagged for review.';

revoke all on function public.key_replacements_12m(uuid) from public, anon, authenticated;

create index if not exists key_events_replaced_by_user
  on public.key_events (from_user, created_at) where kind = 'replaced';

-- 2. KEY list ------------------------------------------------------------------------

drop function public.admin_find_keys(text, text, integer);

create function public.admin_find_keys(
  p_query text default '',
  p_status text default null,
  p_max_rows integer default 200
)
returns table(
  key_number text, status text, owner_id uuid, owner_name text, owner_email text,
  owner_membership_id text, registered_at timestamptz, transfer_open boolean,
  batch_label text, created_at timestamptz, code_stored boolean,
  owner_replacements integer, owner_flagged boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  q text := btrim(coalesce(p_query, ''));
  key_q text := upper(regexp_replace(q, '[^A-Za-z0-9]', '', 'g'));
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  if p_status is not null and p_status not in ('unregistered', 'registered', 'replaced', 'flagged') then
    raise exception 'invalid status';
  end if;
  return query
  select x.* from (
    select k.key_number, k.status, k.owner_id, p.full_name, u.email::text, p.membership_id,
           k.registered_at,
           k.transfer_code_hash is not null and k.transfer_expires_at > now(),
           b.label, k.created_at,
           k.code_encrypted is not null,
           r.n,
           r.n >= 2
    from public.keys k
    left join public.profiles p on p.id = k.owner_id
    left join auth.users u on u.id = k.owner_id
    left join public.key_batches b on b.id = k.batch_id
    cross join lateral (
      select case when k.owner_id is null then 0
                  else public.key_replacements_12m(k.owner_id) end as n
    ) r
    where (p_status is null or p_status = 'flagged' or k.status = p_status)
      and (q = ''
        or (key_q <> '' and k.key_number like '%' || key_q || '%')
        or (k.owner_id is not null and (
              u.email ilike '%' || q || '%'
           or p.full_name ilike '%' || q || '%'
           or p.membership_id ilike '%' || q || '%')))
  ) x
  where p_status is distinct from 'flagged' or x.owner_flagged
  order by x.key_number desc
  limit least(greatest(coalesce(p_max_rows, 200), 1), 1000);
end;
$$;

revoke all on function public.admin_find_keys(text, text, integer) from public, anon;
grant execute on function public.admin_find_keys(text, text, integer) to authenticated;

-- 3. One KEY --------------------------------------------------------------------------

create or replace function public.admin_key_detail(p_key_number text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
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
    'reactivates_at', case when k.status = 'replaced'
      then k.replaced_at + public.key_reactivate_after() end,
    'replaces', (select o.key_number from public.keys o where o.replaced_by = k.key_number limit 1),
    'transfer_open', k.transfer_code_hash is not null and k.transfer_expires_at > now(),
    'transfer_expires_at', case when k.transfer_expires_at > now() then k.transfer_expires_at end,
    'code_stored', k.code_encrypted is not null,
    'batch', case when b.id is null then null else
      jsonb_build_object('label', b.label, 'created_at', b.created_at,
                         'first_key', b.first_key, 'last_key', b.last_key,
                         'qr_base', b.qr_base, 'is_test', b.is_test) end,
    'owner', case when k.owner_id is null then null else
      jsonb_build_object('id', k.owner_id, 'name', p.full_name, 'email', u.email,
                         'membership_id', p.membership_id,
                         'deleted', p.deleted_at is not null,
                         'replacements', public.key_replacements_12m(k.owner_id),
                         'flagged', public.key_replacements_12m(k.owner_id) >= 2) end,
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
  return result;
end;
$$;
