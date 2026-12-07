# SOCIAL + CHAT + PROFILE: THE 100X PLAN

Status: PROPOSAL (no code written, no migration applied)
Baseline: `1.3.10+1042`, branch `prism/v2-reskin`
Date: 2026-12-07
Scope: DM chat, group chat, social hub, friend graph, profile, and the
       server-side pieces they depend on (schema, RLS, realtime, push).

This document is deliberately grounded in the code as it exists today. Every
claim about "what we have" cites a file and a line; every "what is missing"
was verified by grep, not assumed. If a claim here disagrees with the code,
the code wins and this document gets fixed.

---

## 0. How to read this

1. Section 1 defines what "100x" means in measurable terms, so the plan can
   fail visibly instead of drifting.
2. Section 2 is the audit. It is the most important section: it is the only
   reason the rest of the document is specific instead of generic.
3. Section 3 ranks the gaps by user-visible damage per unit of risk.
4. Section 4 locks the architecture decisions that everything else obeys.
5. Section 5 is the schema delta (one migration).
6. Sections 6 to 8 are the phased build, the parity checklist, and budgets.
7. Sections 9 to 11 are rollout, tests, risks, and the open decisions that
   are yours to make, not mine.

Sections 4 and 5 are the contract. If we change those mid-build, we re-plan,
we do not improvise.

---

## 1. What "100x" means (and what it does not)

Not "more features". These are the numbers we hold ourselves to:

| Dimension | Today | Target |
|---|---|---|
| Local echo of your own message | after network round-trip | < 50 ms, before network |
| Peer sees your message | next poll / realtime insert | < 400 ms p50 on 4G |
| Scroll on a 5000-message thread | not reachable (100 cap) | 60 fps, bounded memory |
| Message states shown | none (only "pending" bar) | sending / sent / seen / failed |
| Unread badge accuracy | this device only | every device, same number |
| "Seen" for the sender | impossible (no server state) | exact, ~1 s after open |
| Typing feedback | none | < 700 ms, self-expiring |
| Presence text | hardcoded "Online" | real, with last-seen fallback |
| Profile surfaces | 3 tabs, 1 stats row | 3 tabs + identity + graph + activity |
| Cold profile paint | full reload | cache-first, < 800 ms |
| Message actions | none | long-press menu, <= 2 taps to report |

If we hit these, the chat feels like Instagram regardless of how many
features we add. If we add twelve features and miss these, it still feels
broken.

---

## 2. Audit: what actually exists

### 2.1 Chat (DM) - `lib/pages/social/direct_message_page.dart` (660 lines)

Exists:
- Thread load via `DizzySocialService.loadThreadMessages`, `limit: 100`,
  ordered `created_at desc` then reversed (`dizzy_social_service.dart:346`).
- Realtime INSERT subscription on `public:dm_messages:thread_<id>`
  (`dizzy_social_service.dart:422`), deduped by client id
  (`direct_message_page.dart:43`).
- Optimistic send through a persisted outbox: entry hits disk before the
  network attempt, retries with an attempt counter
  (`lib/services/messaging/dm_outbox.dart:10-30`).
- Two bubble types: text (`_buildTextMessageBubble`) and Watch Together
  `media_card` with a play button.
- Red-gradient outgoing bubble with ember glow; white/raised incoming bubble.
  This already matches the reference screenshot's visual language.

Missing (verified counts, `direct_message_page.dart`):
- `onLongPress`: 0. No message menu at all (copy, reply, react, delete,
  report, mute).
- Typing indicator: 0 references anywhere in `lib/`.
- Read receipts: `read_at` 0, `is_read` 0. Server has no read marker.
- Reactions: 0. No table, no model, no widget.
- Replies/quotes: 0. No `reply_to`.
- Edit / delete: one `edit` hit, unrelated; no `deleted_at`, no `edited_at`.
- Attachments: only `media_card`. No image, GIF, voice, file.
- Emoji picker: 0.
- Voice notes: 0.
- Day separators, per-message timestamps, sender grouping: none.
- Scroll control: the list is a plain non-reversed `ListView.builder` with no
  `ScrollController` (`direct_message_page.dart:609`). On a thread longer than
  the viewport, sending a message does not bring it into view.
- Pagination: `limit: 100` and no `range()`/cursor. Message 101 and older are
  unreachable from the UI. Group chat has the same cap
  (`dizzy_group_service.dart:233-244`).
