# Phase 3 plan - push notifications for friend requests and DMs

Status: PLAN ONLY. Nothing here has been written to the database, deployed, or
added to the app. Every step needs an explicit yes.

Date: 2026-12-03. Branch `prism/v2-reskin`, base `6b5b1ab7`.

---

## 1. Investigation findings (read-only, verified today)

| # | Question | Answer |
|---|----------|--------|
| 1 | Is `pg_net` enabled? | Yes. `pg_net` and `pg_cron` both present in `pg_extension`. |
| 2 | Does any migration already call an edge function from the DB? | Yes. `20261114_latest_releases_cron.sql` uses Vault + `net.http_post`; `20261037_push_brain.sql` adds `public.app_secrets` and `public.call_edge_function(name, body)`, which reads `functions_base` + `push_cron_token` and posts `Authorization: Bearer <token>`. Reuse this, do not invent another. |
| 3 | `admin_push_events` shape / how a send is closed | `id, actor_id, event, mode, target, kind, title, body, tokens, sent, failed, dry_run, error, created_at`. Only `mode:"update"` writes one today: it *claims* a row before the send loop (`sent: 0`) and *closes* it after with `sent/failed/error`. `mode:"users"` and `mode:"broadcast"` write nothing. |
| 4 | `push_settings.sending_enabled` | `true` (updated 2026-11-25). Kill switch is live and honoured by push-send with a 409. |
| 5 | `device_tokens` | Columns: `id, user_id, token, platform, app_version, enabled, created_at, updated_at, last_nudged_at`. Current rows: 16 enabled, all `android`; 23 disabled. No `ios` / `desktop` rows. |
| 6 | Are notification prefs server-side? | Yes, partly. `notification_settings` (46 rows) mirrors the device gate: `off_kinds text[], quiet_enabled, quiet_start_minute, quiet_end_minute, tz_offset_minutes, tone`, written by `sync_notification_settings` from `NotificationSync.push`. The client gate is still authoritative on-device; the mirror is what a server-side sender can read. |
| 7 | `NotificationKind` / channel mapping | `updates, releases, downloads, social, announcements`. push-send sets `data.kind` and uses the same string as the Android `channel_id`. `social` is the DM/chat bucket the app already filters on. |
| 8 | How does a tap route today? | `PushRoute.resolve` is priority-ordered: `sender_uid` -> DM, `group_id` -> group, `room_code` -> room, `kind=updates` -> Updates screen, `entity_id` -> details. `sender_uid` alone is enough for a DM. **There is no friend-request destination**, so a friend-request push needs a small client addition (see 9.3). |

Also confirmed: no triggers exist on `friendships`, `dm_messages` or
`dm_threads`; `dm_messages` and `friendships` are in the `supabase_realtime`
publication; `app_secrets` holds exactly `functions_base` and
`push_cron_token`.

One design consequence worth stating plainly: **read state is device-local**
(`SharedPreferences` cursor `social_read_v1_<threadId>`), so the server cannot
know whether the recipient has the thread open or has read it. "Do not notify
someone who is already in that thread" is therefore enforced client-side
(`ActiveThread.isOpen` skips the banner, and foreground alerts are already
disabled via `setForegroundNotificationPresentationOptions(alert: false)`),
not by the trigger.

---

## 2. Trigger shape

Two `AFTER INSERT` triggers, both `SECURITY DEFINER`, `search_path` pinned, no
secret in the body, every body wrapped so it can never abort the write.

```sql
-- friend request
create trigger friendships_notify_request
  after insert on public.friendships
  for each row
  when (new.status = 'pending')
  execute function public.notify_friend_request();

-- direct message
create trigger dm_messages_notify
  after insert on public.dm_messages
  for each row
  execute function public.notify_dm_message();
```

```sql
create or replace function public.notify_friend_request()
returns trigger
language plpgsql
security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  begin
    perform public.social_push_enqueue(
      'friend_request',
      new.requester_id,
      new.addressee_id,
      new.requester_id::text
    );
  exception when others then
    raise warning 'friend request push skipped: %', sqlerrm;
  end;
  return new;
end;
$$;
```

`notify_dm_message()` is the same shape with `'dm'` and the thread id, see
section 4 for recipient resolution. The insert always commits; the push is a
best-effort side effect inside it.

---

## 3. Transport

Reuse the existing DB -> edge-function path:

* `public.social_push_enqueue(kind, sender, recipient, entity_id)` decides
  *whether* to push (flag, prefs, quiet hours, block, cooldown) and, when it
  should, calls the existing `public.call_edge_function('push-send', body)`
  and records a `social_push_guard` row with the returned `pg_net` request id.
* `call_edge_function` already reads `functions_base` and `push_cron_token`
  from `app_secrets`; the key never appears in SQL, in this repo, or in a
  function body.
* Body sent to push-send:

```json
{
  "mode": "users",
  "user_ids": ["<recipient>"],
  "kind": "social",
  "title": "@riya wants to be friends",
  "body": "Tap to accept or skip.",
  "id": "fr:<requester>:<addressee>",
  "ledger": { "event": "social", "target": "friend_request:<requester>" },
  "data": { "sender_uid": "<requester>", "sender_name": "riya",
            "avatar": "<url>", "route": "friends_requests" }
}
```

