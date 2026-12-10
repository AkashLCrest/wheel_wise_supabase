-- public.link_checkout_referral(p_user uuid)
--
-- Internal: links an unlinked KEY checkout introduction made with the
-- member's email (first attribution wins; before their first paid charge).
--
-- Last changed in migration: 20261210045337_referral_store_rewards
-- Reference copy (as in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.link_checkout_referral(p_user uuid)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_email text;
  v_ref public.referrals%rowtype;
  v_key_at timestamptz;
begin
  select lower(u.email) into v_email from auth.users u where u.id = p_user;
  if v_email is null
     or exists (select 1 from public.referrals
                where referred_id = p_user and cancelled_at is null)
     or exists (select 1 from public.store_subscriptions where user_id = p_user) then
    return;
  end if;
  select * into v_ref
  from public.referrals r
  where r.source = 'checkout'
    and r.referred_id is null
    and r.cancelled_at is null
    and r.checkout_email = v_email
  order by r.created_at
  limit 1
  for update;
  if not found then
    return;
  end if;
  if v_ref.referrer_id = p_user then
    update public.referrals set cancelled_at = now(), cancel_reason = 'own_key'
    where id = v_ref.id;
    return;
  end if;
  select min(e.created_at) into v_key_at
  from public.key_events e
  where e.to_user = p_user and e.kind = 'registered';
  update public.referrals set referred_id = p_user, key_confirmed_at = v_key_at
  where id = v_ref.id;
end;
$$;

revoke all on function public.link_checkout_referral(uuid) from public, anon, authenticated;