- Presence: literal string `'Online  Ready to sync'` at
  `direct_message_page.dart:595`, with a static green dot. It never changes.
  This is the single most dishonest pixel in the app.

Data model (`supabase/migrations/20260920_social_sync_foundation.sql:241`):
columns are `id, thread_id, sender_id, client_msg_id, kind, body, media_ref,
created_at`. `kind` is constrained to `text | media_card | action`. `body` is
1..2000 chars. Index `(thread_id, created_at desc)` exists
(`20261030_audit_hardening.sql:438`). INSERT RLS exists
(`20261030_audit_hardening.sql:39`). `dm_messages` is in the realtime
publication (`20261030_audit_hardening.sql:418-420`).

### 2.2 Group chat - `lib/pages/social/group_chat_page.dart` (994 lines)

Exists: text + `media_card`, idempotent sends, realtime inserts
(`dizzy_group_service.dart:293`), roster subscription, owner/member roles,
`group_threads` / `group_members` / `group_messages`
(`20261117120000_groups_v1.sql`).

Missing: reactions, typing, receipts, replies, edit/delete, attachments,
pagination, member profile peek. No moderator role - only `owner | member`.

### 2.3 Social hub - `lib/pages/social/social_hub_page.dart` (738 lines)

Exists: unified inbox (DMs + groups), unread badges, previews per message
kind, `markRead(threadId, through: lastAt)` on open.

Critical constraint, already documented in code
(`lib/services/social/social_hub_service.dart:55-59`): unread is a
**device-local** cursor in SharedPreferences
(`social_read_v1_<threadId>`, `social_group_read_v1_<groupId>`). The cloud has
no read marker. Consequences: unread is wrong on a second device; the sender
can never see "Seen"; reinstalling resets every badge.

### 2.4 Profile - `lib/pages/social/instagram_profile_page.dart` (1450 lines)

Exists: `@username` claim, avatar, 3 tabs (Watching / Saved / Read), poster
grid, a stats row derived from `ContinueWatching` + manga history (device
local), glass back button, sliver header.

Missing: bio, banner, links, follower/following counts, pinned/highlights,
activity feed, mutual friends, profile QR, "message" button from profile,
report, and any notion of a public identity beyond `@username`. There is no
`profiles` table at all - identity is `devices` + `usernames`.

### 2.5 Data we already own but do not use socially

- `taste_profiles(user_id, top_genres, top_langs, top_titles, event_count)`
  (`20261035_taste_events.sql:61`), select-own only. This is the raw material
  for the best profile feature we could ship: a real, earned "taste card"
  instead of a fake bio.
- `social_push_open` tap receipts + `social_push_enqueue` with per-kind flags,
  per-pair cooldowns, sender caps, preview hiding, version gating
  (`20261203000003_social_push_v2.sql:59-107`). Push for DMs, groups, and
  friend requests already works. Any new event (reaction, mention) must reuse
  this pipeline, not invent one.
- `notification_prefs` (quiet hours, tone, `hidePreview`) already models the
  privacy knobs a messaging product needs.

---

## 3. The gaps that actually hurt, ranked

Ranked by user-visible damage divided by implementation risk.

1. **The list does not follow the conversation.** No controller, no
   auto-scroll, no "new messages" pill. Cheapest, most embarrassing fix.
2. **"Online  Ready to sync" is a lie.** Hardcoded. Every user sees every
   peer as online forever. Fix by telling the truth (presence or last-seen),
   not by hiding it.
3. **No delivery state.** You cannot tell sent from stuck. The outbox already
   knows; the UI does not show it.
4. **Unread is per-device.** Breaks the moment a user has a phone and a
   tablet, and resets on reinstall.
5. **No "Seen".** Requires one small table. Blocks the single most expected
   chat affordance.
6. **History is capped at 100 with no way back.** Silent data loss from the
   user's point of view.
7. **No reactions.** The cheapest social signal, and the one that makes a
   chat feel alive.
8. **No reply/quote.** Makes group chat unreadable past three people.
9. **No delete/edit.** No way to unsend a typo or a wrong-person message.
   Also a safety problem.
10. **Profile is a viewer, not an identity.** No bio, no links, no graph, no
    reason for another human to care.

---

## 4. Architecture decisions (the contract)

