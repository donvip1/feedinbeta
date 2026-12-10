# FeedIn Chat — Two-Device Test Plan

> **Status: NOT RUN YET.** This test has not been run. It needs Don V I P (phone,
> FeedIn mobile app) and his tester (web app, same Supabase backend,
> project feedin-live) on real devices at the same time.

## Setup (both, before starting)

- [ ] Both signed in — Don V I P on the mobile app, tester on the web app
      (`https://feedinbeta-donvip-8956s-projects.vercel.app/`).
- [ ] Both in the same 1-to-1 chat conversation (create one if needed).
- [ ] Both devices have internet. Note the time each step is done.

## What we already know from the code (read before testing)

- There is **no database trigger, webhook, or `pg_net` call** that fires
  `send-message-push` when a message is inserted. Nothing server-side
  invokes it.
- The **only** call site is the mobile app:
  `native/flutter/lib/src/core/sync/sync_service.dart` (`_replayMessage`,
  line ~183) invokes `send-message-push` best-effort after replaying a
  queued (offline/outbox) message. The web app **never** invokes it, and
  the V2 `send_message` RPC path never invokes it either.
- So expect: push notifications may arrive for messages sent from mobile
  via the outbox path, but **do not expect a push when the message is sent
  from the web app**. If a web-sent message still produces a phone
  notification, note it — that would mean something outside this code is
  sending it.

## Test 1 — Text message, web → mobile

- [ ] **Tester (web):** send "Test 1 web→mobile — hello from web".
- [ ] **Don V I P (mobile):** message appears in the chat, correct text,
      within a few seconds, while the app is open.

## Test 2 — Text message, mobile → web

- [ ] **Don V I P (mobile):** send "Test 2 mobile→web — hello from mobile".
- [ ] **Tester (web):** message appears in the chat, correct text, within a
      few seconds, while the web app is open.

## Test 3 — Photo, web → mobile

- [ ] **Tester (web):** send a photo in the chat.
- [ ] **Don V I P (mobile):** photo appears and loads (not a broken
      thumbnail, not blank).

## Test 4 — Photo, mobile → web

- [ ] **Don V I P (mobile):** send a photo in the chat.
- [ ] **Tester (web):** photo appears and loads in the web chat.

## Test 5 — Voice note, web → mobile

- [ ] **Tester (web):** send a voice note (if the web app offers recording;
      if not, write down that web voice sending is unavailable and skip).
- [ ] **Don V I P (mobile):** voice note appears and plays with sound.

## Test 6 — Voice note, mobile → web

- [ ] **Don V I P (mobile):** send a voice note.
- [ ] **Tester (web):** voice note appears and plays with sound in the web
      chat.

## Test 7 — Typing indicator

- [ ] **Tester (web):** start typing (do not send yet).
- [ ] **Don V I P (mobile):** "typing…" indicator appears on the mobile
      chat, then disappears when the tester stops / sends.
- [ ] **Don V I P (mobile):** start typing.
- [ ] **Tester (web):** "typing…" indicator appears on the web chat.

## Test 8 — Read receipts (ticks)

- [ ] **Don V I P (mobile):** send a text. Note the ticks shown (sent /
      delivered / read).
- [ ] **Tester (web):** open the chat and read it.
- [ ] **Don V I P (mobile):** ticks change to "read" after the tester has
      read it.
- [ ] Repeat in reverse: tester sends, Don V I P reads on mobile, tester
      checks the ticks change on web.

## Test 9 — Offline send, then reconnect

- [ ] **Don V I P (mobile):** turn on airplane mode (or turn off Wi-Fi /
      mobile data), send "Test 9 offline — sent while offline", keep the
      app open.
- [ ] Turn internet back on and wait up to 1 minute.
- [ ] **Tester (web):** the offline message arrives.
- [ ] **Don V I P (mobile):** the message shows as sent (not stuck on
      sending / failed).

## Test 10 — Push notification with the receiving app closed

- [ ] **Don V I P (mobile):** fully close / force-quit the mobile app
      (not just backgrounded).
- [ ] **Tester (web):** send "Test 10 push — app closed".
- [ ] **Don V I P (mobile):** a FeedIn push notification appears on the
      phone (lock screen / notification shade) within ~30 seconds.
- [ ] Tap the notification — it opens the app to the right chat.
- [ ] **Expected result per the code:** this push is **not** expected to
      arrive for a web-sent message, because the web app never invokes
      `send-message-push` and no server trigger exists. Record pass or
      fail honestly — a fail here confirms the wiring gap.
- [ ] Repeat in reverse if useful: tester closes the web tab entirely,
      Don V I P sends from mobile, tester reopens the tab and checks
      whether the message is there (a browser push is not expected;
      the message arriving on reopen is the pass condition).

## How to report results

For each test write **PASS** or **FAIL** plus one line of what actually
happened (e.g. "arrived after 40 s", "photo showed as grey box",
"no notification at all"). Send the filled-in list back — do not just
say "it worked".

## Known gaps this test is designed to expose

1. No server-side trigger for `send-message-push` — pushes depend entirely
   on the sender's client invoking the function.
2. Web never invokes `send-message-push` — web → mobile push is not wired.
3. The V2 `send_message` RPC path never invokes it — only the mobile
   legacy outbox replay path does.
