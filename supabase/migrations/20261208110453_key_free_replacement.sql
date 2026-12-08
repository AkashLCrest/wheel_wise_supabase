-- Free replacement for a defective KEY, issued by an administrator (consumer
-- rights). The company sends the member a new, unregistered KEY; the admin
-- moves the member's registration onto it. The old KEY is marked replaced
-- with reason 'defective' and can't be registered again. The member's
-- account (membership, renewal date, loyalty, referrals) is untouched.

alter table public.keys drop constraint keys_replace_reason_check;
alter table public.keys add constraint keys_replace_reason_check
  check (replace_reason in ('lost', 'damaged', 'defective'));

comment on column public.keys.replace_reason is
  'Why the KEY was replaced: lost or damaged (reported by the member) or defective (free replacement issued by an administrator).';

create or replace function public.admin_replace_key(
  p_key_number text, p_new_key_number text, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin uuid := auth.uid();
  v_old text := upper(regexp_replace(coalesce(p_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  v_new text := upper(regexp_replace(coalesce(p_new_key_number, ''), '[^A-Za-z0-9]', '', 'g'));
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  v_owner uuid;
  v_new_status text;
begin
  if not public.is_admin() then
    raise exception 'not an administrator';
  end if;
  if char_length(v_note) > 1000 then
    raise exception 'The note can be at most 1000 characters.';
  end if;
  if v_new = v_old then
    raise exception 'Enter a different KEY number for the replacement.';
  end if;

  select k.owner_id into v_owner from public.keys k
  where k.key_number = v_old and k.status = 'registered'
  for update;
  if not found then
    raise exception 'KEY % is not registered to a member.', v_old;
  end if;
  if exists (select 1 from public.profiles p where p.id = v_owner and p.deleted_at is not null) then
    raise exception 'The holder''s account is deleted.';
  end if;

  select k.status into v_new_status from public.keys k
  where k.key_number = v_new
  for update;
  if not found then
    raise exception 'There is no KEY %.', v_new;
  end if;
  if v_new_status <> 'unregistered' then
    raise exception 'KEY % is already in use. Choose an unregistered KEY.', v_new;
  end if;

  -- Old KEY first, so the member never holds two KEYs at once.
  update public.keys set
    status = 'replaced',
    replaced_at = now(),
    replaced_by = v_new,
    replace_reason = 'defective',
    transfer_code_hash = null,
    transfer_expires_at = null
  where key_number = v_old;
  insert into public.key_events (key_number, kind, from_user, reason)
  values (v_old, 'replaced', v_owner,
          'defective, free replacement ' || v_new || ' issued by an administrator'
          || coalesce(': ' || v_note, ''));

  update public.keys set
    status = 'registered',
    owner_id = v_owner,
    registered_at = now(),
    transfer_code_hash = null,
    transfer_expires_at = null
  where key_number = v_new;
  insert into public.key_events (key_number, kind, to_user, reason)
  values (v_new, 'registered', v_owner,
          'free replacement for defective ' || v_old || ', issued by an administrator');

  insert into public.admin_audit_log (admin_id, action, details)
  values (v_admin, 'key_replaced_free',
          jsonb_build_object('key_number', v_old, 'new_key_number', v_new, 'note', v_note));

  perform public.send_key_push(v_owner, 'keyReplacedFreeTitle', 'keyReplacedFreeBody', v_new);
end;
$$;

revoke all on function public.admin_replace_key(text, text, text) from public, anon;
grant execute on function public.admin_replace_key(text, text, text) to authenticated;
