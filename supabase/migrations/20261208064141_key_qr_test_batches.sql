-- QR codes in the admin dashboard, and test batches.
--
-- The dashboard draws each KEY's QR in the browser from its batch's QR address
-- (qr_base + '?k=' + KEY number), so admin_key_detail now returns qr_base.
--
-- Test batches: key_batches.is_test. Only a test batch may use the Supabase
-- address in its QR (for scanning end to end before the website domain
-- exists); real batches must use the website's own domain, because a printed
-- QR can never change. The check is here, not only in the dashboard.

alter table public.key_batches add column is_test boolean not null default false;
comment on column public.key_batches.is_test is
  'Test batch: not for real printing; the only kind allowed to put the Supabase address in its QR.';

drop function public.admin_generate_key_batch(int, text, text);
drop function public.admin_key_batches();

-- Owner: make a batch. Returns the codes (owners can see them again later).
create function public.admin_generate_key_batch(
  p_count int,
  p_label text,
  p_qr_base text,
  p_test boolean default false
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
  -- A printed QR can never change: only test batches may use the Supabase address.
  if not coalesce(p_test, false) and v_base ~* '\.supabase\.(co|in)(/|$)' then
    raise exception 'supabase address only for test batches';
  end if;

  -- The batch row first (keys reference it); the range is filled in after.
  insert into public.key_batches (id, label, quantity, first_key, last_key, qr_base, is_test, created_by)
  values (v_batch, btrim(p_label), p_count, '', '', v_base, coalesce(p_test, false), (select auth.uid()));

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
                             'quantity', p_count, 'first_key', v_first, 'last_key', v_last,
                             'test', coalesce(p_test, false)));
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
  is_test boolean,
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
  select b.id, b.label, b.quantity, b.first_key, b.last_key, b.qr_base, b.is_test, b.created_at,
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
                         'first_key', b.first_key, 'last_key', b.last_key,
                         'qr_base', b.qr_base, 'is_test', b.is_test) end,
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


revoke execute on function public.admin_generate_key_batch(int, text, text, boolean) from public, anon;
revoke execute on function public.admin_key_batches() from public, anon;
grant execute on function public.admin_generate_key_batch(int, text, text, boolean) to authenticated;
grant execute on function public.admin_key_batches() to authenticated;