**D1. Ephemeral vs durable, split cleanly.**
Typing, presence, and "seen just now" travel on Supabase Realtime
**Broadcast** on the existing thread channel. Zero rows, zero IOPS. Durable
facts (messages, reactions, read cursors, edits, deletes) are rows. Never
write a row per keystroke or per heartbeat.

**D2. Read state must become server truth.**
Add `dm_thread_state` and `group_thread_state` keyed `(thread_id, user_id)`
and `(group_id, user_id)`. Keep the local prefs cursor as a cache, but the
server row wins. This single change fixes cross-device unread, enables
"Seen", and unblocks push suppression (no banner for a thread you already
read on another device).

**D3. "Seen" is dual-path.**
Instant: the reader broadcasts `seen` with a timestamp; the sender applies it
locally. Cold start: the sender calls one security-definer RPC
`dm_thread_receipts(thread_id)` that returns `user_id, last_read_at` for the
thread's participants. We do **not** open peer rows for SELECT - a
column-scoped RPC is smaller than a broad policy and leaks nothing.

**D4. Reactions are two thin tables, not one polymorphic table.**
`dm_message_reactions` and `group_message_reactions`, each with
`primary key (message_id, user_id, emoji)`. One clean RLS policy each,
mirroring the existing DM/group symmetry. A polymorphic `scope` column would
force branching policies and a branch in every query.

**D5. Replies denormalize their preview.**
`reply_to_id` FK plus `reply_preview` (sender display name + first 80 chars,
written at send time). A deleted parent must not break rendering, and a join
per bubble is not worth it at 60 fps.

**D6. Deletes are soft, with a real body scrub.**
`deleted_at` marks the tombstone; a trigger nulls `body` and `media_ref` so
the text is actually gone from the row, not merely hidden. Storage objects
for deleted media are removed by a scheduled job after 30 days.

**D7. Media goes to Storage, not to base64 in `media_ref`.**
Buckets `dm-media` and `group-media`, path
`<thread_or_group>/<client_msg_id>.<ext>`, private buckets, 1-hour signed
URLs, 1080p client-side cap, generated thumbnail. Upload progress and retry
live in the existing outbox entry, extended with a kind discriminator.

**D8. Pagination is keyset, newest-first, 50 per page.**
`(created_at, id)` cursor, `reverse: true` list, "load older" on overscroll.
`limit: 100` becomes the first page, not the whole thread.

**D9. Presence without a presence table.**
Foreground truth: Realtime presence on `presence:user:<uid>` (join/leave).
Background truth: `devices.last_seen_at`, written at most once per 60 s per
device, via one RPC. The header renders three honest states: "Active now",
"Active 12m ago", "Offline". If both sources are silent, show "Offline", never
"Online".

**D10. The outbox stays the source of truth for sends.**
No second queue. Extend `OutboxEntry` with `kind` and `mediaPath`. Bubble
state is derived from the outbox entry: no entry = sent; entry with 0
attempts = sending; entry with attempts > 0 and not yet acked = retrying;
terminal failure = failed with a tap-to-retry.

**D11. One migration, one feature flag, no gateway restarts.**
All schema changes land as a single idempotent file; all client surfaces sit
behind a remote flag defaulting to off for the first rollout ring. No changes
to gateways, no release tagging without explicit go-ahead.

**D12. Out of scope on purpose.**
End-to-end encryption, message search over encrypted blobs, voice/video
calling, stories/ephemeral 24h content, and a web client. Each is a product
of its own and would double this plan's surface. We note them and move on.

---

## 5. Schema delta (single migration)

File: `supabase/migrations/20261210_social_chat_100x.sql`. Idempotent
(`if not exists`, `drop policy if exists` before `create policy`). Nothing
here drops or rewrites existing data.

### 5.1 Read state

```sql
create table if not exists public.dm_thread_state (
  thread_id     text not null references public.dm_threads(thread_id) on delete cascade,
  user_id       uuid not null references auth.users(id) on delete cascade,
  last_read_at  timestamptz,
  muted_until   timestamptz,
  pinned        boolean not null default false,
  archived      boolean not null default false,
  primary key (thread_id, user_id)
);

create table if not exists public.group_thread_state (
  group_id      text not null references public.group_threads(group_id) on delete cascade,
  user_id       uuid not null references auth.users(id) on delete cascade,
  last_read_at  timestamptz,
  muted_until   timestamptz,
  primary key (group_id, user_id)
);
```