Two additive changes to `supabase/functions/push-send/index.ts` are required,
and they are the only edge-function edits in this plan:

1. **Accept the cron token.** Today push-send authorises only the service-role
   key or an admin user; push-brain holds the service-role key, the database
   does not. Add
   `const isCron = cronToken.length > 0 && auth === \`Bearer ${cronToken}\`;`
   with `PUSH_CRON_TOKEN` read from env, same as push-brain already does.
   No existing caller changes behaviour.
2. **Write a ledger row for `mode: "users"`** when `body.ledger` is present:
   insert the claim (`event`, `mode: "social"`, `target`, `kind: "social"`,
   `tokens`, `sent: 0`) before the send loop and update it with
   `sent/failed/error` after, exactly like the update campaign does today.
   Without `body.ledger`, `mode:"users"` behaves as it does now.

No new edge function is needed, and the service-role key never leaves the
function's own environment.

---

## 4. Recipient resolution

| Case | Recipient | Skip when |
|------|-----------|-----------|
| Friend request | `new.addressee_id` | recipient = sender; a `blocked` row exists in either direction; the pair already has an `accepted` row |
| Direct message | the other participant of `dm_threads` for `new.thread_id`, falling back to parsing `dm:<uid1>_<uid2>` (ids are sorted) when the row is missing | recipient = sender; `dm_threads` has no other participant; a `blocked` row exists in either direction; the message was written by the recipient |

Block check (both directions), used by both paths:

```sql
exists (
  select 1 from public.friendships f
   where f.status = 'blocked'
     and ((f.requester_id = v_sender and f.addressee_id = v_recipient)
       or (f.requester_id = v_recipient and f.addressee_id = v_sender))
)
```

Sender identity for copy: `public.usernames.username` (28 rows). If the sender
has no handle yet, the function skips rather than printing a uid - the owner
asked for an @username and nothing else.

---

## 5. Anti-spam

Concrete rules, enforced in `social_push_enqueue` before the HTTP call, and in
`social_push_guard` as the record that makes them hold under concurrency:

| Rule | Where |
|------|-------|
| One friend-request push per `(requester, addressee)` pair, ever | `social_push_guard` unique index on `(kind, sender_id, recipient_id, entity_id)` |
| At most one DM push per `(recipient, thread)` per 15 minutes | `exists (... where created_at > now() - interval '15 minutes')` + `pg_advisory_xact_lock` on the thread id |
| No push when the recipient muted `social` | `notification_settings.off_kinds @> array['social']` |
| No push during the recipient's quiet hours | same math as push-brain's `isQuiet`, using `quiet_enabled/start/end/tz_offset_minutes` |
| No push for your own action | `recipient <> sender` |
| No push to a blocked pair, either direction | block check in section 4 |
| Kill switch | `remote_config.features->>'social_push'` must be `"true"`; absent or anything else = disabled |

Explicitly not included: a queue, retries, ranking, batched digests, or
per-message dedupe beyond the guard row. A burst of 10 messages produces one
push (the first) and nine skips.

The 15-minute window is a proposal, not a fact; it is a constant in the
function and can be changed with one `create or replace`.

What the server cannot do: know the recipient is inside the thread. That stays
client-side (`ActiveThread`), and the plan verifies it rather than assuming it.

---

## 6. Copy

