-- Admin dashboard: Introduce a Friend (WheelUI_Web /admin/referrals).
--
--   admin_referrals(filter, query)   Owner + Support: introductions, newest
--       first (latest 200). filter: pending | earned (= outstanding) |
--       redeemed | cancelled | all. query matches a KEY number, or either
--       member's name, email or membership ID.
--   admin_cancel_referral(id, reason)          Owner + Support: cancels an
--       introduction that is not redeemed yet (fraud, conflicting
--       attribution, ...). The reason is required.
--   admin_set_referral_months(id, months, note) Owner: changes the months of
--       an introduction that is not redeemed or cancelled (1 to 12).
--   admin_mark_referral_redeemed(id, platform, ref, note)  Owner: records
--       earned months as applied by hand (until the store side is built, or
--       to fix a store failure).
-- Every change is logged in admin_audit_log (target = the referrer).

create function public.admin_referrals(p_filter text default 'pending', p_query text default '')
returns table (
  id uuid, state text, source text, months smallint, created_at timestamptz,
  key_confirmed_at timestamptz, first_charge_at timestamptz, hold_until timestamptz,
  redeemed_at timestamptz, redeemed_platform text, redeemed_ref text,
  cancelled_at timestamptz, cancel_reason text, checkout_ref text,
  referrer_key_number text,
  referrer_id uuid, referrer_name text, referrer_email text,
  referrer_membership_id text, referrer_deleted boolean,
  referred_id uuid, referred_name text, referred_email text,
  referred_membership_id text, referred_deleted boolean
)
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_query text := lower(btrim(coalesce(p_query, '')));
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  return query
  with rows as (
    select r.*,
      case
        when r.cancelled_at is not null then 'cancelled'
        when r.redeemed_at is not null then 'redeemed'
        when r.hold_until <= now() then 'earned'
        else 'pending'
      end as state
    from public.referrals r
  )
  select
    r.id, r.state, r.source, r.months, r.created_at,
    r.key_confirmed_at, r.first_charge_at, r.hold_until,
    r.redeemed_at, r.redeemed_platform, r.redeemed_ref,
    r.cancelled_at, r.cancel_reason, r.checkout_ref,
    r.referrer_key_number,
    r.referrer_id, ap.full_name, au.email::text, ap.membership_id, ap.deleted_at is not null,
    r.referred_id, bp.full_name, coalesce(bp.deleted_email, bu.email::text, r.checkout_email),
    bp.membership_id, coalesce(bp.deleted_at is not null, false)
  from rows r
  left join public.profiles ap on ap.id = r.referrer_id
  left join auth.users au on au.id = r.referrer_id
  left join public.profiles bp on bp.id = r.referred_id
  left join auth.users bu on bu.id = r.referred_id
  where (coalesce(p_filter, 'all') = 'all' or r.state = p_filter)
    and (v_query = ''
      or lower(r.referrer_key_number) like '%' || v_query || '%'
      or lower(coalesce(ap.full_name, '')) like '%' || v_query || '%'
      or lower(coalesce(au.email::text, '')) like '%' || v_query || '%'
      or lower(coalesce(ap.membership_id, '')) like '%' || v_query || '%'
      or lower(coalesce(bp.full_name, '')) like '%' || v_query || '%'
      or lower(coalesce(bu.email::text, bp.deleted_email, r.checkout_email, '')) like '%' || v_query || '%'
      or lower(coalesce(bp.membership_id, '')) like '%' || v_query || '%')
  order by r.created_at desc
  limit 200;
end;
$$;

