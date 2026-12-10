-- public.admin_cancel_referral(p_referral uuid, p_reason text)
--
-- Owner + Support: cancels an introduction not yet redeemed. Reason
-- required. Logged as referral_cancelled.
--
-- Created in migration: 20261208115423_admin_referrals
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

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

revoke all on function public.admin_cancel_referral(uuid, text) from public, anon;
grant execute on function public.admin_cancel_referral(uuid, text) to authenticated;
