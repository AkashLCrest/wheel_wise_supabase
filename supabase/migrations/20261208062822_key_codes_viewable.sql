-- Owners can see KEY registration codes in the admin dashboard; Support can't.
--
-- Each new KEY's code is now also stored encrypted (pgp_sym_encrypt) with a key
-- kept in Supabase Vault ('key_code_secret', created here with a random value;
-- it is never in this file or in a table). code_hash stays as before: members
-- are still checked against the hash, so registration doesn't change.
--
-- KEYs made before this migration only have the hash: their codes can't be
-- shown.
--
-- Every reveal (one KEY, or a batch's CSV) is recorded in admin_audit_log.
-- Losing the Vault secret makes the stored codes unreadable (registration
-- still works); it is included in the database backups.

select vault.create_secret(
  encode(extensions.gen_random_bytes(32), 'hex'),
  'key_code_secret',
  'Encrypts KEY registration codes so owners can view them in the admin dashboard.'
);

alter table public.keys add column code_encrypted bytea;
comment on column public.keys.code_encrypted is
  'Registration code encrypted with the Vault secret key_code_secret (owners only, via admin_reveal_key_code). Null for KEYs made before 8 Dec 2026.';

create function public.key_code_secret()
returns text
language sql stable security definer set search_path = ''
as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'key_code_secret';
$$;
revoke all on function public.key_code_secret() from public, anon, authenticated;

-- Same as before, plus the encrypted copy of each code.
create or replace function public.generate_keys(
  p_count int,
  p_qr_base text default 'https://xgujbqsqipsuiibsmcvy.supabase.co/functions/v1/qr'
)
returns table (key_number text, registration_code text, qr_url text)
language plpgsql
volatile
set search_path to ''
as $$
declare
  v_number text;
  v_code text;
  v_secret text := public.key_code_secret();
begin
  if p_count is null or p_count < 1 or p_count > 10000 then
    raise exception 'count must be between 1 and 10000';
  end if;
  if v_secret is null then
    raise exception 'key_code_secret missing from Vault';
  end if;
  for i in 1..p_count loop
    v_number := 'WK' || nextval('public.key_number_seq')::text;
    v_code := public.random_digits(12);
    insert into public.keys (key_number, code_hash, code_encrypted)
    values (v_number,
            extensions.crypt(v_code, extensions.gen_salt('bf', 8)),
            extensions.pgp_sym_encrypt(v_code, v_secret));
    key_number := v_number;
    registration_code := public.format_key_code(v_code);
    qr_url := p_qr_base || '?k=' || v_number;
    return next;
  end loop;
end;
$$;
revoke all on function public.generate_keys(int, text) from public, anon, authenticated;

-- Owner: one KEY's code ('1234 5678 9012'), or null when it wasn't stored.
create function public.admin_reveal_key_code(p_key_number text)
returns text
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_number text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  v_encrypted bytea;
begin
  if not public.is_owner() then
    raise exception 'not an owner';
  end if;
  select k.code_encrypted into v_encrypted from public.keys k where k.key_number = v_number;
  if v_encrypted is null then
    return null;
  end if;
  insert into public.admin_audit_log (admin_id, action, details)
  values ((select auth.uid()), 'key_code_viewed', jsonb_build_object('key_number', v_number));
  return public.format_key_code(
    extensions.pgp_sym_decrypt(v_encrypted, public.key_code_secret()));
end;
$$;

-- Owner: every stored code in a batch, for downloading the printer CSV again.
create function public.admin_batch_codes(p_batch uuid)
returns table (key_number text, registration_code text, qr_url text)
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_secret text := public.key_code_secret();
  v_label text;
begin
  if not public.is_owner() then
    raise exception 'not an owner';
  end if;
  select b.label into v_label from public.key_batches b where b.id = p_batch;
  if v_label is null then
    raise exception 'no such batch';
  end if;
  insert into public.admin_audit_log (admin_id, action, details)
  values ((select auth.uid()), 'key_codes_exported',
          jsonb_build_object('batch_id', p_batch, 'label', v_label));
  return query
  select k.key_number,
         case when k.code_encrypted is null then null
              else public.format_key_code(extensions.pgp_sym_decrypt(k.code_encrypted, v_secret)) end,
         b.qr_base || '?k=' || k.key_number
  from public.keys k
  join public.key_batches b on b.id = k.batch_id
  where k.batch_id = p_batch
  order by k.key_number;
end;
$$;

-- The KEY list and detail say whether a code can be shown.
drop function public.admin_find_keys(text, text, int);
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
  created_at timestamptz,
  code_stored boolean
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
         b.label, k.created_at,
         k.code_encrypted is not null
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

create or replace function public.admin_key_detail(p_key_number text)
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
    'code_stored', k.code_encrypted is not null,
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
  return result;
end;
$$;

revoke execute on function public.admin_reveal_key_code(text) from public, anon;
revoke execute on function public.admin_batch_codes(uuid) from public, anon;
revoke execute on function public.admin_find_keys(text, text, int) from public, anon;
grant execute on function public.admin_reveal_key_code(text) to authenticated;
grant execute on function public.admin_batch_codes(uuid) to authenticated;
grant execute on function public.admin_find_keys(text, text, int) to authenticated;
