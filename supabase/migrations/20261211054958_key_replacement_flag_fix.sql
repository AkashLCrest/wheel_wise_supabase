-- Fix for key_replacement_flag: admin_find_keys('flagged') referred to an
-- unnamed subquery column. Filter on the count directly instead.

create or replace function public.admin_find_keys(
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
  where (p_status is null
         or (p_status = 'flagged' and r.n >= 2)
         or k.status = p_status)
    and (q = ''
      or (key_q <> '' and k.key_number like '%' || key_q || '%')
      or (k.owner_id is not null and (
            u.email ilike '%' || q || '%'
         or p.full_name ilike '%' || q || '%'
         or p.membership_id ilike '%' || q || '%')))
  order by k.key_number desc
  limit least(greatest(coalesce(p_max_rows, 200), 1), 1000);
end;
$$;
