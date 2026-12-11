# wheel_wise_supabase

Supabase backend (database, auth, storage, realtime) for the WHEEL WISE™ app. The React Native app lives in
a separate repo (`WheelUI`) and talks to this project through `src/lib/supabase.ts`.

- Supabase project ref: `xgujbqsqipsuiibsmcvy`
- URL: `https://xgujbqsqipsuiibsmcvy.supabase.co`

## Tables

| Table | Holds |
|---|---|
| `profiles` | One row per member: `full_name`, `language` (chosen at sign-up, editable in Profile), `membership_id` (`WW100001`, …), `deleted_at` (set when the member deletes their account; soft delete), `deleted_email` (the deleted member's original email, kept for the team; the auth user's email is swapped for a placeholder so the email is free again), and the chat privacy settings `show_in_member_list` (off = left out of the Members list) and `allow_messages` (off = no messaging at all, both ways and in every chat: nobody can message them and they can't send messages; old messages stay visible), both on by default. Created automatically on sign-up by the `on_auth_user_created` trigger. `chat_notifications` (off = no push for new chat messages, default on). `email_notifications` (off = no notification emails, default on). Members can update only `full_name`, `language`, `show_in_member_list`, `allow_messages`, `chat_notifications` and `email_notifications`. |
| `user_settings` | One row per member, one column per setting: `wheel_type` (`european` / `americanDoubleZero` / `tripleZero`), `display_style` (`standard` / `highContrast`), `last_number` (last selected pocket: `0`–`36`, `00`, `000`, or null), `show_clock_face` (clock face around the wheel on/off, default on), `updated_at`. The database rejects invalid values. Gives a member the same settings on every device. |
| `teaching_progress` | One row per member: where they are in the Brain De Fogger™ lessons. `status` (`new` / `started` / `skipped` / `completed`; the app opens the lessons by itself after sign-in until they are completed or skipped), `lesson` and `step` (last step the member was on, 0-based), `done_lessons` (finished lessons, 0-based), `saved_at` (set by the app; the newer of the device copy and this row wins). Members can read, insert and update only their own row. |

Row-level security is on for these tables: each member can only read and write their own row.

### Member chat (B20)

| Table | Holds |
|---|---|
| `conversations` | One row per chat. `kind` is `direct` (1:1) or `group` (reserved). `direct_key` (the two member ids, sorted) makes each pair share one chat. `last_message_at` orders the inbox (kept up to date by the `messages_touch_conversation` trigger). |
| `conversation_members` | Who is in each chat, plus `last_read_at` (that member's read marker, used for unread counts and read receipts: the other member sees "Seen" on messages sent before it). `cleared_at` ("Clear chat": messages up to then are hidden from that member only) and `removed_at` ("Remove": the chat also leaves that member's inbox until a new message arrives). Published to **Realtime** so read receipts update live. Members cannot write this table directly. |
| `messages` | `kind` is `text`, `image` or `video`. `body` is the text, or an optional caption for media (max 1000 chars; text messages cannot be empty). `deleted_at` is set when the sender deletes the message (`delete_message`). It is a soft delete: the text, attachments and files are kept so the message can be retrieved, and the team can restore it by clearing `deleted_at`. Every member-facing query skips deleted messages. `edited_at` is set when the sender edits the text or caption (`edit_message`); the app shows "Edited". Published to **Realtime** so new messages, and edits and deletions (as updates), are pushed live. |
| `blocked_members` | Who each member has blocked (`blocker_id`, `blocked_id`, `created_at`). A member adds and removes only their own rows (block / unblock) and sees only their own blocks, never who blocked them. While a block exists, in either direction, neither member can send messages or upload files in their chat. Earlier messages stay visible. |
| `message_attachments` | Files for image/video messages (several per message allowed): `storage_path`, `mime_type`, `size_bytes`, `width`, `height`, `duration_ms`, `thumbnail_path` (not used yet). |

Storage: private bucket **`chat-media`** (50 MB per file; images: jpeg, png, heic, heif, webp, gif;
videos: mp4, quicktime, 3gpp, webm). Files live at `<conversation_id>/<sender_id>/<file>`.
Only members of that conversation can read them, and a member can upload only into their own
folder. Members cannot delete files. The app shows files through short-lived signed URLs.

Typing indicator: Realtime broadcast on the private channel `typing:<conversation_id>`; nothing is saved.
Policies on `realtime.messages` let only members of that conversation join, send or receive.

Who can see what: only members of a conversation can read its messages, attachments and files.
Messages can only be sent as yourself, and not while either member has blocked the other.
A new chat can't be started with a member who has `allow_messages` off.
The rules for privacy controls, reporting and moderation are still to be agreed with the client.

### Feedback (M)

| Table | Holds |
|---|---|
| `feedback` | One row per structured survey sent from the Feedback screen (Sam, Dec 2026). 1–5 scales: `app_ease`, `key_ease` (only when `key_used`), `method_understanding`, `educational_benefit`. Choices: `aha_time` (`first_session` / `first_day` / `first_week` / `longer` / `not_yet`), `editions` (`european` / `american` / `triple_zero`, several allowed), `play_type` (`practice` / `real_money` / `both` / `prefer_not`), `outcome` (`gain` / `loss` / `break_even` / `prefer_not`, real-money play only), `time_spent` and `spend` (ranges, spend in A$ or equivalent, both with `prefer_not`). `message` = suggestions (max 2000). `consent_at` = agreed to anonymised, aggregated use (required). Plus `language`, `platform`, `status` (`new` / `reviewed` / `closed`), `created_at`. Rows with a `topic` + `rating` are from the older simple form (Nov 2026) and are kept. |

Every answer is optional, but at least one is required, plus consent. Any signed-in user (member or
not) can **insert** their own feedback; nobody can read, edit or delete it from the app. The team
reviews it in the admin dashboard (`WheelUI_Web` → Feedback) through `admin_feedback(status)`, which
returns the answers **without who sent them**, and `admin_set_feedback_status(id, status)`.
`user_id` stays in the table (de-duplication, account deletion) but is never shown. Feedback is
**admin-only**: nothing (in particular no reported gains or losses) is shown publicly or in the app.

### Membership (App Store / Google Play)

Membership is one auto-renewing monthly subscription (A$9.99) bought through the App Store or
Google Play, and it belongs to the member's **WHEEL WISE account** (their email login), not to the
phone. It follows the member to any device, and someone else who signs in on the same phone does
not get it.

| Table | Holds |
|---|---|
| `store_subscriptions` | One row per store subscription, linked to one account (`user_id`). `platform` (`apple` / `google`), `store_subscription_id` (Apple `originalTransactionId`, which stays the same across renewals; Google purchase token), `product_id`, `plan_id` (`annual` / `monthly`), `status` (`active`, `grace_period`, `billing_retry`, `on_hold`, `paused`, `pending`, `expired`, `revoked` = refunded, `replaced` = Google plan change), `expires_at` (end of the paid or grace period), `auto_renew`, `environment` (`production` / `sandbox`), `store_data` (last store response, for support). A subscription can belong to only one account (unique per platform + store id). Members can **read** their own rows only; only the edge functions (service role) write. |
| `store_events` | Log of every App Store / Google Play server notification: type, subscription, `outcome` (`saved:<status>`, `no_account`, `not_found`, `ignored_other_app`, `error`, ...), payload. Service role only; for support (Table editor → `store_events`). |

A member has access while one of their subscriptions is `active` or `grace_period` and `expires_at`
is in the future.

How a purchase becomes a membership:

1. The app starts the store purchase with the member's user id attached (Apple `appAccountToken`,
   Google `obfuscatedAccountId`).
