-- Lost or damaged KEY: the old KEY number still works for referrals for 90
-- days (Sam approved the replacement procedure, Dec 2026).
--
-- A replaced KEY (status 'replaced': lost, damaged or defective) loses its
-- registration and privileges, but for 90 days after replaced_at its number
-- is still accepted as a referrer's KEY number, at APP registration
-- (record_referral) and at KEY checkout (record_checkout_referral). The
-- introduction is credited to the member who held it (keys.owner_id is kept on
-- a replaced KEY). After 90 days the number answers not_found.
--
-- Replacement never touches the member's subscription, referrals or
-- free months: those belong to the account, not the KEY.

-- 1. Who a KEY number refers for ------------------------------------------------

create function public.referral_key_owner(p_key_number text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select k.owner_id
  from public.keys k
  join public.profiles p on p.id = k.owner_id
  where k.key_number = p_key_number
    and p.deleted_at is null
    and (k.status = 'registered'
         or (k.status = 'replaced' and k.replaced_at > now() - interval '90 days'));
$$;

comment on function public.referral_key_owner(text) is
  'The member a KEY number refers for: the holder of a registered KEY, or of a KEY replaced less than 90 days ago. Null if none (or the account is deleted).';

revoke all on function public.referral_key_owner(text) from public, anon, authenticated;

-- 2. APP registration ------------------------------------------------------------

create or replace function public.record_referral(p_user uuid, p_key_number text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_number text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  v_referrer uuid;
  v_key_at timestamptz;
begin
  if v_number !~ '^WK[0-9]{6,}$' then
    return 'invalid_format';
  end if;

  -- One referrer per member. Lock the member's profile against a parallel call.
  perform 1 from public.profiles where id = p_user for update;
  if exists (select 1 from public.referrals
             where referred_id = p_user and cancelled_at is null) then
    return 'already_referred';
  end if;
  -- Only before the member's first paid charge (it is a registration step).
  if exists (select 1 from public.store_subscriptions where user_id = p_user) then
    return 'too_late';
  end if;

  -- Registered KEY, or one replaced less than 90 days ago.
  v_referrer := public.referral_key_owner(v_number);
  if v_referrer is null then
    return 'not_found';
  end if;
  if v_referrer = p_user then
    return 'own_key';
  end if;

  -- A KEY the member registered before entering the number still counts.
  select min(e.created_at) into v_key_at
  from public.key_events e
  where e.to_user = p_user and e.kind = 'registered';

  insert into public.referrals (referrer_id, referrer_key_number, referred_id, key_confirmed_at)
  values (v_referrer, v_number, p_user, v_key_at);
  return 'applied';
end;
$$;

revoke all on function public.record_referral(uuid, text) from public, anon, authenticated;

-- 3. KEY checkout ------------------------------------------------------------------

create or replace function public.record_checkout_referral(
  p_checkout_ref text, p_email text, p_key_number text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_number text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  v_order text := nullif(btrim(coalesce(p_checkout_ref, '')), '');
  v_email text := lower(nullif(btrim(coalesce(p_email, '')), ''));
  v_referrer uuid;
  v_buyer uuid;
begin
  if v_order is null or char_length(v_order) > 200
     or v_email is null or v_email !~ '^[^@\s]+@[^@\s]+$' then
    return 'invalid_order';
  end if;
  if v_number !~ '^WK[0-9]{6,}$' then
    return 'invalid_format';
  end if;
  if exists (select 1 from public.referrals where checkout_ref = v_order) then
    return 'duplicate';
  end if;
  -- Registered KEY, or one replaced less than 90 days ago.
  v_referrer := public.referral_key_owner(v_number);
  if v_referrer is null then
    return 'not_found';
  end if;
  -- The buyer may already have an account.
  select u.id into v_buyer from auth.users u where lower(u.email) = v_email;
  if v_buyer = v_referrer then
    return 'own_key';
  end if;

  insert into public.referrals (referrer_id, referrer_key_number, source, checkout_ref, checkout_email)
  values (v_referrer, v_number, 'checkout', v_order, v_email);

  if v_buyer is not null then
    perform public.link_checkout_referral(v_buyer);
  end if;
  return 'applied';
end;
$$;

revoke all on function public.record_checkout_referral(text, text, text) from public, anon, authenticated;
grant execute on function public.record_checkout_referral(text, text, text) to service_role;