RLS: SELECT / INSERT / UPDATE where `user_id = auth.uid()`. No peer-visible
policy (see D3). Realtime: **not** published; read state is read on demand and
pushed over Broadcast.

New RPCs (all `security definer`, all returning `jsonb` on the codebase's
existing convention):
- `dm_mark_read(p_thread_id text)` - upsert, monotonic: never move
  `last_read_at` backwards.
- `group_mark_read(p_group_id text)` - same.
- `dm_thread_receipts(p_thread_id text)` - participant check, then
  `{ user_id, last_read_at }` rows.
- `social_unread_summary()` - per-thread counts for the hub in one round trip,
  replacing the client-side scan that only works because the thread list is
  small today.

### 5.2 Message columns

```sql
alter table public.dm_messages
  add column if not exists edited_at     timestamptz,
  add column if not exists deleted_at    timestamptz,
  add column if not exists reply_to_id   uuid references public.dm_messages(id) on delete set null,
  add column if not exists reply_preview text,
  add column if not exists media_meta    jsonb;

alter table public.group_messages
  add column if not exists edited_at     timestamptz,
  add column if not exists deleted_at    timestamptz,
  add column if not exists reply_to_id   uuid references public.group_messages(id) on delete set null,
  add column if not exists reply_preview text,
  add column if not exists media_meta    jsonb;
```

Kind widening: drop and recreate the CHECK with
`('text','media_card','action','image','gif','voice')` for DMs and
`('text','media_card','image','gif','voice')` for groups. Confirm the real
constraint name from `pg_constraint` first; the default is
`dm_messages_kind_check`.

Partial index for the common read path (skip tombstones when previewing):

```sql
create index if not exists idx_dm_messages_live
  on public.dm_messages (thread_id, created_at desc)
  where deleted_at is null;
```

### 5.3 Reactions

```sql
create table if not exists public.dm_message_reactions (
  message_id uuid not null references public.dm_messages(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  emoji      text not null check (char_length(emoji) between 1 and 8),
  created_at timestamptz not null default now(),
  primary key (message_id, user_id, emoji)
);

create table if not exists public.group_message_reactions (
  message_id uuid not null references public.group_messages(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  emoji      text not null check (char_length(emoji) between 1 and 8),
  created_at timestamptz not null default now(),
  primary key (message_id, user_id, emoji)
);
```

RLS: SELECT for thread/group participants; INSERT/DELETE only for
`user_id = auth.uid()` plus the participant check. Add both to the realtime
publication. The client subscribes with `event: '*'` so INSERT and DELETE both
arrive.

### 5.4 Edit and delete policy

One permissive UPDATE policy (`sender_id = auth.uid()`) plus a BEFORE UPDATE
trigger that enforces the rules the policy cannot express:

- `thread_id`, `sender_id`, `client_msg_id` are immutable.
- Changing `body` is rejected when `now() - created_at > interval '15 minutes'`.
- Setting `deleted_at` is always allowed for the sender.
- Any change to `body` sets `edited_at = now()`.
- Setting `deleted_at` nulls `body`, `media_ref`, `media_meta`, and
  `reply_preview`.

Same trigger body for `group_messages`, with an added branch: a
`role = 'owner'` member may set `deleted_at` on any message in their group
(moderation), but may never change `body`.

### 5.5 Storage

Two private buckets, `dm-media` and `group-media`. Policies: authenticated
insert where the first path segment resolves to a thread/group the caller
belongs to; SELECT via signed URL only (no public objects). MIME allowlist
`image/jpeg, image/png, image/webp, image/gif, audio/mp4, audio/aac`; 25 MB
cap.

### 5.6 Rollback

Every object is additive. Rollback is `drop table ... cascade` for the two
state tables and two reaction tables, `drop column` for the five message
columns, and the trigger/policy drops. No message is mutated by the rollback
itself. We write the rollback file at the same time as the forward file, and
we do not apply either until the phased client is ready to run against it.

---

## 6. Phased build

Each phase is shippable on its own, behind the flag, and leaves the app
strictly better if the next phase never happens.

Sequence at a glance (solo-dev days, excluding review and device testing):

