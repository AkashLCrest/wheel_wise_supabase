-- public.admin_referrals(p_filter text default 'pending', p_query text default '')
--
-- Owner + Support: Introduce a Friend introductions for the dashboard
-- (filter: pending | earned | redeemed | cancelled | all; query: KEY number,
-- name, email, membership ID). Latest 200.
--
-- Created in migration: 20261208115423_admin_referrals
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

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

revoke all on function public.admin_referrals(text, text) from public, anon;
grant execute on function public.admin_referrals(text, text) to authenticated;
