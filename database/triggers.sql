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

-- Introduce a Friend: hold date, KEY and first-charge confirmations. (20261208111617_referrals)
CREATE TRIGGER referrals_set_hold BEFORE INSERT OR UPDATE ON public.referrals FOR EACH ROW EXECUTE FUNCTION referral_set_hold();
CREATE TRIGGER key_events_referral AFTER INSERT ON public.key_events FOR EACH ROW WHEN (((new.kind = 'registered'::text) AND (new.to_user IS NOT NULL))) EXECUTE FUNCTION referral_key_confirmed();
CREATE TRIGGER store_subscriptions_referral AFTER INSERT OR UPDATE OF status ON public.store_subscriptions FOR EACH ROW WHEN ((new.status = 'active'::text)) EXECUTE FUNCTION referral_first_charge();

-- Introduce a Friend: cancel a pending introduction on refund / account deletion. (20261208115219_referral_cancellations)
CREATE TRIGGER store_subscriptions_referral_refund AFTER UPDATE OF status ON public.store_subscriptions FOR EACH ROW WHEN (((new.status = 'revoked'::text) AND (old.status IS DISTINCT FROM 'revoked'::text))) EXECUTE FUNCTION referral_subscription_refunded();
CREATE TRIGGER profiles_referral_deleted AFTER UPDATE OF deleted_at ON public.profiles FOR EACH ROW WHEN (((old.deleted_at IS NULL) AND (new.deleted_at IS NOT NULL))) EXECUTE FUNCTION referral_account_deleted();

-- Introduce a Friend: push to the referrer (number used, hold started). (20261210042224_referral_notifications)
CREATE TRIGGER referrals_notify_push AFTER INSERT OR UPDATE ON public.referrals FOR EACH ROW EXECUTE FUNCTION notify_referral_change();

-- Introduce a Friend: Apple promotional offer redeemed. (20261210045337_referral_store_rewards)
CREATE TRIGGER store_subscriptions_referral_offer AFTER INSERT OR UPDATE OF store_data ON public.store_subscriptions FOR EACH ROW EXECUTE FUNCTION referral_offer_redeemed();

-- Event trigger (Supabase-managed, not in our migrations): ensure_rls runs
-- public.rls_auto_enable() on every CREATE TABLE so new public tables get RLS.
