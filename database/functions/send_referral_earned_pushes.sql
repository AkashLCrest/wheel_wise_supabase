-- public.send_referral_earned_pushes()
--
-- "Your free month is earned" in the member's platform wording, once per
-- introduction (referrals.earned_notified_at). Run hourly by the pg_cron job
-- 'referral-earned'.
--
-- Last changed in migration: 20261210045337_referral_store_rewards
-- Reference copy (as in the migration). Do not apply this file;
-- change functions with a new migration.

CREATE OR REPLACE FUNCTION public.send_referral_earned_pushes()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  due record;
  v_platform text;
begin
  for due in
    update public.referrals r
    set earned_notified_at = now()
    where r.hold_until <= now()
      and r.cancelled_at is null
      and r.earned_notified_at is null
    returning r.referrer_id
  loop
    -- The store of the member's latest subscription, if any.
    select ss.platform into v_platform
    from public.store_subscriptions ss
    where ss.user_id = due.referrer_id
    order by ss.expires_at desc nulls last
    limit 1;
    perform public.send_referral_push(
      due.referrer_id,
      'referralEarnedTitle',
      case v_platform
        when 'google' then 'referralEarnedBodyGoogle'
        when 'apple' then 'referralEarnedBodyApple'
        else 'referralEarnedBodyNoMembership'
      end
    );
  end loop;
end;
$function$;
