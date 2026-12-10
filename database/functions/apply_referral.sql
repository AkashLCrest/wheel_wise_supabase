-- public.apply_referral(p_key_number text)
--
-- RPC: Introduce a Friend from the app (Introduce a Friend screen). The member
-- gives their referrer's visible KEY number. Returns applied | invalid_format
-- | not_found | own_key | already_referred | too_late (member already has a
-- store subscription). The checks are in record_referral.
--
-- Created in migration: 20261208111617_referrals; changed in
-- 20261208114025_referral_at_signup (checks moved to record_referral).
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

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

revoke all on function public.apply_referral(text) from public, anon;
grant execute on function public.apply_referral(text) to authenticated;