2. The app sends the purchase to the `verify-purchase` edge function, which reads it from Apple /
   Google's server API, checks it is a WHEEL WISE membership for this app, and links it to the
   account. If the purchase carries a different account's id, or is already linked to another
   account, the reply is `other_account` and nothing is granted. Google purchases are
   acknowledged here (Google refunds unacknowledged purchases after 3 days).
   - **Buying again after expiry from another account:** Apple keeps the same
     `originalTransactionId` when an Apple ID subscribes again, even from a different WHEEL WISE
     account. The row moves to the new account only when the old owner's subscription has lapsed
     (expired, refunded, or paid period over; not while still active, in grace or in billing
     retry) **and** the new purchase carries the new account's id. The old account then has no
     row. The notification for that purchase follows the same rule, so whichever arrives
     first gives the same result.
3. Only then does the app finish the store transaction, so a purchase interrupted by a crash or
   lost connection is sent again on the next launch.
4. Renewals, cancellations (auto-renew off: access continues until `expires_at`), billing
   problems, refunds, expiry and buying again arrive as store notifications
   (`apple-notifications`, `google-notifications`), which update the row. A Google resubscribe
   made in the Play Store gets a new purchase token with no account id; it is saved for the
   owner of the purchase it replaces (`linkedPurchaseToken`), and the old row becomes `replaced`. The app re-reads
   `get_my_membership()` on sign-in, on returning to the foreground and when the paid period ends.

### App languages (A14)

| Table | Holds |
|---|---|
| `app_languages` | Languages added **without an app release**: `code` (BCP-47 tag, e.g. `es`, `pt-BR`), `name` (the language's own name, shown in the language picker, e.g. `Español`), `catalog` (translations in the same shape as the app's `src/i18n/locales/en.json`; keys left out fall back to English, so a partial catalog is fine), `enabled` (off = draft, not sent to the app), `updated_at`. Anyone can read enabled rows (the sign-up screen needs them before sign-in); only the team adds or edits rows in the dashboard. |

To add a language: Table editor → `app_languages` → insert a row with `code`, `name` and `catalog`
(paste the translated JSON), then switch `enabled` on. The app downloads it on its next start, keeps
a copy for offline use and lists it in the language picker (sign-up and Profile).

**Rows today (27 Nov 2026):** `en` English, `fr` Français, `es` Español, all enabled, each a full
copy of the app's bundled file (`src/i18n/locales/<code>.json`). These three languages are also
**bundled in the app as the backup**: the app loads its own files first, so it works with no network
or if Supabase is down. Editing a row here changes that text in the app without a release (only the
keys you change; every other key keeps the bundled text). Copy any change back into the app's
locale file before the next release, so the backup stays current.

### Booklet QR codes (B22, groundwork)

| Table | Holds |
|---|---|
| `qr_links` | One row per QR code printed in the booklet: `code` (short code in the QR address, lowercase letters/digits/`-`/`_`), `target` (an app screen name such as `Wheel`, `BrainDeFogger`, `MembershipPlans`; one Brain De Fogger™ lesson as `BrainDeFogger/<lesson number>`, e.g. `BrainDeFogger/3` for lesson 3; or a web address starting with `https://`), `note` (team notes), `updated_at`. Anyone can read it (the codes are printed); only the team changes it in the dashboard. |