| Phase | Theme | Schema | Days | Blocks |
|---|---|---|---|---|
| P1 | Chat that behaves | no | 1 | nothing |
| P2 | Durable truth (seen, reactions, replies, edit/delete) | yes | 4 | P5, P6 |
| P3 | Typing + real presence | no | 1 | nothing |
| P4 | Rich media (photo/GIF/voice) | storage | 5 | P6 gallery |
| P5 | Profile 2.0 | yes | 5 | P6 discovery |
| P6 | Graph, requests, search, safety | yes | 5 | nothing |

P1 and P3 have no schema and no dependency on the migration, so they can land
while the migration is still in review. That is the fastest visible win.

### P1 - Chat that behaves (no schema, ~1 day)

Files: `direct_message_page.dart`, new
`lib/widgets/social/chat_message_list.dart`, `lib/widgets/social/message_bubble.dart`.

- Reversed `ListView` + `ScrollController`; auto-scroll to bottom on send and
  on inbound when already near the bottom; "3 new messages" pill when not.
- Day separators, per-message time on the last bubble of a run, sender
  grouping (same sender within 5 min = tighter spacing, one avatar).
- Bubble state ticks wired to the outbox: clock / single check / double check
  / red retry.
- Keyboard inset handling, tap-to-dismiss, and a send that does not steal
  focus.
- Entrance animation (fade + 8 px rise) on new bubbles; haptic on send.
- Long-press opens a bottom sheet with only what P1 can honour: Copy,
  Reply (visually disabled until P2), Delete (local-only note), Report,
  Mute thread. No dead buttons: anything not built is not shown.

Acceptance: on a 500-message thread, sending keeps the newest message in
view; 60 fps scroll on the RMX1921; no regression in the existing 1968 tests.

### P2 - Durable truth (migration, ~3-4 days)

Files: `dizzy_social_service.dart`, `dizzy_group_service.dart`,
`social_hub_service.dart`, `dm_outbox.dart`, chat widgets, new
`lib/services/social/chat_receipts.dart`.

- Apply the migration. Backfill `last_read_at` from the existing local
  cursors where present (best-effort), then let the server win.
- Unread counts from `social_unread_summary()`; local cursor becomes a cache.
- "Seen" via Broadcast (instant) + `dm_thread_receipts` (cold start).
- Reactions: double-tap a bubble for the default emoji, long-press for the
  picker, tap a reaction to toggle. Aggregated as `emoji -> count + mine`.
- Replies: reply sheet, quoted header inside the bubble, tap to scroll to the
  parent and flash it.
- Edit within 15 minutes, delete any time; realtime UPDATE/DELETE handling
  (client currently subscribes to INSERT only).
- Mute (`muted_until`) suppresses push and the unread badge without losing
  the message.

Acceptance: unread matches across two devices; sender sees "Seen" within 1 s
of the peer opening the thread and still sees it after a cold restart;
reaction add/remove round-trips in < 400 ms; editing an old message is
refused by the server, not just hidden in the UI.

### P3 - Typing and presence (no schema, ~1 day)

Files: new `lib/services/social/presence_service.dart`,
`direct_message_page.dart`, `group_chat_page.dart`, `dizzy_social_service.dart`.

- Broadcast `typing` with a 3 s self-expiry; throttle to 1 event / 2 s while
  typing; stop on send or blur.
- Realtime presence channel per user; `devices.last_seen_at` written at most
  once per 60 s while the app is foregrounded.
- Header renders Active now / Active 12m ago / Offline. Group chat shows
  "Ana is typing" with a 3-person collapse ("Ana and 2 others").
- Privacy: a `show_presence` toggle; when off, peers see "Offline" and typing
  is suppressed. Presence is a courtesy, not surveillance.

Acceptance: killing the app flips the peer to a last-seen timestamp within a
minute; typing never persists after 3 s of silence; the hardcoded string at
`direct_message_page.dart:595` is gone from the codebase.

### P4 - Rich media (storage + outbox, ~4-5 days)

Files: `dm_outbox.dart`, new `lib/services/social/media_upload_service.dart`,
new `lib/widgets/social/chat_image_bubble.dart`,
`chat_voice_bubble.dart`, `gif_picker_sheet.dart`.

- Photo: picker -> downscale to 1080p -> thumbnail -> upload with progress ->
  send `kind: 'image'` with `media_meta {w,h,bytes,thumb_path}`.
- GIF: a small curated set first (no third-party key, no new dependency)
  before any provider integration.
