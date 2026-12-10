-- Introduce a Friend at sign-up. The sign-up form sends the referrer's KEY
-- number in the account metadata (referral_key); there is no session yet
-- when email confirmation is on, so the app can't call apply_referral then.
-- handle_new_user records it after creating the profile. A wrong or unknown
-- number never blocks sign-up: it is skipped, and the member can enter it
-- again on the Introduce a Friend screen (apply_referral) until their first
-- paid charge.
--
-- record_referral(user, key_number) is the shared check + insert used by both
-- (internal: not callable through the API).

create function public.record_referral(p_user uuid, p_key_number text)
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

  select k.owner_id into v_referrer
  from public.keys k
  join public.profiles p on p.id = k.owner_id
  where k.key_number = v_number
    and k.status = 'registered'
    and p.deleted_at is null;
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

create or replace function public.apply_referral(p_key_number text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not signed in';
  end if;
  return public.record_referral(auth.uid(), p_key_number);
end;
$$;

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, full_name, language)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'full_name', ''),
    coalesce(new.raw_user_meta_data ->> 'language', 'en')
  );
  -- Introduce a Friend: the KEY number given at sign-up, if any. Never
  -- blocks the sign-up.
  if coalesce(new.raw_user_meta_data ->> 'referral_key', '') <> '' then
    begin
      perform public.record_referral(new.id, new.raw_user_meta_data ->> 'referral_key');
    exception when others then
      null;
    end;
  end if;
  return new;
end;
$$;