A printed QR encodes `https://xgujbqsqipsuiibsmcvy.supabase.co/functions/v1/qr?c=<code>` (to be
replaced by an address on the client's own domain before anything is printed). The `qr` edge
function redirects to the row's web address, or to `wheelwise://qr/<code>`, which opens the app
on that screen (after sign-in, and after membership for member screens). To repoint a printed
code, edit its `target`: no app release and no reprint. Seeded with one placeholder,
`booklet` → `BrainDeFogger`, plus `lesson1`…`lesson8` → `BrainDeFogger/1`…`/8` (one per
Brain De Fogger™ lesson, address `…/functions/v1/qr?c=lesson3`); the real destinations are still to be agreed with the client.

### KEY registration (item 22)

Every physical WHEEL WISE™ KEY has a visible **KEY number** (`WK100001`, …; printed on the KEY and in
its QR, quoted for Referral referrals) and a concealed **12-digit registration code**
(`0000 0000 0000`) under a scratch-off label. The code registers the KEY to a member's account once.

| Table | Holds |
|---|---|
| `keys` | One row per KEY: `key_number`, `code_hash` (bcrypt hash of the registration code; the code itself is never stored), `status` (`unregistered` / `registered` / `replaced` = reported lost or damaged, permanently dead; its number still works as a referrer's KEY number for 90 days after `replaced_at`, see `referral_key_owner()`), `owner_id`, `registered_at`, `transfer_code_hash` + `transfer_expires_at` (open transfer code from `release_key()`), `replaced_at`, `replaced_by` (the KEY that replaced it), `replace_reason` (`lost` / `damaged`). A member holds at most one registered KEY. |
| `key_events` | History of every registration, transfer, release, cancelled release and replacement (`kind`, `from_user`, `to_user`, `reason`), for the admin dashboard. |
| `key_attempts` | Failed registration attempts, for the limits: 5 per account per hour, 10 per KEY per day. |

Members can't read or write these tables directly; they use the RPCs below. Numbers come from the
sequence `key_number_seq` (starts at 100001).

**Creating KEYs for the printer:** an owner uses **Generate KEYs** in the admin dashboard
(WheelUI_Web `/admin/keys/new`), which calls `admin_generate_key_batch(count, label, qr_base)`.
Each batch (up to 250 KEYs, so the hashing stays inside the API's 8-second limit) is recorded in
`key_batches` and the audit log, and its KEYs get `keys.batch_id`. The CSV downloads at once with
the `key_number`, the `registration_code` (for the scratch-off label) and the `qr_url` to print as
the KEY's QR. Send the CSV to the printer securely and delete local copies after printing. The QR
contains only the KEY number, never the code.

Codes are checked against `code_hash` (bcrypt). Since `20261208062822` each code is also stored
encrypted in `keys.code_encrypted` with the Vault secret `key_code_secret`, so **owners** (not
Support) can see it: `admin_reveal_key_code(key_number)` for one KEY and `admin_batch_codes(batch)`
to download a batch's CSV again. Every reveal is written to `admin_audit_log`. The two test KEYs made before that were deleted on 8 Dec 2026, so every KEY has a stored code. Don't delete or rotate `key_code_secret`: the stored codes
would become unreadable (registration itself would still work).

The QR address must be the website's own domain plus `/k` (`https://<domain>/k?k=WK100001`): the
website (WheelUI_Web `vercel.json`) redirects `/k` to the `qr` function, so it can be repointed
without reprinting. Only a **test batch** (`key_batches.is_test`) may use the Supabase address;
the database refuses it for real batches. `generate_keys()` still works in the
SQL editor but doesn't record a batch; use the dashboard.

Owners and Support list KEYs with `admin_find_keys(query, status, max_rows)` (all KEYs newest
first; the optional query matches a KEY number, or the holder's email, name or membership ID), `admin_key_detail(key_number)` (holder, replacement links, history from
`key_events`, and `reactivates_at` for a deactivated KEY) and `admin_key_batches()` (status counts per batch).

**Repeated replacements are flagged for review.** A member who reported **2 or more** KEYs lost or
damaged in the last 12 months (`key_replacements_12m(user)`; free replacements of defective KEYs
don't count) is flagged: `owner_replacements` / `owner_flagged` in `admin_find_keys()` (status
`flagged` lists their KEYs; dashboard filter "Repeated replacements") and `owner.replacements` /
`owner.flagged` in `admin_key_detail()`. The flag only prompts a review; it blocks nothing.

**Deactivated KEYs stay deactivated (15-day reactivation paused).** Sam's procedure says a KEY
reported lost or damaged (`status = 'replaced'`) can't be registered again. Migration
`key_reactivation_paused` unscheduled the pg_cron job `reactivate-keys` and commented out the
reactivation in `register_key()` and `request_key_transfer()`. The functions stay for later:
`key_reactivate_after()` (15 days), `reactivate_key()` (back to `unregistered`, no holder, the
`replaced_*` columns kept as history, a `reactivated` event added), `reactivate_due_keys()` and
`admin_reactivate_key(key_number)` (Owner + Support, logged as `key_reactivated`; no dashboard
button). To switch it back on, schedule the job again
(`select cron.schedule('reactivate-keys', '7 * * * *', 'select public.reactivate_due_keys()')`)
and uncomment the two blocks.

**Transfer requests (holder unavailable).** Someone with the book whose holder can't be reached
calls `request_key_transfer()` with the KEY's scratch-off code and a note. The holder gets a push
and has 14 days to object (`object_key_transfer()`, allowed until an administrator decides). After
the 14 days, Owners and Support see it in the dashboard (`admin_key_transfer_requests(filter)`:
`ready`, `waiting`, `closed` or null) and approve or reject it
(`admin_decide_key_transfer(request, approve, note)`; logged as `key_transfer_approved` /
`key_transfer_rejected`). Approving moves the KEY like a transfer code (the old holder gets the
usual "transferred" push) and only works if the holder still has it and the requester holds no
KEY. The requester is told every outcome by push. A pending request closes by itself
(`closed`) when the KEY changes holder or status any other way (trigger
`keys_close_transfer_requests`). Table `key_transfer_requests` (RLS on, no client access).

**Free replacement for a defective KEY.** The company sends the member a new, unregistered KEY,
then an Owner or Support administrator calls `admin_replace_key(key_number, new_key_number, note)`
from the old KEY's page in the dashboard. The old KEY becomes `replaced` with
`replace_reason = 'defective'` (never registrable again), the new KEY is registered to the same
account at once (the member doesn't need its scratch-off code), both KEYs' histories say why, it
is logged as `key_replaced_free` and the member gets a push. Nothing on the member's account
(membership, renewal date, loyalty, referrals) changes.

### Referral rewards

Approved by Sam (Dec 2026), subject to testing on both platforms. A new member gives the
referrer's visible KEY number; once **both** the new member's qualifying KEY purchase and their
first paid Premium charge are confirmed, a **30-day hold** runs, then the referrer has earned the
complimentary months. No limit on introductions. Earned months are applied in the store of the
referrer's subscription:

- **Android (automatic):** the hourly pg_cron job `referral-apply-google`
  (`run_referral_apply_google()`, only when `referral_months_due_google()` finds something) calls the
  edge function `apply-referral-months`. For each earned month it defers the referrer's active Google
  subscription by one calendar month (`purchases.subscriptionsv2.defer`, fresh etag each time) and
  calls `referral_mark_applied()` (`redeemed_ref = 'defer:<new expiry>'`, push "Free month added").
  `notify_membership_change()` skips the "Membership renewed" push for that new expiry.
- **Apple (one tap):** the member taps "Claim your free month" in the app. The edge function
  `referral-offer` claims one earned month (`claim_referral_offer()`, sets `offer_claimed_at`) and
  signs the promotional offer **`referral_free_month`** (Free, 1 month; create it on the
  subscription in App Store Connect). The app opens Apple's sheet with it; the member confirms.
  When the offer appears on the subscription (`store_data.renewal.offerIdentifier`, or a new
  transaction with it), the `store_subscriptions_referral_offer` trigger marks the claimed month
  applied (`redeemed_ref = '<originalTransactionId>:<transactionId>'`). Apple allows one
  promotional offer at a time, starting at the next renewal: months are claimed one per billing
  period (`offer_pending` until then). Only current or past Apple subscribers can redeem one.
- **No active subscription:** the months stay outstanding until the referrer subscribes.
- **KEY checkout:** the shop's server (service role) calls
  `record_checkout_referral(order_ref, buyer_email, key_number)` once the order is paid. The
  introduction is linked to the buyer when an account with that email exists, or when they sign up
  with it (`link_checkout_referral()` in `handle_new_user`; it wins over a number typed at sign-up).
  Not linked if the buyer already paid a membership.
- **Replaced KEY:** for 90 days after a KEY is replaced (lost, damaged or defective) its old
  number is still accepted at APP registration and KEY checkout, and the introduction goes to the
  member who held it (`referral_key_owner()`). After that it answers `not_found`. Replacing a KEY
  never changes the member's subscription, introductions or free months (they belong to the
  account, not the KEY).

| Table | Holds |
|---|---|
| `referrals` | One row per introduction: `referrer_id`, `referrer_key_number` (the KEY number given), `referred_id`, `source` (`registration` / `checkout`), `checkout_ref` + `checkout_email` (KEY checkout via `record_checkout_referral`; one referral per order; `referred_id` empty until linked), `months` (always 1), `key_confirmed_at` (referred member registered a new or replacement KEY; a transferred KEY doesn't count), `first_charge_at` (their store subscription became `active`), `hold_until` (later of the two + 30 days, set by the `referrals_set_hold` trigger), `redeemed_at` / `redeemed_platform` / `redeemed_ref` (months applied in the store), `offer_claimed_at` (Apple: offer asked for), `earned_notified_at` ("month earned" push sent), `cancelled_at` / `cancel_reason`. State comes from the dates: cancelled, redeemed, earned (`hold_until` passed), else pending. A pending introduction is cancelled automatically when the referred member's subscription is refunded (`revoked`, `cancel_reason = 'subscription_refunded'`) or they delete their account (`account_deleted`); once earned, the months stay. A member can be introduced by **one** referrer only (unique while not cancelled; the first attribution wins) and never by themselves. RLS on, no client access: members use `apply_referral` / `get_my_referrals`; the dashboard (Referrals page) uses `admin_referrals` and, to cancel or mark months applied by hand, `admin_cancel_referral` (Owner + Support) and `admin_mark_referral_redeemed` (Owner). |

### Admin dashboard and chat moderation (Phase 2 tasks 6 and 9)

- `admin_users`: who can sign in to the admin dashboard (WheelUI_Web `/admin`) and their role:
  `owner` (full control, incl. administrator accounts) or `support` (members, KEYs, disputes, chat
  moderation; no billing or settings). Both roles moderate chat. Administrator accounts are only
  created by an owner in the dashboard (`admin-users` edge function, with a starting password); no
  sign-up or email reset. Owners also set passwords, change roles (`set_admin_role`) and remove
  administrators (`remove_admin`); the last owner can't be removed or demoted. First owner:
  `wheeladmin@yopmail.com`, created directly in Supabase (test account; replace with a company
  email before launch).
- `admin_audit_log`: administrator account and role changes (`admin_audit_entries()`).
- `chat_reports`, `chat_moderation_actions` (audit trail), `messages.moderation`, and the
  `profiles.chat_*` columns (rules accepted, muted until, suspended, warning seen). Members use
  `report_chat`, `accept_chat_rules`, `my_chat_status`, `acknowledge_chat_warning`; moderators use
  `moderation_queue`, `moderation_report_context`, `moderate_report`, `lift_chat_restriction`,
  `moderation_restricted_members`, `moderation_action_log`. The member's app hears about a mute,
  suspension, lift or warning live (realtime on their own `profiles` row) and reloads `my_chat_status`.

### Push notifications (Firebase Cloud Messaging)

| Table / column | Holds |
|---|---|
| `push_tokens` | One row per device: `token` (FCM registration token), `user_id`, `platform` (`ios` / `android`), `created_at`, `updated_at`. A device belongs to whoever signed in on it last. Members can't read or write it directly; they use `register_push_token` / `unregister_push_token`. The edge functions delete tokens FCM reports as dead (app uninstalled, token expired). |
| `profiles.chat_notifications` | Off = no push for new chat messages (default on). Members can update it. |
| `profiles.email_notifications` | Off = no notification emails (default on). Members can update it (switch in Profile). Nothing sends emails yet; any future email sender must skip members with it off. |

Every new chat message fires the `messages_notify_push` trigger, which calls the `chat-notify`
edge function through `pg_net` (asynchronous, so sending never waits for it). The trigger reads
two **Vault** secrets: `push_function_url` (`https://xgujbqsqipsuiibsmcvy.supabase.co/functions/v1`)
and `push_webhook_secret` (same value as the edge-function secret `PUSH_WEBHOOK_SECRET`). If either
is missing, no notification is sent and messaging still works.

Chat notifications show only the sender's name and the kind of message ("Sent you a message /
photo / video"), never the text. Each member gets them in their own language
(`profiles.language`): English and French are built into `_shared/push.ts`; other languages use the
`push` section of their `app_languages.catalog` (keys `chatText`, `chatImage`, `chatVideo`, plus any
keys used with `send-notification`). Missing keys fall back to English.

#### Membership notifications

The database tells a member about their membership through `send-notification` (`data.type` =
`membership`; tapping opens the Membership screen). Texts are the `membership*Title` / `membership*Body`
keys in `_shared/push.ts` (and the `push` section of `app_languages` catalogs).

| Notification | When |
|---|---|
| Renewed | `store_subscriptions_notify_push` trigger: `expires_at` moves on while the row is `active` (or it comes back to `active` from a payment problem) |
| Payment problem | trigger: `active` → `grace_period` / `billing_retry` / `on_hold` |
| Ending soon | pg_cron job `membership-reminders` (hourly, `send_membership_reminders()`): `active`, `auto_renew` off, ends within 3 days. Once per paid period (`store_subscriptions.expiry_reminder_for`) |
| Expired | trigger: becomes `expired` after being active or in a payment problem |

Nothing is sent for new purchases or buying again (the member is in the app), refunds, Google plan
changes, deleted accounts, or "ending soon" / "expired" while another subscription keeps the member's
access for longer. Uses the same Vault secrets as chat notifications.

#### KEY notifications

When a new holder claims a KEY with its transfer code, the `key_events_notify_transfer` trigger
(`notify_key_transferred()`) tells the **previous holder** through `send-notification`: "Your KEY has
been transferred" (`keyTransferredTitle` / `keyTransferredBody`, `{{number}}` = the KEY number;
`data.type` = `key`, tapping opens My KEY). Nothing is sent to deleted accounts. Uses the same Vault
secrets as chat notifications.

#### Referral notifications

The database tells the **referrer** about their introductions through `send-notification`
(`send_referral_push()`, `data.type` = `referral`, tapping opens Referral). The friend is
never named. Nothing is sent for cancelled introductions or to deleted accounts.

| Notification | Keys | When |
|---|---|---|
| Number used | `referralUsedTitle` / `referralUsedBody` | `referrals_notify_push` trigger: a new introduction is recorded |
| Hold started | `referralHoldTitle` / `referralHoldBody` | trigger: `hold_until` is set (KEY purchase and first paid charge both confirmed) |
| Month earned | `referralEarnedTitle` / `referralEarnedBodyGoogle`, `…BodyApple`, `…BodyNoMembership` (store of the member's latest subscription) | pg_cron job `referral-earned` (hourly at :15, `send_referral_earned_pushes()`): `hold_until` passed. Once per introduction (`referrals.earned_notified_at`) |
| Month applied | `referralAppliedTitle` / `referralAppliedBodyGoogle`, `…BodyApple` | `referral_mark_applied()`: Google deferral done, or the Apple offer showed on the subscription |

English, French and Spanish texts are built into `_shared/push.ts`.

### Functions the app calls (RPC)

All require a signed-in member and act only on that member's own data.

| Function | Does |
|---|---|
| `list_members()` | The member directory: every other member's `id`, `full_name`, `membership_id`, and `allow_messages`. Leaves out deleted members and members with `show_in_member_list` off. |
| `get_or_create_direct_conversation(other_id)` | Returns the 1:1 chat with that member, creating it (with both members) on first use. Refuses with `messages_off` if either member has `allow_messages` off. |
| `list_conversations()` | The inbox, latest first: the other member (with their `allow_messages`), the last message, and `unread_count`, all counted after the member's `cleared_at`. A cleared chat with nothing new still shows (last message columns null); a removed chat shows again once a new message arrives. |
| `send_media_message(conv, kind, caption, storage_path, mime_type, size_bytes, width, height, duration_ms)` | Saves an image/video message and its attachment together, after the file is uploaded. Refuses if the file is missing or the path/type is wrong. |
| `mark_conversation_read(conv)` | Moves the member's read marker to now (never backwards). |
| `clear_conversation(conv)` | "Clear chat" for the member only: sets `cleared_at` and the read marker to now (and clears `removed_at`). The history is hidden from them by the messages read policy; the chat stays in their inbox. Nothing is deleted. |
| `remove_conversation(conv)` | "Remove" (delete the chat for me): like `clear_conversation` and also sets `removed_at`, so the chat leaves the inbox until a new message arrives. Nothing is deleted. |
| `delete_message(msg)` | Deletes one of the member's own messages for both people by setting `deleted_at` (soft delete: text, attachments and files are kept and can be retrieved; restore by clearing `deleted_at`). Refuses another member's message; does nothing if already deleted. |
| `edit_message(msg, new_body)` | Edits the text (or image/video caption) of one of the member's own messages and sets `edited_at`. No time limit. Text is trimmed; a text message can't be emptied (an empty caption becomes null); max 1000 characters. Refuses another member's message, a deleted message, or while either member has blocked the other or has `allow_messages` off. Unchanged text does nothing. |
| `register_push_token(p_token, p_platform)` | Saves this device's FCM token for the member (takes over the row if another account used the device before). |
| `unregister_push_token(p_token)` | Removes this device's token if it is the member's (sign out, account deletion). |
| `get_my_membership()` | The member's membership: `is_member`, `platform`, `product_id`, `plan_id`, `status`, `expires_at`, `auto_renew` from their best subscription (one with access first, then the latest expiry). No row = never subscribed. |
| `delete_my_account()` | Soft-deletes the member and frees their email: sets `profiles.deleted_at`, saves the email in `profiles.deleted_email`, swaps the auth email for a placeholder (`deleted+<user id>@deleted.invalid`), bans their auth user so they can't sign in again, and ends their sessions. All their data stays (earlier chat messages remain visible to the other member). Deleted members are left out of `list_members()`. Signing up again with the same email creates a brand-new account; old data does not carry over. The team can restore the old account by clearing `profiles.deleted_at` and `auth.users.banned_until` and copying `deleted_email` back, only if no new account has taken that email. |

| `register_key(p_key_number, p_code, p_replace, p_reason)` | Registers a KEY with its scratch-off code, claims a given-away KEY with its transfer code, or (with `p_replace` true and `p_reason` `lost` / `damaged`) registers a replacement and deactivates the member's old KEY (permanently: the 15-day reactivation is paused, see below). Returns a word: `registered`, `replaced`, `transferred`, `has_key` (member already holds another KEY: ask if this one replaces it), `transfer_has_key` (right transfer code, but the member already holds a KEY: they give theirs away first), `own_key`, `already_registered` (right code, KEY already held by someone else), `key_replaced` (KEY was reported lost or damaged), `wrong_code` (counted), `invalid_format`, `too_many_attempts` (5 wrong codes an hour per account; 10 wrong codes a day per KEY only stop further wrong guesses, never a correct code). KEY numbers and codes are accepted with spaces, dashes or lower case. |
| `release_key()` | The KEY holder gives it away: returns a new one-time 12-digit `transfer_code` (shown once, valid 30 days) and `expires_at`. The KEY stays theirs until the new holder enters the code; calling again replaces the code. Membership and rewards stay with the previous holder. |
| `cancel_key_release()` | Cancels the open transfer code. |
| `get_my_key()` | The member's registered KEY: `key_number`, `registered_at`, `release_expires_at` (set while a transfer code is open), and `request_id`, `request_created_at`, `request_objection_ends_at` while someone has an open transfer request for it. No row = none. |
| `request_key_transfer(p_key_number, p_code, p_note)` | Asks for a KEY whose holder is unavailable: the KEY's scratch-off code and a note (1 to 1000 characters). Returns `requested` (holder notified, 14 days to object), `not_registered` (nobody holds it: register it), `key_replaced`, `own_key`, `has_key` (give your KEY away first), `already_requested` (you have an open request), `request_open` (someone else has), `invalid_note`, or `wrong_code` / `invalid_format` / `too_many_attempts` with the same limits as `register_key()`. |
| `object_key_transfer(p_request)` | The holder keeps the KEY: the request becomes `objected` and the requester is notified. |
| `cancel_key_transfer_request()` | The requester withdraws their open request. |
| `get_my_transfer_request()` | The requester's latest request (`id`, `key_number`, `status`, `created_at`, `objection_ends_at`, `decided_at`) while it is `pending`, or for 14 days after it was `objected`, `rejected` or `closed`. No row = nothing to show. |
| `apply_referral(p_key_number)` | Referral from the Referral screen (a number given at sign-up is recorded by `handle_new_user` from the `referral_key` sign-up metadata; a wrong one is skipped without blocking sign-up): the referrer's visible KEY number. Returns `applied`, `invalid_format`, `not_found` (no registered KEY with that number and no KEY replaced less than 90 days ago, or its holder deleted their account), `own_key`, `already_referred` (the member already has a referrer), `too_late` (the member already has a store subscription). A KEY the member registered before applying still counts. |
| `get_my_referrals()` | The member's referral picture (jsonb): `referred_by` (KEY number), `pending_months`, `earned_months` (incl. redeemed), `redeemed_months`, `outstanding_months` (earned, not redeemed) and `introductions` (`state`, `months`, `key_confirmed`, `charge_confirmed`, `hold_until`, `redeemed_at`, `created_at`; no names). Cancelled ones are listed with `state` `cancelled` and no reason, and left out of the totals. |

Block and unblock are plain insert/delete on `blocked_members` (no RPC).

Internal helpers used by the security rules: `is_conversation_member(conv)`,
`is_chat_folder_member(folder)`, `is_blocked_in_conversation(conv)`,
`is_messaging_off_in_conversation(conv)` (either member has `allow_messages` off: no sends, uploads or edits),
`conversation_cleared_at(conv)` (members read only messages after their own `cleared_at`).

Not created yet, because the client hasn't agreed the rules: ordering.

## Migrations

All schema changes live in `supabase/migrations/` and are applied in filename order.

| Migration | Status |
|---|---|
| `20261117100945_members_and_settings.sql` | applied (17 Nov 2026) |
| `20261117101054_harden_policies.sql` | applied (17 Nov 2026) |
| `20261118052743_user_settings_columns.sql` | applied (18 Nov 2026) |
| `20261118100359_list_members_rpc.sql` | applied (18 Nov 2026) |
| `20261119040231_member_chat.sql` | applied (19 Nov 2026) |
| `20261119040719_chat_media.sql` | applied (19 Nov 2026) |
| `20261119051814_chat_unread_counts.sql` | applied (19 Nov 2026), also removes the unsafe read-marker update policy from `member_chat` |
| `20261119090945_feedback.sql` | applied (19 Nov 2026) |
| `20261119102015_chat_blocking.sql` | applied (19 Nov 2026), adds `blocked_members` and stops sends/uploads while blocked |
| `20261119104031_delete_account.sql` | applied (19 Nov 2026), first version of `delete_my_account()` (hard delete); replaced by the next migration |
| `20261119104201_soft_delete_account.sql` | applied (19 Nov 2026), account deletion becomes a soft delete: adds `profiles.deleted_at`, bans the auth user, hides deleted members from `list_members()`, removes the chat-media delete policy |
| `20261119104944_reactivate_account.sql` | applied (19 Nov 2026), adds `reactivate_account()`: signing up again with a deleted account's email and original password reactivates it |
| `20261119111618_chat_privacy_settings.sql` | applied (19 Nov 2026), adds `profiles.show_in_member_list` / `allow_messages`; `list_members()` hides opted-out members; new chats refused when messages are off. Accidentally dropped the deleted-member filter from `list_members()` |
| `20261119111735_list_members_hide_deleted.sql` | applied (19 Nov 2026), restores the deleted-member filter in `list_members()` |
| `20261120053140_user_settings_show_clock_face.sql` | applied (20 Nov 2026), adds `user_settings.show_clock_face` (Settings → clock face on/off) |
| `20261120085547_chat_delete_message.sql` | applied (20 Nov 2026), first version of `delete_message()`: cleared the text and removed attachments/files; replaced by the next migration |
| `20261120090217_chat_keep_deleted_messages.sql` | applied (20 Nov 2026), message deletion becomes a soft delete: `delete_message()` only sets `deleted_at` and keeps everything; removes the chat-media delete policy and restores the non-empty text check |
| `20261120090533_chat_read_receipts_typing.sql` | applied (20 Nov 2026), publishes `conversation_members` to Realtime (live read receipts) and adds `realtime.messages` policies for the private `typing:<conversation_id>` broadcast channel |
| `20261123052331_deleted_account_frees_email.sql` | applied (23 Nov 2026), deleting an account frees its email (saved in new `profiles.deleted_email`, placeholder on the auth user) so the same email can sign up as a new account; frees the emails of already-deleted accounts; drops `reactivate_account()` (signed-out password check) |
| `20261123063940_teaching_progress.sql` | applied (23 Nov 2026), new `teaching_progress` table for the Brain De Fogger™ lessons (status, current lesson and step, finished lessons) with row-level security |
| `20261124082522_chat_edit_message.sql` | applied (24 Nov 2026), adds `edit_message()`: members edit the text/caption of their own messages (no time limit), setting `edited_at` |
| `20261124085835_chat_clear_and_remove.sql` | applied (24 Nov 2026), adds `conversation_members.cleared_at` / `removed_at`, `clear_conversation()` and `remove_conversation()` (both for the member only, nothing deleted); the messages read policy hides messages before the member's `cleared_at`; `list_conversations()` respects both |
| `20261124091900_list_members_has_chat.sql` | applied (24 Nov 2026), `list_members()` also returns `has_chat`, so the app shows "not accepting messages" only when a message would really be refused (including chats removed from the inbox) |
| `20261124092622_chat_messages_off_both_ways.sql` | applied (24 Nov 2026), `allow_messages` off now stops all messaging both ways in every chat (sends, uploads, edits, opening a chat), like a block; `list_conversations()` returns `member_allow_messages`; removes `has_chat` from `list_members()` again |
| `20261125100531_membership_store_subscriptions.sql` | applied (25 Nov 2026), membership linked to the member's account: `store_subscriptions` (verified App Store / Google Play subscriptions, members read their own, only the edge functions write), `store_events` (store notification log, service role only) and `get_my_membership()` |
| `20261126075858_qr_links.sql` | applied (26 Nov 2026), booklet QR groundwork: `qr_links` (where each printed QR code goes, public read, team edits in the dashboard), seeded with the placeholder `booklet` → `BrainDeFogger` |
| `20261126113257_qr_links_lessons.sql` | applied (26 Nov 2026), adds booklet QR codes `lesson1`…`lesson8` → `BrainDeFogger/1`…`/8` (each opens one Brain De Fogger™ lesson) |
| `20261127075704_app_languages.sql` | applied (27 Nov 2026), `app_languages`: translations the app downloads at start-up so a language can be added or corrected without a release (public read of enabled rows, team edits in the dashboard) |
| `20261130110019_push_notifications.sql` | applied (30 Nov 2026), push notifications: `push_tokens`, `register_push_token()` / `unregister_push_token()`, `profiles.chat_notifications`, and the `messages_notify_push` trigger that calls `chat-notify` through `pg_net` |
| `20261130110601_pg_net_extensions_schema.sql` | applied (30 Nov 2026), moves `pg_net` from `public` to the `extensions` schema |
| `20261201064045_membership_notifications.sql` | applied (1 Dec 2026), membership push notifications (renewed, payment problem, ending soon, expired); adds `store_subscriptions.expiry_reminder_for`, `send_membership_push()`, `send_membership_reminders()`, the `store_subscriptions_notify_push` trigger and the hourly pg_cron job `membership-reminders` |
| `20261202091502_profiles_email_notifications.sql` | applied (2 Dec 2026), adds `profiles.email_notifications` (member's email notification switch, default on) |
| `20261207070121_key_registration.sql` | applied (7 Dec 2026), KEY registration: `keys`, `key_events`, `key_attempts`, `key_number_seq`, `generate_keys()` (team), `register_key()`, `release_key()`, `cancel_key_release()`, `get_my_key()` and the helpers `random_digits()` / `format_key_code()` |
| `20261207102125_key_transfer_notification.sql` | applied (7 Dec 2026), push to the previous holder when a KEY is transferred: `notify_key_transferred()` and the `key_events_notify_transfer` trigger |
| `20261208043159_chat_moderation.sql` | applied (8 Dec 2026), chat safety: reports (`report_chat`), reported message hidden until reviewed, community rules before the first message, mute / suspend / warn, moderator functions and audit log |
| `20261208044211_chat_moderation_dashboard.sql` | applied (8 Dec 2026), for the dashboard: `moderation_restricted_members()`, `moderation_action_log()`, moderators may open photos/videos in a report's context |
| `20261208045954_admin_roles.sql` | applied (8 Dec 2026), admin accounts and roles: `admin_users` (owner / support, replaces `chat_moderators`), `admin_audit_log`, `admin_role()`, `is_owner()`, `list_admins()`, `set_admin_role()`, `remove_admin()`, `admin_audit_entries()`, `find_user_id_by_email()` (service role) |
| `20261208061517_admin_keys.sql` | applied (8 Dec 2026), KEYs in the admin dashboard: `key_batches`, `keys.batch_id`, `is_admin()`, `admin_generate_key_batch()` (owner), `admin_key_batches()`, `admin_find_keys()`, `admin_key_detail()` |
| `20261208062401_admin_keys_list.sql` | applied (8 Dec 2026), `admin_find_keys(query, status, max_rows)` lists every KEY by default with an optional status filter (replaces `admin_find_keys(text)`) |
| `20261208062822_key_codes_viewable.sql` | applied (8 Dec 2026), owners can see registration codes: Vault secret `key_code_secret`, `keys.code_encrypted`, `generate_keys()` stores the encrypted code, `admin_reveal_key_code()`, `admin_batch_codes()` (both owner only, logged); `code_stored` in `admin_find_keys()` / `admin_key_detail()` |
| `20261208064141_key_qr_test_batches.sql` | applied (8 Dec 2026), test batches (`key_batches.is_test`; only they may use the Supabase QR address), `admin_generate_key_batch(count, label, qr_base, test)`, `is_test` in `admin_key_batches()`, `qr_base` / `is_test` in `admin_key_detail()` batch |
| `20261208080240_chat_moderation_live_status.sql` | applied (8 Dec 2026), a moderator's action reaches the member's app live: `profiles` joins the realtime publication (members see only their own row), and a warning touches the member's profile so the app reloads `my_chat_status()` |
| `20261208091444_key_register_fixes.sql` | applied (8 Dec 2026), `register_key()`: a correct code is never blocked by the per-KEY attempt limit (strangers could lock a buyer out), and a member who holds a KEY can't claim another by transfer (`transfer_has_key`) |
| `20261208094432_key_reactivation.sql` | applied (8 Dec 2026), deactivated (lost/damaged) KEYs become unregistered again after 15 days: `key_reactivate_after()`, `reactivate_key()`, `reactivate_due_keys()` and the hourly pg_cron job `reactivate-keys`; `register_key()` reactivates a due KEY itself; `admin_reactivate_key()` (Owner + Support, logged); `reactivates_at` in `admin_key_detail()`; key event `reactivated` |
| `20261208103851_key_reactivation_paused.sql` | applied (8 Dec 2026), pauses the 15-day reactivation (Sam: a replaced KEY can't be registered again): unschedules `reactivate-keys`, `register_key()` no longer reactivates (code kept, commented out) |
| `20261208104309_key_transfer_requests.sql` | applied (8 Dec 2026), transfer requests when the holder is unavailable: table `key_transfer_requests`, `request_key_transfer()`, `object_key_transfer()`, `cancel_key_transfer_request()`, `get_my_transfer_request()`, `get_my_key()` gains `request_*`, `admin_key_transfer_requests()`, `admin_decide_key_transfer()` (Owner + Support, logged), helper `send_key_push()`, trigger `keys_close_transfer_requests`; key events `transfer_requested` / `transfer_objected` / `transfer_rejected` / `transfer_cancelled` |
| `20261208110453_key_free_replacement.sql` | applied (8 Dec 2026), free replacement for a defective KEY: `replace_reason` allows `defective`, `admin_replace_key()` (Owner + Support, logged as `key_replaced_free`, push to the member) |
| `20261208111617_referrals.sql` | applied (8 Dec 2026), Referral: `referrals` table, `apply_referral()`, `get_my_referrals()`, triggers `referrals_set_hold`, `key_events_referral`, `store_subscriptions_referral` |
| `20261208114025_referral_at_signup.sql` | applied (8 Dec 2026), the sign-up form's KEY number (`referral_key` metadata) is recorded by `handle_new_user`; shared checks in `record_referral()` (internal) |
| `20261208115219_referral_cancellations.sql` | applied (8 Dec 2026), a pending introduction is cancelled on refund (`store_subscriptions_referral_refund`) or account deletion (`profiles_referral_deleted`); `get_my_referrals()` lists cancelled ones |
| `20261208115423_admin_referrals.sql` | applied (8 Dec 2026), dashboard Referrals page: `admin_referrals()` (Owner + Support), `admin_cancel_referral()` (Owner + Support), `admin_set_referral_months()` and `admin_mark_referral_redeemed()` (Owner), all logged in `admin_audit_log` |
| `20261210040323_referral_one_month.sql` | applied (10 Dec 2026), every introduction earns exactly 1 month (`months = 1` check); `admin_set_referral_months()` dropped |
| `20261210042224_referral_notifications.sql` | applied (10 Dec 2026), push to the referrer: friend used their KEY number and 30-day hold started (`referrals_notify_push` trigger, `notify_referral_change()`), month earned (hourly pg_cron job `referral-earned`, `send_referral_earned_pushes()`, once per introduction via `referrals.earned_notified_at`); helper `send_referral_push()` (data.type `referral`) |
| `20261210045337_referral_store_rewards.sql` | applied (10 Dec 2026), applying months in the stores and KEY checkout: `referrals.offer_claimed_at`; `referral_mark_applied()`, `referral_months_due_google()`, `run_referral_apply_google()` + hourly pg_cron job `referral-apply-google`; Apple `claim_referral_offer()` + trigger `store_subscriptions_referral_offer` (`referral_offer_redeemed()`); `notify_membership_change()` skips "renewed" after a deferral; platform wording in `send_referral_earned_pushes()`; `record_checkout_referral()`, `link_checkout_referral()`, `handle_new_user()` links checkout introductions |
| `20261210085738_structured_feedback.sql` | applied (10 Dec 2026), the Feedback screen becomes the structured survey: new `feedback` answer columns + `consent_at`, old `topic`/`rating`/`message` optional; `admin_feedback()` (anonymised) and `admin_set_feedback_status()` for the dashboard |
| `20261210092019_feedback_spend_aud.sql` | applied (10 Dec 2026), `feedback.spend` ranges are in A$ (column comment only) |
| `20261211051709_referral_replaced_key_90_days.sql` | applied (11 Dec 2026), a KEY replaced (lost, damaged or defective) less than 90 days ago still works as a referrer's KEY number: `referral_key_owner()` (internal), used by `record_referral()` and `record_checkout_referral()` |
| `20261211054935_key_replacement_flag.sql` | applied (11 Dec 2026), repeated replacements flagged for review: `key_replacements_12m()` (internal, 2+ lost/damaged in 12 months), index `key_events_replaced_by_user`; `owner_replacements` / `owner_flagged` and status `flagged` in `admin_find_keys()`; `owner.replacements` / `owner.flagged` in `admin_key_detail()` |
| `20261211054958_key_replacement_flag_fix.sql` | applied (11 Dec 2026), fixes the `flagged` filter in `admin_find_keys()` |

File version numbers match the project's migration history, so `supabase migration list`
shows local and remote in step.

Add a change:

```sh
supabase login
supabase link --project-ref xgujbqsqipsuiibsmcvy
supabase migration new <name>     # write SQL in the new file
supabase db push                  # apply to the remote project
```

Never edit a migration that has already been applied. Add a new one instead.

## Edge functions

Source in `supabase/functions/` (shared code in `_shared/`). Deploy with
`supabase functions deploy <name>`; `config.toml` turns the platform JWT check off for the
functions that are not called by a signed-in member (store webhooks, `qr`, push).

| Function | Called by | Does |
|---|---|---|
| `verify-purchase` | the app, with the member's session (JWT check on) | Checks a purchase with Apple / Google and links it to the member. Body `{ platform: 'apple', transactionId }` or `{ platform: 'google', productId, purchaseToken }`. Replies `{ result }`: `verified`, `other_account`, `not_found` or `wrong_product`. |
| `apple-notifications` | App Store Server Notifications V2 | Updates the subscription a notification is about. |
| `google-notifications` | Google Play Real-time developer notifications (Pub/Sub push) | Same for Google; refunds (voided purchases) mark the row `revoked`. |
| `chat-notify` | the `messages_notify_push` trigger (JWT check off; header `x-push-secret`) | Body `{ message_id }`. Sends a push to the chat's other members, except deleted accounts and members with `chat_notifications` off. Data for the app: `type: 'chat'`, `conversation_id`, `sender_id`, `sender_name`, `sender_membership_id`. |
| `send-notification` | the server / team only (JWT check off; header `x-push-secret`) | Any other notification. Body `{ user_ids: [...up to 500], title_key, body_key, params }` (texts translated per member from the `push` keys) or `{ user_ids, title, body }` (same text for everyone), plus optional `data` (strings; the app reads `data.type`). Replies `{ sent, failed, removed }`. |
| `admin-users` | the admin dashboard, with an owner's session (JWT check on; CORS) | `{ action: 'add', email, role: 'owner' \| 'support', fullName?, password }`: creates the account with that password (hidden from the members' list, messages off) or gives an existing account the role (keeps its password); replies `{ result: 'created' \| 'granted' }`. `{ action: 'set_password', userId, password }`: new password for an administrator (only administrator accounts). Errors `not_owner`, `already_admin`, `not_admin`, `invalid_email`, `invalid_role`, `weak_password`. Logged in `admin_audit_log`. |
| `apply-referral-months` | pg_cron job `referral-apply-google` (JWT check off; header `x-push-secret`) | Referral on Android: defers each earned month onto the referrer's active Google subscription and marks it applied. Replies `{ applied, failed }`. |
| `referral-offer` | the app, with the member's session (JWT check on) | Referral on iPhone / iPad: claims an earned month and signs the `referral_free_month` promotional offer (In-App Purchase key). Replies `{ result: 'ok', productId, offerId, jws }` or `{ result: 'nothing_to_claim' \| 'no_subscription' \| 'offer_pending' }`. |
| `qr` | anyone scanning a booklet QR (JWT check off) | `GET ?c=<code>`: redirects to the code's `qr_links.target` (a web address, or `wheelwise://qr/<code>` for an app screen). `GET ?k=<KEY number>` (a KEY's QR): redirects to `wheelwise://key/<number>`, which opens KEY registration in the app with the number filled in. Unknown code: "not active yet" page. |

The webhooks never trust the notification itself: they only use it to find which subscription
changed, then read its current state from Apple / Google's API. A forged call can't grant or
change a membership. The Google URL also carries a secret (`?secret=<STORE_WEBHOOK_SECRET>`); the
Apple URL doesn't need one.

### Secrets (Dashboard → Edge Functions → Secrets, or `supabase secrets set`)

| Secret | Value |
|---|---|
| `APPLE_ISSUER_ID` | App Store Connect → Users and Access → Integrations → In-App Purchase: Issuer ID |
| `APPLE_KEY_ID` | the In-App Purchase key's Key ID (same page; generate a key if there is none) |
| `APPLE_PRIVATE_KEY` | full contents of the downloaded `SubscriptionKey_<KEY_ID>.p8` |
| `APPLE_BUNDLE_ID` | the iOS app's bundle id (must match the app in App Store Connect): `com.crest.wheelwise.demo` while testing in Crest's demo account, `com.wheelwise.app` in the client's account (see WheelUI `docs/STORE_ACCOUNTS.md`) |
| `GOOGLE_SERVICE_ACCOUNT_JSON` | full JSON key of a Google Cloud service account with the Google Play Android Developer API enabled, invited in Play Console → Users and permissions with *View financial data* and *Manage orders and subscriptions* |
| `GOOGLE_PACKAGE_NAME` | the Android application id: `com.crest.wheelwise.demo` (demo account), `com.wheelwise.app` (client's account) |
| `STORE_WEBHOOK_SECRET` | a long random string (e.g. `openssl rand -hex 32`), also put in the Google webhook URL |
| `FCM_SERVICE_ACCOUNT` | full JSON key of the Firebase project's service account (Firebase → Project settings → Service accounts → Generate new private key). Currently the `wheelwise-dev` project. |
| `PUSH_WEBHOOK_SECRET` | a long random string; the same value must be in Vault as `push_webhook_secret` (the trigger sends it in `x-push-secret`) |

`SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` are provided automatically.

### Store setup

- **Products**: create the auto-renewable subscription `com.wheelwise.membership.monthly` in App
  Store Connect (one subscription group) and Google Play Console (one monthly base plan). The ids must match `_shared/products.ts` and the app's
  `src/constants/membership.ts`.
- **Apple notifications**: App Store Connect → the app → App Information → App Store Server
  Notifications → Version 2, production and sandbox URL:
  `https://xgujbqsqipsuiibsmcvy.supabase.co/functions/v1/apple-notifications`
- **Google notifications**: create a Pub/Sub topic, grant
  `google-play-developer-notifications@system.gserviceaccount.com` *Pub/Sub Publisher* on it, add a
  **push** subscription to
  `https://xgujbqsqipsuiibsmcvy.supabase.co/functions/v1/google-notifications?secret=<STORE_WEBHOOK_SECRET>`,
  then Play Console → Monetization setup → Real-time developer notifications → that topic
  (use "Send test notification"; it shows in `store_events` as `TEST`).
- **Referral (Apple)**: on the subscription in App Store Connect → Subscription Prices →
  Promotional Offers, create offer id **`referral_free_month`**: type *Free*, duration *1 month*.
  The id must match `REFERRAL_OFFER_ID` in `_shared/apple.ts`. Signed with the same In-App Purchase
  key (`APPLE_KEY_ID` / `APPLE_PRIVATE_KEY`).
- **Referral (Google)**: nothing to create; the service account needs *Manage orders and
  subscriptions* (already required) for the deferral.
- **Testing**: Apple sandbox / TestFlight purchases and Google licence-tester purchases work
  against the same functions; they are saved with `environment = 'sandbox'`.

## Functions, triggers and views (reference copies)

`database/` holds a readable copy of every function and trigger as it exists in the live
project, so they can be reviewed without digging through migrations:

- `database/functions/<name>.sql`: one file per function in the `public` schema. Each has a
  header (what it does, where the app uses it, which migration created it, who may call it),
  the exact live definition, and its grants.
- `database/triggers.sql`: every trigger and which function it runs.
- Views: there are none yet.

These are **reference only**. The migrations are the source of truth: never apply these files,
and change a function by adding a new migration (then update its file here). `public.rls_auto_enable()`
and the `ensure_rls` event trigger come from Supabase's project setup, not from our migrations.

Refresh check: each file's definition matches `pg_get_functiondef()` / `pg_get_triggerdef()`
on the live database (last checked 19 Nov 2026; `delete_my_account` re-checked 23 Nov 2026;
`get_my_membership` and `store_subscriptions_updated_at` added 25 Nov 2026;
`register_push_token`, `unregister_push_token`, `notify_new_message` and `messages_notify_push`
added 30 Nov 2026).

## Claude Code

`.mcp.json` connects Claude Code to this project through the Supabase MCP server. Run
`claude /mcp`, choose **supabase**, then **Authenticate**.