- Voice: hold to record, waveform scrub, playback rate 1x/1.5x/2x, duration
  in `media_meta`. Recording is cancelled on slide-up-to-cancel.
- Failed upload keeps the local file path in the outbox entry and retries on
  reconnect; the bubble shows the local image immediately, never a spinner.

Acceptance: sending a 4 MB photo on 4G shows the image instantly and the
upload bar resolves in place; airplane mode mid-upload then reconnect
delivers exactly once (client_msg_id idempotency, already proven).

### P5 - Profile 2.0 (~4-5 days)

Files: `instagram_profile_page.dart`, `profile_hub_sections.dart`, new
`lib/services/social/profile_service.dart`, new
`lib/widgets/social/taste_card.dart`, `profile_highlights.dart`.

- Real identity fields: display name, bio (150 chars), link, banner. Stored in
  a new `profiles` table keyed by `user_id` - or, if we refuse a new table,
  extended `usernames`. Decision in section 11; default is a new table
  because `usernames` carries rename history semantics we must not overload.
- Graph counts: followers / following, tappable to a list. Friend requests
  already exist in `friends_page.dart`; this exposes the same graph from the
  profile.
- Pinned "Top 4": the four titles a user chooses to represent their taste,
  reusing the poster grid. Not auto-generated - chosen.
- Taste card: opt-in publish of `taste_profiles` (top genres, top languages,
  hours bucket). Off by default. This is the feature no competitor can copy,
  because it is earned from real watch data.
- Activity strip: last 3 public actions (finished a title, joined a group),
  sourced from existing events, with a per-item hide.
- Profile actions: Message, Share (link/QR), Block, Report. All <= 2 taps.
- Cache-first paint: last snapshot renders immediately, refresh in background.

Acceptance: cold profile paint < 800 ms from cache; every count is a real
query, never a placeholder; turning the taste card off actually removes it
from the public view (verified by a second account).

### P6 - Graph, discovery, scale, safety (~5 days)

Files: `friends_page.dart`, `social_hub_page.dart`, search services, new
`lib/pages/social/message_requests_page.dart`.

- Message requests: a first message from a non-friend lands in Requests, not
  the inbox. One tap Accept / Delete / Block. This is the single best
  anti-spam control we can add and it costs one table (`dm_requests`) or one
  flag on `dm_threads`.
- Discovery: "People with your taste" and "Friends of friends", capped at 10,
  each with a one-line reason. No infinite feed.
- Search across messages (per-thread, local index first, server later),
  people, groups.
- Older-history pagination everywhere (`limit` becomes a page size).
- Safety: report from any message with a reason picker, mute from the thread
  header, block already exists in the schema - surface it. Reports reuse the
  existing `ban_reports_appeals` path.
- Retention: media for deleted messages purged after 30 days; a documented
  policy page linked from the profile.

Acceptance: a stranger's first message never appears in the inbox; blocking
is effective in both directions within one round trip; report submission
creates a row an admin can act on; loading page 5 of history works offline
from cache.

---

## 7. Instagram parity checklist

Mapped to the reference screenshot so "like Instagram" is checkable, not
vibes.

| Instagram behaviour | Phase | Note |
|---|---|---|
| White incoming bubble, accent outgoing with glow | done | already matches |
| Presence subtitle under the name | P3 | replaces the hardcoded lie |
| "Message..." input with attach | P4 | today text only |
| Day separators + timestamps on tap | P1 | |
| Double-tap to react | P2 | |
| Long-press menu (copy/reply/forward/delete) | P1-P2 | forward stays out until P6 |
| Reply with quoted header | P2 | |
| Seen under the last sent message | P2 | |
| Typing dots | P3 | |
| Photo / GIF / voice | P4 | |
| Unsend within a window | P2 | 15 min |
| Message requests from strangers | P6 | |
| Mute / restrict / block from the thread | P1-P2 | |
| Search inside a conversation | P6 | |
| Shared media gallery per thread | P6 | reuses `media_ref` scan |
| Profile: bio, links, highlights, follower counts | P5 | |

---

## 8. Budgets and guardrails

- Chat scroll: 60 fps on the RMX1921; no `Opacity`/`BackdropFilter` inside
  list items; images always through `DizzyImage` with `memCacheWidth`.
