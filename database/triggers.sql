-- Triggers (reference copy of the live definitions, pg_get_triggerdef).
-- Do not apply this file; change triggers with a new migration.

-- Create the member's profile on sign-up.            (20261117100945_members_and_settings)
CREATE TRIGGER on_auth_user_created AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION handle_new_user();

-- Keep updated_at current.                           (20261117100945_members_and_settings)
CREATE TRIGGER profiles_updated_at BEFORE UPDATE ON public.profiles FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER user_settings_updated_at BEFORE UPDATE ON public.user_settings FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER store_subscriptions_updated_at BEFORE UPDATE ON public.store_subscriptions FOR EACH ROW EXECUTE FUNCTION set_updated_at();  -- (20261125100531_membership_store_subscriptions)

-- Order the chat inbox by latest message.            (20261119040231_member_chat)
CREATE TRIGGER messages_touch_conversation AFTER INSERT ON public.messages FOR EACH ROW EXECUTE FUNCTION touch_conversation();

-- Push notification for each new chat message.     (20261130110019_push_notifications)
CREATE TRIGGER messages_notify_push AFTER INSERT ON public.messages FOR EACH ROW EXECUTE FUNCTION notify_new_message();

-- Membership push notifications (renewed, payment problem, expired). (20261201064045_membership_notifications)
CREATE TRIGGER store_subscriptions_notify_push AFTER UPDATE ON public.store_subscriptions FOR EACH ROW WHEN (((old.status IS DISTINCT FROM new.status) OR (old.expires_at IS DISTINCT FROM new.expires_at))) EXECUTE FUNCTION notify_membership_change();

-- Push to the previous holder when a KEY is transferred. (20261207102125_key_transfer_notification)
CREATE TRIGGER key_events_notify_transfer AFTER INSERT ON public.key_events FOR EACH ROW WHEN ((new.kind = 'transferred'::text)) EXECUTE FUNCTION notify_key_transferred();

-- Close pending KEY transfer requests when the KEY changes holder or status. (20261208104309_key_transfer_requests)
CREATE TRIGGER keys_close_transfer_requests AFTER UPDATE OF owner_id, status ON public.keys FOR EACH ROW WHEN (((new.owner_id IS DISTINCT FROM old.owner_id) OR (new.status IS DISTINCT FROM old.status))) EXECUTE FUNCTION close_key_transfer_requests();

-- Event trigger (Supabase-managed, not in our migrations): ensure_rls runs
-- public.rls_auto_enable() on every CREATE TABLE so new public tables get RLS.