English only, human, no emoji, no corporate tone. `@username` capped at 24
characters (the `usernames` column's own limit), so titles stay under 60
characters and bodies under 120 (push-send caps at 120/240).

| Event | Title | Body |
|-------|-------|------|
| Friend request | `@{username} wants to be friends` | `Tap to accept or skip.` |
| DM, text | `@{username} sent you a message` | `{first 80 chars of the message}` |
| DM, media card | `@{username} sent you a watch invite` | `Tap to join the room.` |
| DM, no readable body | `@{username} sent you a message` | `Open Dizzy to read it.` |

The body of a text DM is the real message, whitespace-collapsed and clipped at
80 characters - it is what makes the notification feel human instead of
generic. A message starting with a "/" or containing only a URL still works;
nothing is stripped except control characters.

Title length: 5 + 24 + 20 = 49 characters maximum. Body length: 80 maximum.

---

## 7. Failure handling

Ordering inside one transaction, deliberately:

1. the friendship row / dm_message row is inserted (this is the product
   outcome and must never depend on push);
2. the `AFTER INSERT` trigger runs `social_push_enqueue` inside a nested
   `begin ... exception when others then raise warning` block, so a push
   problem cannot roll back the insert;
3. `social_push_enqueue` writes the guard row **before** `net.http_post`, so a
   double event cannot double-send;
4. `net.http_post` only queues work for a background worker - no network call
   inside the write transaction;
5. push-send failures (`sent: 0`, a 409 when `sending_enabled` is false, a
   missing token) leave the guard row in place and are visible in
   `admin_push_events.sent/failed/error`.

A push failure never retries. The next message is a new event.

---

## 8. Rollout

1. Apply the Phase 3 SQL (tables, one helper, two trigger functions, two
   triggers) with `supabase db query --linked -f <file>`; never `db push`.
2. Deploy `supabase functions deploy push-send` (the cron-token accept + the
   `ledger` block). Redeploying push-send is unavoidable; push-brain is
   untouched.
3. Leave `remote_config.features.social_push` absent (disabled) until the
   deploy is verified.
4. Enable with the existing admin path, e.g.
   `select set_remote_config('features', '{"watch_party": true, "voice": true, "social_push": true}')`
   - the key must be set through that RPC so the change is audited.
5. Ship the client change (section 9.3) before enabling, otherwise a
   friend-request tap lands on a DM page.

Turning it off takes one statement and is effective on the next event:
`set_remote_config('features', ... "social_push": false)`. `push_settings`
remains the second, wider switch (it stops every kind).

---

## 9. Exact cost of approval

### 9.1 Database objects created

| Object | Detail |
|--------|--------|
| `public.social_push_guard` (table) | `id bigserial pk, kind text, sender_id uuid, recipient_id uuid, entity_id text, request_id bigint, status text default 'queued', created_at timestamptz`; unique index `(kind, sender_id, recipient_id, entity_id)`; index `(recipient_id, created_at desc)`. RLS enabled, no policies, no grants to `anon`/`authenticated`. |
| `public.social_push_enqueue(text, uuid, uuid, text)` (function) | `security definer`, `search_path` pinned, revoke from `public/anon/authenticated`. |
| `public.notify_friend_request()` (trigger function) | `security definer`. |
| `public.notify_dm_message()` (trigger function) | `security definer`. |
| `friendships_notify_request` (trigger on `public.friendships`) | `after insert ... when (new.status = 'pending')`. |
| `dm_messages_notify` (trigger on `public.dm_messages`) | `after insert`. |

Nothing existing is altered or dropped. No column is added to `friendships`,
`dm_threads` or `dm_messages`. No `updated_at`, no read marker, no replica
identity change.

### 9.2 Edge functions

| Function | Change | Deploy |
|----------|--------|--------|
| `push-send` | accept `PUSH_CRON_TOKEN` as a caller; write/close an `admin_push_events` row when `body.ledger` is present | `supabase functions deploy push-send` |
| `push-brain` | none | none |

### 9.3 Client files touched

| File | Change |
|------|--------|
| `lib/services/notification/push_route.dart` | new `PushTarget.friends` and a `route` data key (`route: "friends_requests"`), resolved before the `sender_uid` -> DM rule so a request does not open a chat |
| `lib/services/push/push_service.dart` | `openRoute` case for `PushTarget.friends` -> `FriendsPage(initialTab: 1)` |
| `lib/pages/social/friends_page.dart` | optional `initialTab` (default 0) passed to `TabController(initialIndex: ...)` |

No other client change: the tap data already carries `sender_uid`,
`sender_name` and `avatar`, and `NotificationKind.social` already exists.

### 9.4 Secrets

No new secret. `app_secrets.push_cron_token` and `functions_base` already
exist; the function reads them, never prints them. `PUSH_CRON_TOKEN` is
already an env secret on push-brain, so the same value is available to
push-send's environment.

---

## 10. Verification plan (after a yes, on two real accounts)

1. **Two-account setup.** Both accounts have an enabled Android token and a
   `usernames` row. A: app backgrounded (or killed). B: sends a friend request.
2. **Friend request push.** push-send returns `sent > 0`; the new
   `admin_push_events` row has `event='social'`, `sent > 0`, `failed` and
   `error` filled; the guard row exists with the same `request_id`.
3. **Tab routing.** Tap the notification: lands on Friends, Requests tab, not a
   DM, not Home.
4. **DM push, backgrounded.** B sends a text. Same three checks
   (`sent > 0`, closed ledger row, tap opens the conversation with @B).
5. **DM push, foregrounded in that thread.** B sends while A has that DM open:
   no banner (ActiveThread), message still appears live (Phase 1 fix), and the
   Notification Center entry exists without a banner.
6. **Cooldown.** B sends three messages in a minute: exactly one push; two
   skips; guard rows prove it.
7. **Muted kind.** A turns `social` off, B sends: no push, no ledger row.
8. **Quiet hours.** A sets a quiet window covering now: no push.
9. **Block.** B blocks A, A sends: no push (and the message write still
   succeeds). Reverse direction after unblocking.
10. **Self case.** A sends to A's own thread (not possible from the UI;
    verified by inserting as that uid in a rolled-back transaction).
11. **Kill switch.** `social_push: false` -> next event produces no push and no
    ledger row.

Only after step 2 and step 4 show `sent > 0` **and** a closed ledger row may
this be reported as working. A queued guard row alone is not evidence.

---

## 11. Out of scope for this plan

Group chat, watch parties, releases, updates, retries/queueing, per-message
dedupe beyond the guard, server-side read state, and any change to the DM UI.
