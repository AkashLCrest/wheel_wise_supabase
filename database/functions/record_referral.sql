-- public.record_referral(p_user uuid, p_key_number text)
--
-- Internal: Introduce a Friend check + insert, shared by apply_referral (APP)
-- and handle_new_user (KEY number given at sign-up). Returns applied |
-- invalid_format | not_found | own_key | already_referred | too_late.
--
-- Created in migration: 20261208114025_referral_at_signup
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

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

-- Only the database runs this (no one may call it through the API).
revoke all on function public.record_referral(uuid, text) from public, anon, authenticated;
