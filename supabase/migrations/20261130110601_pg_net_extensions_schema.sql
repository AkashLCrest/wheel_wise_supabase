-- pg_net was created in public by 20261130110019_push_notifications; keep
-- extensions out of the API schema. Its functions stay in the `net` schema,
-- so notify_new_message() is unchanged.
drop extension if exists pg_net;
create extension pg_net with schema extensions;
