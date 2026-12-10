-- Introduce a Friend: every introduction earns exactly 1 complimentary month
-- (confirmed 10 Dec 2026). The Owner can no longer change the months.

alter table public.referrals drop constraint referrals_months_check;
alter table public.referrals add constraint referrals_months_check check (months = 1);

comment on column public.referrals.months is
  'Complimentary months this introduction earns: always 1.';

drop function public.admin_set_referral_months(uuid, integer, text);
