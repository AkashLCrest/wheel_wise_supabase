-- public.generate_keys(p_count integer, p_qr_base text DEFAULT 'https://xgujbqsqipsuiibsmcvy.supabase.co/functions/v1/qr'::text)
--
-- Team only (SQL editor): creates p_count KEYs and returns their numbers, plain
-- registration codes and QR addresses once, for the printer CSV. Only bcrypt
-- hashes are stored; the codes cannot be shown again.
--
-- Created in migration: 20261207070121_key_registration
-- Reference copy of the live definition (pg_get_functiondef). Do not apply
-- this file; change functions with a new migration.

CREATE OR REPLACE FUNCTION public.generate_keys(p_count integer, p_qr_base text DEFAULT 'https://xgujbqsqipsuiibsmcvy.supabase.co/functions/v1/qr'::text)
 RETURNS TABLE(key_number text, registration_code text, qr_url text)
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  v_number text;
  v_code text;
begin
  if p_count is null or p_count < 1 or p_count > 10000 then
    raise exception 'count must be between 1 and 10000';
  end if;
  for i in 1..p_count loop
    v_number := 'WK' || nextval('public.key_number_seq')::text;
    v_code := public.random_digits(12);
    insert into public.keys (key_number, code_hash)
    values (v_number, extensions.crypt(v_code, extensions.gen_salt('bf', 8)));
    key_number := v_number;
    registration_code := public.format_key_code(v_code);
    qr_url := p_qr_base || '?k=' || v_number;
    return next;
  end loop;
end;
$function$;

revoke all on function public.generate_keys(int, text) from public, anon, authenticated;