create function public.admin_cancel_referral(p_referral uuid, p_reason text)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_ref public.referrals%rowtype;
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  if v_reason is null or char_length(v_reason) > 500 then
    raise exception 'Give a reason (at most 500 characters).';
  end if;
  select * into v_ref from public.referrals r where r.id = p_referral for update;
  if not found or v_ref.cancelled_at is not null then
    raise exception 'This introduction is already cancelled.';
  end if;
  if v_ref.redeemed_at is not null then
    raise exception 'The months were already applied; it can''t be cancelled.';
  end if;
  update public.referrals set cancelled_at = now(), cancel_reason = v_reason
  where id = p_referral;
  insert into public.admin_audit_log (admin_id, action, target_id, details)
  values (auth.uid(), 'referral_cancelled', v_ref.referrer_id,
          jsonb_build_object('referral', p_referral, 'key_number', v_ref.referrer_key_number,
                             'reason', v_reason));
end;
$$;

create function public.admin_set_referral_months(p_referral uuid, p_months integer, p_note text default null)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  v_ref public.referrals%rowtype;
begin
  if not public.is_owner() then
    raise exception 'Only an owner can change complimentary months.';
  end if;
  if p_months is null or p_months not between 1 and 12 then
    raise exception 'Months must be between 1 and 12.';
  end if;
  if char_length(v_note) > 1000 then
    raise exception 'The note can be at most 1000 characters.';
  end if;
  select * into v_ref from public.referrals r where r.id = p_referral for update;
  if not found or v_ref.cancelled_at is not null or v_ref.redeemed_at is not null then
    raise exception 'Only an introduction that is not cancelled or redeemed can be changed.';
  end if;
  if v_ref.months = p_months then
    return;
  end if;
  update public.referrals set months = p_months where id = p_referral;
  insert into public.admin_audit_log (admin_id, action, target_id, details)
  values (auth.uid(), 'referral_months_changed', v_ref.referrer_id,
          jsonb_build_object('referral', p_referral, 'key_number', v_ref.referrer_key_number,
                             'from', v_ref.months, 'to', p_months, 'note', v_note));
end;
$$;

create function public.admin_mark_referral_redeemed(
  p_referral uuid, p_platform text, p_ref text default null, p_note text default null
)
returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_ref_text text := nullif(btrim(coalesce(p_ref, '')), '');
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  v_ref public.referrals%rowtype;
begin
  if not public.is_owner() then
    raise exception 'Only an owner can mark months as applied.';
  end if;
  if p_platform is null or p_platform not in ('apple', 'google') then
    raise exception 'Choose the store: apple or google.';
  end if;
  if char_length(v_ref_text) > 200 or char_length(v_note) > 1000 then
    raise exception 'The reference or note is too long.';
  end if;
  select * into v_ref from public.referrals r where r.id = p_referral for update;
  if not found or v_ref.cancelled_at is not null or v_ref.redeemed_at is not null
     or v_ref.hold_until is null or v_ref.hold_until > now() then
    raise exception 'Only earned months (holding period over) can be marked as applied.';
  end if;
  update public.referrals set
    redeemed_at = now(),
    redeemed_platform = p_platform,
    redeemed_ref = coalesce(v_ref_text, 'manual')
  where id = p_referral;
  insert into public.admin_audit_log (admin_id, action, target_id, details)
  values (auth.uid(), 'referral_redeemed_manually', v_ref.referrer_id,
          jsonb_build_object('referral', p_referral, 'key_number', v_ref.referrer_key_number,
                             'months', v_ref.months, 'platform', p_platform,
                             'ref', v_ref_text, 'note', v_note));
end;
$$;

revoke all on function public.admin_referrals(text, text) from public, anon;
revoke all on function public.admin_cancel_referral(uuid, text) from public, anon;
revoke all on function public.admin_set_referral_months(uuid, integer, text) from public, anon;
revoke all on function public.admin_mark_referral_redeemed(uuid, text, text, text) from public, anon;
grant execute on function public.admin_referrals(text, text) to authenticated;
grant execute on function public.admin_cancel_referral(uuid, text) to authenticated;
grant execute on function public.admin_set_referral_months(uuid, integer, text) to authenticated;
grant execute on function public.admin_mark_referral_redeemed(uuid, text, text, text) to authenticated;
