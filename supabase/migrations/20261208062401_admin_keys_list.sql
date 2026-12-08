-- KEYs page lists every KEY by default (newest first), with an optional status
-- filter; the search text narrows it. Replaces admin_find_keys(text), which
-- returned nothing until something was searched.

drop function public.admin_find_keys(text);

-- Owner + Support: KEYs matching an optional search (KEY number or part of one,
-- or the holder's email, name or membership ID) and status, newest first.
create function public.admin_find_keys(
  p_query text default '',
  p_status text default null,
  p_max_rows int default 200
)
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
  if p_status is not null and p_status not in ('unregistered', 'registered', 'replaced') then
    raise exception 'invalid status';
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
  where (p_status is null or k.status = p_status)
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

revoke execute on function public.admin_find_keys(text, text, int) from public, anon;
grant execute on function public.admin_find_keys(text, text, int) to authenticated;
