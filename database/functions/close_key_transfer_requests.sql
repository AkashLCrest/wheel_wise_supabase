-- public.close_key_transfer_requests()
--
-- Trigger function (keys_close_transfer_requests): closes pending transfer
-- requests when the KEY changes holder or status in any other way.
--
-- Created in migration: 20261208104309_key_transfer_requests
-- Reference copy (as created in the migration). Do not apply this file;
-- change functions with a new migration.

create function public.close_key_transfer_requests()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  update public.key_transfer_requests set status = 'closed', decided_at = now()
  where key_number = new.key_number and status = 'pending';
  return new;
end;
$$;

revoke all on function public.close_key_transfer_requests() from public, anon, authenticated;
