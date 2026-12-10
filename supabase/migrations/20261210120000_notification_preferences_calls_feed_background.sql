-- feedIn native: per-type notification preferences for the voice-call spec.
--
-- Adds the toggles the Notifications settings screen was missing:
--   * calls_enabled             — incoming voice/video call alerts
--   * feed_system_enabled       — feed updates + system announcements (the
--                                 feed bell's scope, not messages)
--   * background_running_enabled — keep the app running in the background so
--                                 messages and calls arrive while minimized
--                                 or closed
--
-- All three default to true, matching the spec (messages, calls, mentions,
-- feed/system and background running are all ON by default). `mentions_enabled`
-- already existed as a column (and in the Dart model) — it was only folded
-- into the "Comments & mentions" UI row, which the screen now splits.
--
-- Safe to re-run: `add column if not exists` on the existing table.

alter table public.notification_preferences
add column if not exists calls_enabled boolean not null default true,
add column if not exists feed_system_enabled boolean not null default true,
add column if not exists background_running_enabled boolean not null default true;
