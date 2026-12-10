-- public.admin_mark_referral_redeemed
--
-- Owner: records earned months as applied by hand (store apple/google,
-- optional reference). Logged as referral_redeemed_manually.
--
-- Created in migration: 20261208115423_admin_referrals
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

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

revoke all on function public.admin_mark_referral_redeemed(uuid, text, text, text) from public, anon;
grant execute on function public.admin_mark_referral_redeemed(uuid, text, text, text) to authenticated;