- Memory: at most 200 rendered bubbles; images evicted by the existing
  cache policy; no full-thread list retained beyond the loaded pages.
- Network: no polling. Typing throttled to 1 event / 2 s. Presence heartbeat
  1 write / 60 s / device. Unread summary is one RPC per hub open, not per
  row.
- Battery: presence and typing stop on `AppLifecycleState.paused`; realtime
  channels are torn down on sign-out and on background beyond 5 minutes.
- Copy: every new string goes through the existing copy deck voice - plain
  words, no "socket", "RLS", "realtime" in user-facing text.

### Cross-cutting: accessibility, RTL, motion

These are cheap now and expensive to retrofit, so they are part of every
phase, not a later cleanup:

- Every message action is reachable without long-press (a trailing "more"
  button on the last bubble), because long-press is invisible to some users
  and awkward with switch access.
- Bubbles expose a semantics label: sender, time, state ("sent", "seen"),
  and content. Typing dots announce "Ana is typing", not "three dots".
- Minimum 48x48 touch targets on reaction chips, retry buttons, and the send
  control; contrast checked in both light and dark palettes, since the app
  ships two.
- RTL: bubble tails, margins, and the quoted-reply bar all mirror from
  `Directionality`, never from a hardcoded left/right.
- `MediaQuery.disableAnimations` and the existing reduced-motion preference
  skip the bubble entrance animation and the flash-on-jump highlight rather
  than merely shortening them.
- Voice notes get a transcript slot in `media_meta` from day one, so a later
  speech-to-text pass does not need a schema change.

---

## 9. Rollout

1. Migration applied to staging, then production, before any client ships.
   It is additive, so an old client is unaffected.
2. Client phases ship behind `features.social_chat_v2` (P1-P4) and
   `features.social_profile_v2` (P5-P6), both default off.
3. Ring 1: this device (the RMX1921 that already validated 1.3.9). Ring 2:
   anyone who opts in from the profile hub. Ring 3: on by default.
4. Kill switch: flipping the flag returns the old chat surface. The schema
   stays; nothing breaks because the old client ignores the new columns.
5. No release tag, no push campaign, and no gateway change without your
   explicit go-ahead - the same rule that kept 1.3.10 unpublished.

---

## 10. Test plan

- Unit: unread math from server cursors; receipt monotonicity; reaction
  aggregation; outbox state machine; keyset cursor construction.
- Widget: bubble states (sending/sent/seen/failed), long-press sheet, reply
  quote rendering with a deleted parent, typing indicator expiry.
- RLS (SQL): a non-participant cannot read reactions, receipts, or state rows;
  a sender cannot edit after 15 minutes; an owner can tombstone but not edit.
- Integration on device: airplane-mode send and reconnect; two-device unread
  and Seen; reaction under 400 ms; 500-message scroll; cold profile paint.
- Regression: the existing 1968-test suite must stay green at every phase
  boundary. Any test that has to change gets an explicit note in the commit
  message explaining why the behaviour changed.

---

## 11. Decisions I need from you

1. **Profiles table: new table or extend `usernames`?** I recommend a new
   `profiles` table (bio, link, banner, display name, presence visibility)
   because `usernames` is a rename-history ledger and mixing concerns there
   will bite us at the first rename.
2. **Presence default: on or off?** On is friendlier; off is safer. I lean on,
   with a visible toggle, because the current hardcoded "Online" is already a
   promise we are breaking.
3. **Message requests for non-friends: ship in P6 or pull forward?** Pulling
   forward delays chat polish by about two days but prevents the first spam
   incident. Your call.
4. **Do we want the taste card at all?** It is the most differentiated thing
   in this plan and the only one that needs an explicit consent design.
5. **15-minute edit window and 30-day media retention: acceptable?**
6. **What is the first ring?** I propose your phone only, for one week, before
   anyone else sees it.

---

## 12. What this plan refuses to do

- Rewrite the chat page from scratch. The current visual language already
  matches the target; the gaps are structural, not cosmetic.
- Add a feature per phase without a state model behind it. Every phase above
  names the durable truth it relies on.
- Invent a second send queue, a second push pipeline, or a second unread
  counter. We extend what exists: `dm_outbox`, `social_push_*`, and the
  local cursor that becomes a cache.
- Ship encryption, stories, or calling under the banner of "chat polish".
- Touch other agents' files, or publish a release, to prove progress.
