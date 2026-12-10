-- public.referral_mark_applied(p_referral uuid, p_platform text, p_ref text)
--
-- Service role: marks an earned month applied in a store (Google job, Apple
-- trigger) and sends the referrer the "free month added" push. False when it
-- was already applied, cancelled or not earned.
--
-- Last changed in migration: 20261210045337_referral_store_rewards
-- Reference copy (as in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.referral_mark_applied(p_referral uuid, p_platform text, p_ref text)
returns boolean
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_referrer uuid;
begin
  update public.referrals set
    redeemed_at = now(),
    redeemed_platform = p_platform,
    redeemed_ref = left(p_ref, 200)
  where id = p_referral
    and redeemed_at is null
    and cancelled_at is null
    and hold_until <= now()
  returning referrer_id into v_referrer;
  if v_referrer is null then
    return false;
  end if;
  perform public.send_referral_push(
    v_referrer,
    'referralAppliedTitle',
    case when p_platform = 'apple' then 'referralAppliedBodyApple' else 'referralAppliedBodyGoogle' end
  );
  return true;
end;
$$;

revoke all on function public.referral_mark_applied(uuid, text, text) from public, anon, authenticated;
grant execute on function public.referral_mark_applied(uuid, text, text) to service_role;
