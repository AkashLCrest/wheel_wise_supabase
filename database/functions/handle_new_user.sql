-- public.handle_new_user()
--
-- Trigger function: creates the profile for a new auth user, links a KEY
-- checkout introduction made with their email, then records the friend's KEY
-- number typed at sign-up. Fired by: trigger on_auth_user_created.
--
-- Last changed in migration: 20261210045337_referral_store_rewards
-- Reference copy (as in the migration). Do not apply this file;
-- change functions with a new migration.

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, full_name, language)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'full_name', ''),
    coalesce(new.raw_user_meta_data ->> 'language', 'en')
  );
  -- Introduce a Friend. Never blocks the sign-up.
  begin
    perform public.link_checkout_referral(new.id);
  exception when others then
    null;
  end;
  if coalesce(new.raw_user_meta_data ->> 'referral_key', '') <> '' then
    begin
      perform public.record_referral(new.id, new.raw_user_meta_data ->> 'referral_key');
    exception when others then
      null;
    end;
  end if;
  return new;
end;
$$;

-- Only the database runs this (no one may call it through the API).
revoke execute on function public.handle_new_user() from public, anon, authenticated;
