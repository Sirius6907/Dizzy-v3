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
   fail visibly instead of drifting. Section 1.1 is the same 40 seconds
   before and after, for when the table is too abstract.
2. Section 2 is the audit. It is the most important section: it is the only
   reason the rest of the document is specific instead of generic. Section
   2.6 lists the infrastructure that already exists, so nobody rebuilds it.
3. Section 3 ranks the gaps by user-visible damage per unit of risk.
4. Section 4 locks the architecture decisions that everything else obeys.
5. Section 5 is the schema delta (one migration), including the
   `social_profiles` table, message requests, and the block trigger.
6. Sections 6 to 8 are the phased build, the parity checklist (plus the
   motion spec in 7.1), and budgets.
7. Sections 9 to 11 are rollout (with compatibility, push, and measurement
   in 9.1-9.3), tests, risks, and the open decisions that are yours to make,
   not mine.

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

### 1.1 The same 40 seconds, before and after

Numbers are abstract. This is the concrete delta we are buying.

**Today.** You open a thread. The header says "Online  Ready to sync" for
everyone, including the friend who uninstalled last month. You type; the send
button fires; the bubble appears only after the network answers, so on a bad
train connection you tap twice and send twice. The list does not move, so your
message sits below the fold and you scroll by hand. The friend replies; nothing
on your screen changes until realtime delivers, and there is no typing hint
that they are there at all. You close the app. Reopen on a tablet: every
thread is "unread" again, because unread lives in one device's storage. You
never learn whether anything you sent was read.

**After.** You open the thread. The header reads "Active now" because the peer
is foregrounded, or "Active 12m ago" because the heartbeat says so, or
"Offline" - three true states, never a fourth lie. The bubble appears under
your thumb in under 50 ms, with a clock that becomes one tick, then two, then
"Seen" a second after they open it. Three dots pulse in their header while
they type, and vanish 3 seconds after they stop. The list is already pinned to
the newest message, with a "2 new messages" pill if you had scrolled up. You
long-press a bubble and react in one tap; their message picks up the reaction
without a reload. You open the same thread on the tablet: same unread count,
same seen state, same history past message 100. Nothing in that paragraph is a
new product; every line is a row or a broadcast this plan defines.

---

## 2. Audit: what actually exists

### 2.1 Chat (DM) - `lib/pages/social/direct_message_page.dart` (690 lines)

Exists:
- Thread load via `DizzySocialService.loadThreadMessages`, `limit: 100`,
  ordered `created_at desc` then reversed (`dizzy_social_service.dart:346`).
- Realtime INSERT subscription on `public:dm_messages:thread_<id>`
  (`dizzy_social_service.dart:427`), deduped by client id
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

Two safety holes, both verified:
- `sendDirectMessage` (`dizzy_social_service.dart:375`) performs no block
  check. `DizzyFriendService.blockUser` writes a `blocked` friendship row, but
  nothing consults it on the send path, so a blocked user can still DM.
- `rate_buckets` / `take_token` exist in the schema
  (`20260920_social_sync_foundation.sql:18,27`) but `take_token` has **zero
  call sites** in `lib/`. Message send is therefore unthrottled per user.

Data model (`supabase/migrations/20260920_social_sync_foundation.sql:241`):
columns are `id, thread_id, sender_id, client_msg_id, kind, body, media_ref,
created_at`. `kind` is constrained to `text | media_card | action`. `body` is
1..2000 chars. Index `(thread_id, created_at desc)` exists
(`20261030_audit_hardening.sql:438`). INSERT RLS exists
(`20261030_audit_hardening.sql:40`). `dm_messages` is in the realtime
publication (`20261030_audit_hardening.sql:418-420`).

### 2.2 Group chat - `lib/pages/social/group_chat_page.dart` (1045 lines)

Exists: text + `media_card`, idempotent sends, realtime inserts
(`dizzy_group_service.dart:299`), roster subscription, owner/member roles,
`group_threads` / `group_members` / `group_messages`
(`20261117120000_groups_v1.sql`).

Missing: reactions, typing, receipts, replies, edit/delete, attachments,
pagination, member profile peek. No moderator role - only `owner | member` -
and no admin actions at all: the service's only mutations are `createGroup`,
`joinGroup`, `leaveGroup` and `sendMessage`, alongside read helpers
(`loadRoster`, `loadMessages`, `resolveNames`, `refreshMyGroups`). There is
no rename, no kick, no transfer-ownership, no invite link. A group is
effectively immutable after creation except for who has joined.

### 2.3 Social hub - `lib/pages/social/social_hub_page.dart` (772 lines)

Exists: unified inbox (DMs + groups), unread badges, previews per message
kind, `markRead(threadId, through: lastAt)` on open.

Critical constraint, already documented in code
(`lib/services/social/social_hub_service.dart:55-59`): unread is a
**device-local** cursor in SharedPreferences
(`social_read_v1_<threadId>`, `social_group_read_v1_<groupId>`). The cloud has
no read marker. Consequences: unread is wrong on a second device; the sender
can never see "Seen"; reinstalling resets every badge.

### 2.4 Profile - `lib/pages/social/instagram_profile_page.dart` (1479 lines)

Exists: `@username` claim, avatar, 3 tabs (Watching / Saved / Read), poster
grid, a stats row derived from `ContinueWatching` + manga history (device
local), glass back button, sliver header.

Missing: bio, banner, links, friend counts, pinned/highlights,
activity feed, mutual friends, profile QR, "message" button from profile,
report, and any notion of a public identity beyond `@username`.

Correcting a common assumption: a `profiles` table **does** exist, but it is
not a social identity. It is a **multi-row, Netflix-style local profile**
store: columns `profile_id, user_id, name, avatar, is_kids, pin_hash,
username, created_at, updated_at`, several rows per `user_id`, and RLS that is
owner-only (table at `supabase/schema_v119.sql:81-95`, policy
`user rw own profiles`; the `username` columns were added later at
`20260920_social_sync_foundation.sql:110-112`). Its `username` column is a
stale mirror;
since `20261012_username_history.sql` the canonical handle lives in
`public.usernames`, which is a one-row-per-user rename ledger with a unique
index on `lower(username)`.

Consequences that shape the whole plan:
- We cannot bolt bio/link/banner onto `profiles`: which of a user's five local
  profiles would own the public bio? Adding `social_profiles` keyed by
  `user_id` is the only coherent move.
- We cannot reuse `usernames` either: it carries rename-history semantics
  (one change per window, admin trail) that a bio update must not touch.
- `profiles` is owner-only RLS, so any peer-visible field requires either a
  security-definer RPC or a new table with a participant-scoped policy. This
  is why `search_users` and `resolve_usernames` are security-definer today
  (`20261106_identity_visibility.sql:20`, `20261117090000_social_fixes.sql`).
  Any new peer-visible surface inherits that constraint.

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

### 2.6 Infrastructure that already exists (do not rebuild it)

This is the list that keeps the plan honest. Each item was verified, not
assumed, and each replaces something a generic "build a chat app" plan would
invent from scratch.

- **Presence.** `HeartbeatService` (`lib/services/heartbeat/heartbeat_service.dart`)
  is the "Phase L2 presence" system: one `device_heartbeat` RPC every
  `heartbeat_interval_s` (default 5 min, +/-10% jitter, server no-ops
  identical beats inside 60 s), writing `devices.last_seen_at`,
  `last_heartbeat_at`, and a coarse `activity`. Consent-off means no beats at
  all. Chat needs a *foreground* broadcast on top of this, not a new presence
  store.
- **Feature flags.** `RemoteConfigService.featureEnabled(String name, {bool
  fallback = true})` (`lib/services/cloud/remote_config_service.dart:87`)
  reads the `features` JSON map, which is already seeded
  (`20260909_admin_control.sql:64`) and cached for 1 h. One caveat that
  decides rollout safety: a missing key returns the caller's `fallback`,
  whose signature default is `true` (`remote_config_service.dart:87`). A new
  flag is therefore ON unless every call site passes `fallback: false` (or
  the key is seeded `false`). The rollout gate is a flag name, not a new
  mechanism, but only with that explicit `fallback: false`.
- **Search.** `search_users(p_query, p_limit)` already does trigram +
  two-character prefix + fuzzy ranking over canonical handles
  (`20261106_identity_visibility.sql:20-70`), and `resolve_usernames(uuid[])`
  resolves a batch of ids to handles (`20261117090000_social_fixes.sql`).
  Both are security-definer. P6 reuses them; it does not write a new search.
- **Push routing.** `PushRoute.resolve` / `openRoute`
  (`lib/services/notification/push_route.dart`,
  `lib/services/push/push_service.dart:529-582`) already maps an FCM data blob
  to `PushTarget.dm | group | room | title | friends` and suppresses a banner
  for a thread that is already on screen (`ActiveThread.isOpen`). New event
  types ride this path.
- **Rate limiting.** `rate_buckets` + `take_token` are implemented server-side
  and simply unwired on the client (see 2.1). P6 wires them; it does not build
  a limiter.
- **Moderation ledger.** `ban_reports_appeals` (`20261001_ban_reports_appeals.sql`)
  is the existing report/appeal path. Reports from chat go there.

---

## 3. The gaps that actually hurt, ranked

Ranked by user-visible damage divided by implementation risk.

1. **The list does not follow the conversation.** No controller, no
   auto-scroll, no "new messages" pill. Cheapest, most embarrassing fix.
2. **"Online  Ready to sync" is a lie.** Hardcoded. Every user sees every
   peer as online forever. Fix by telling the truth (presence or last-seen),
   not by hiding it.
3. **Block does not block.** `blockUser` writes a row that the send path
   never reads, so a blocked person can keep messaging. This is a safety
   defect, not a missing feature, and it outranks every cosmetic item below.
4. **No delivery state.** You cannot tell sent from stuck. The outbox already
   knows; the UI does not show it.
5. **Unread is per-device.** Breaks the moment a user has a phone and a
   tablet, and resets on reinstall.
6. **No "Seen".** Requires one small table. Blocks the single most expected
   chat affordance.
7. **History is capped at 100 with no way back.** Silent data loss from the
   user's point of view.
8. **No reactions.** The cheapest social signal, and the one that makes a
   chat feel alive.
9. **No reply/quote.** Makes group chat unreadable past three people.
10. **No delete/edit.** No way to unsend a typo or a wrong-person message.
    Also a safety problem.
11. **Group chat has no moderation.** An owner cannot rename, kick, or
    transfer, so a bad member is permanent.
12. **Profile is a viewer, not an identity.** No bio, no links, no graph, no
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

**D6. Deletes are soft, and the scrub must not fight the CHECK.**
`deleted_at` marks the tombstone. A trigger then nulls `body`, `media_ref`,
`media_meta`, and `reply_preview` so the text is genuinely gone from the row,
not merely hidden by the client.

This is a schema change, not just a trigger, because today
`dm_messages.body` is `text not null check (char_length(body) between 1 and
2000)` (`20260920_social_sync_foundation.sql:245`) and `group_messages.body`
is `text not null` (`20261117120000_groups_v1.sql:26`). Nulling either one
raises a constraint violation. The migration therefore replaces both checks
with the tombstone-aware form
`check (deleted_at is not null or char_length(body) between 1 and 2000)` and
drops `not null` on `body`. A deleted row is allowed to be empty; a live row
is not. Storage objects for deleted media are removed by a scheduled job after
30 days.

**D7. Media goes to Storage, not to base64 in `media_ref`.**
Buckets `dm-media` and `group-media`, path
`<thread_or_group>/<client_msg_id>.<ext>`, private buckets, 1-hour signed
URLs, 1080p client-side cap, generated thumbnail. Upload progress and retry
live in the existing outbox entry, extended with a kind discriminator.

**D8. Pagination is keyset, newest-first, 50 per page.**
`(created_at, id)` cursor, `reverse: true` list, "load older" on overscroll.
`limit: 100` becomes the first page, not the whole thread.

**D9. Presence reuses the heartbeat, it does not duplicate it.**
Foreground truth: Realtime **Broadcast** presence on a per-user channel
(join/leave, no rows). Background truth: `devices.last_seen_at`, which
`HeartbeatService` **already writes** every ~5 min with a server-side 60 s
no-op guard. Chat adds no second write path and no `presence` table; it only
reads the column the heartbeat already maintains and overlays the live
broadcast when both peers are in the app. The header renders three honest
states: "Active now", "Active 12m ago", "Offline". If both sources are silent,
show "Offline", never "Online". A user with heartbeat consent off simply has
an aging `last_seen_at`, which is the designed privacy behaviour, not a bug.

**D10. The outbox stays the source of truth for sends.**
No second queue. Extend `OutboxEntry` with `kind` and `mediaPath`. Bubble
state is derived from the outbox entry: no entry = sent; entry with 0
attempts = sending; entry with attempts > 0 and not yet acked = retrying;
terminal failure = failed with a tap-to-retry.

**D11. One migration, two flags, no gateway restarts.**
All schema changes land as a single idempotent file; every client surface sits
behind `RemoteConfigService.featureEnabled('social_chat_v2', fallback: false)`
or `featureEnabled('social_profile_v2', fallback: false)`. The explicit
`fallback: false` is not decoration: the signature default is `true`, so a
bare call with an unseeded key would be ON (see 2.6). With it, both flags are
off for the first ring. These are names inside the existing `features` JSON,
so no new flag plumbing is written. No gateway changes, no release tagging
without explicit go-ahead.

**D12. Out of scope on purpose.**
End-to-end encryption, message search over encrypted blobs, voice/video
calling, stories/ephemeral 24h content, and a web client. Each is a product
of its own and would double this plan's surface. We note them and move on.

**D13. Block is enforced in the database, not only in the UI.**
Today `blockUser` writes a row and the send path ignores it. The migration adds
a BEFORE INSERT trigger on `dm_messages` only - blocking is a DM relation,
and silently rewriting group membership on block would be its own surprise;
groups get the P6 owner-moderation path instead (kick). The trigger raises
when either participant has a `blocked` friendship row toward the other.
Client-side checks are a courtesy; the trigger is the guarantee. This
also closes the "blocked user can still DM" hole without a new table. Because
it is server-side, it protects the **old client too** and is therefore applied
with the migration, never gated behind `social_chat_v2`.

**D14. Kids profiles are not social identities.**
`is_kids` lives on local profiles (`kids_mode.dart`, gold ring badge), but
social identity is per *account* (`usernames.user_id`, `social_profiles.user_id`).
That mismatch is real and must be handled, not papered over. The rule: an
account whose only profile is a kids profile is marked
`social_profiles.is_kids = true`, gets no public handle, never appears in
friend search, and can neither open nor receive a DM. An account that has both
an adult and a kids profile keeps its social identity on the adult side; the
kids profile simply never renders social surfaces locally, and switching to it
hides the social tab. Enforced by the `is_kids` flag in `search_users` and the
DM trigger, not by hiding a button. If a user only ever uses a kids profile,
the social tab is absent rather than empty.

**D15. New events reuse the push pipeline with new kinds.**
Mentions and message requests do not get a new notification system.
Reactions deliberately get no push at all (section 9.2), so `reaction` is
not added to the guard. `social_push_guard.kind` is widened only to
`('friend_request','dm','group','mention')`; the new kinds inherit the
existing per-pair cooldown, per-sender cap (20 friend requests / 60
dm+group per window), quiet hours, `hide_message_preview`, and app-version
gate. A tap resolves through `PushRoute` to `PushTarget.dm`/`group`, and
`_ackSocialOpen` records the receipt exactly as it does today.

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

Tombstone-safe body (see D6). Both tables must be relaxed or the delete
trigger cannot scrub anything:

```sql
alter table public.dm_messages
  alter column body drop not null,
  drop constraint if exists dm_messages_body_check,
  add constraint dm_messages_body_check
    check (deleted_at is not null or char_length(body) between 1 and 2000);

alter table public.group_messages
  alter column body drop not null,
  drop constraint if exists group_messages_body_check,
  add constraint group_messages_body_check
    check (deleted_at is not null or char_length(body) <= 2000);
```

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

Cost and abuse, stated up front because "free media" is how chat products go
bankrupt: a 1080p JPEG is ~250 KB after downscale and a 60 s AAC voice note is
~500 KB. At 1,000 daily active users sending 20 media items/day that is
~5 GB/day of new objects, ~150 GB/month, plus egress on every signed URL.
Mitigations, all cheap: client downscale before upload (P4), a per-user daily
upload quota enforced by `take_token` on a `media_upload` bucket, 30-day purge
for orphaned objects (uploaded but never referenced by a message), and signed
URLs minted for 1 h and never stored in the message row - the row stores the
storage path, the client mints a URL on render. No public bucket, ever.

### 5.6 Social profile, requests, and block enforcement

```sql
create table if not exists public.social_profiles (
  user_id       uuid primary key references auth.users(id) on delete cascade,
  display_name  text check (display_name is null or char_length(display_name) between 1 and 40),
  bio           text check (bio is null or char_length(bio) <= 150),
  link          text check (link is null or char_length(link) <= 200),
  banner_path   text,
  avatar_path   text,  -- 2026-12-07 (Phase 0): cross-device profile photo (see §13)
  is_kids       boolean not null default false,
  show_presence boolean not null default true,
  taste_public  boolean not null default false,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
```

RLS: owner full access (`user_id = auth.uid()`). Peer reads go through one
security-definer RPC, `social_profile_get(p_user_id uuid)`, matching the
`resolve_usernames` pattern - this is the only way to read a peer's row given
owner-only RLS. No broad SELECT policy, because a broad policy on a table with
`link` and `is_kids` invites scraping.

```sql
create table if not exists public.dm_requests (
  thread_id   text primary key references public.dm_threads(thread_id) on delete cascade,
  requester_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  state       text not null default 'pending'
              check (state in ('pending','accepted','deleted','blocked')),
  created_at  timestamptz not null default now()
);
```

A DM thread whose participants are not mutual friends starts in `pending`;
the message still lands in `dm_messages` (so accepting does not lose it) but
the hub hides it from the main inbox until `accepted`. RLS is participant-only
on both sides.

Block enforcement (D13), as a trigger rather than client logic:

```sql
create or replace function public.dm_block_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (
    select 1
    from public.dm_threads t
    join public.friendships f
      on f.requester_id in (t.user1_id, t.user2_id)
     and f.addressee_id in (t.user1_id, t.user2_id)
     and f.requester_id <> f.addressee_id
    where t.thread_id = new.thread_id
      and f.status = 'blocked'
  ) then
    raise exception 'blocked';
  end if;
  return new;
end $$;

drop trigger if exists trg_dm_block_guard on public.dm_messages;
create trigger trg_dm_block_guard before insert on public.dm_messages
  for each row execute function public.dm_block_guard();
```

Request creation is server-side too, or the table above is decoration: a
BEFORE INSERT trigger `trg_dm_request_guard` on `dm_messages` - named to sort
after `trg_dm_block_guard`, so Postgres fires the block guard first and a
blocked pair raises instead of quietly becoming a request - upserts a
`dm_requests` row (`state = 'pending'`, requester = `sender_id`, recipient =
the other thread participant) when the pair has no `accepted` friendship
row, and leaves the message itself in place so accepting loses nothing. An
`accepted` friendship skips the upsert entirely. The client never writes
`dm_requests` directly.

### 5.7 Rollback

Every object is additive. Rollback is `drop table ... cascade` for the two
state tables, two reaction tables, `social_profiles`, and `dm_requests`;
`drop column` for the five message columns; restore the original `body`
constraints; and drop the new triggers/policies. No message is mutated by the
rollback itself. We write the rollback file at the same time as the forward
file, and we do not apply either until the phased client is ready to run
against it.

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
  Reversed means index 0 is the newest message, so the newest bubble is
  anchored to the bottom inset without a jump on keyboard open.
- Day separators, per-message time on the last bubble of a run, sender
  grouping (same sender within 5 min = tighter spacing, one avatar).
- Bubble state ticks wired to the outbox: clock / single check / double check
  / red retry.
- Keyboard inset handling, tap-to-dismiss, and a send that does not steal
  focus.
- Entrance animation (fade + 8 px rise) on new bubbles; haptic on send. All
  timings come from `DizzyMotion` per section 7.1 - no new durations.
- Long-press opens a bottom sheet with only what P1 can honour: Copy,
  Report, Mute thread. Reply and Delete appear in P2, when the schema
  exists to back them. No dead buttons: anything not built is not shown,
  disabled or otherwise.

Acceptance: on a 500-message thread, sending keeps the newest message in
view; 60 fps scroll on the RMX1921; no regression in the existing test suite
(1,932 `test`/`testWidgets` call sites across 241 files at audit time).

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
  (client currently subscribes to INSERT only). Delete is the tombstone from
  5.2: the trigger scrubs body/media/preview, and the bubble renders
  "Message deleted" rather than a gap.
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
- Presence reuses `HeartbeatService`: its existing `devices.last_seen_at` is
  the background truth, and a foreground Realtime Broadcast channel is the
  live overlay. No new write path, no second heartbeat, no presence table.
- Header renders Active now / Active 12m ago / Offline. Group chat shows
  "Ana is typing" with a 3-person collapse ("Ana and 2 others").
- Privacy: the existing heartbeat consent flag is the switch; when consent is
  off, peers see an aging last-seen and typing is suppressed. Presence is a
  courtesy, not surveillance.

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
  the new `social_profiles` table keyed by `user_id` (section 5.6). It is a new
  table on purpose: `profiles` is a multi-row local-profile store and
  `usernames` is a rename ledger, and overloading either one breaks a
  different feature the first time someone edits their bio.
- Graph counts: **friends** and **mutual friends**, not followers/following.
  Dizzy's graph is mutual by design (`dizzy_friend_service.dart` writes
  requester/addressee with a `status`), so a follower count would be a fiction.
  Show "Friends 42" and "12 mutual" on someone else's profile; tapping opens
  the same list `friends_page.dart` already renders.
- Kids rule: if `social_profiles.is_kids`, the profile renders read-only with
  no Message button, no link field, and no appearance in search. See D14.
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
  anti-spam control we can add, and section 5.6 already defines the table, so
  it costs one page, not one schema.
- Discovery: "People with your taste" and "Friends of friends", capped at 10,
  each with a one-line reason. No infinite feed. Reuse `search_users`; do not
  write a second ranking path.
- Search: people and groups go through the existing `search_users` RPC and
  `resolve_usernames` batch lookup. Only *message* search is new, and it is
  per-thread and local-first. Anything else is a rebuild of working code.
- Group admin, finally: rename (owner), kick member (owner), transfer
  ownership, and a join-by-invite-link that respects the existing
  `group_members` role check. Today the group service has none of this, which
  is why a bad member cannot be removed.
- Older-history pagination everywhere (`limit` becomes a page size).
- Safety: report from any message with a reason picker, mute from the thread
  header, and surface block from the profile and thread (the row and the
  trigger already exist after 5.6). Reports reuse `ban_reports_appeals`.
- Abuse throttling: wire `take_token` into the DM and group send paths
  (e.g. 30 messages / 60 s / user, 5 new threads / hour / user). It is already
  implemented server-side and merely uncalled.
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
| Profile: bio, links, highlights, friend + mutual counts | P5 | friends, not followers |

Deliberate divergences from Instagram, with a reason:

| Instagram does | Dizzy does | Why |
|---|---|---|
| Followers / following (one-way) | Mutual friends + mutual count | The graph is already mutual; a one-way count would be invented |
| Public profile for everyone | Kids profiles are private and unsearchable | Kids mode is a real, shipped feature |
| Stories / highlights (ephemeral) | Pinned "Top 4" only | Out of scope, and a watch app has better permanent artifacts |
| Infinite explore feed | Capped "People with your taste" (10) | No engagement-farm incentive; the app is for watching, not scrolling |
| Read receipts always on | `show_presence` toggle, default on | Matches the existing heartbeat consent model |

### 7.1 Motion and feel (real tokens, no new constants)

`lib/design/dizzy_tokens.dart` is a frozen single source of truth and states
the rule plainly: no new hard-coded color, size, spacing, radius, or duration.
So the feel spec is a mapping onto tokens that already exist, not a new
motion system.

Available: `DizzySpace` (4-pt grid: 4/8/12/16/24/32/48), `DizzyRadius`
(8/12/16/24), `DizzyType` (Poppins; 32/24/20/16/14/12/10.5/10),
`DizzyMotion` (instant 150, fast 250, standard 350, slow 600, hero 700,
reverse 500; curves `easeOut` = easeOutCubic, `easeInOut` = easeInOutCubic,
`snappy` = fastOutSlowIn), `DizzyGlow` / `DizzyGradients` for the outgoing
ember, `DizzyColors.accent` `0xFFE50914`, and `DizzyLight` for the light
palette.

The mapping:

| Moment | Token | Detail |
|---|---|---|
| New bubble entrance | `DizzyMotion.instant` + `easeOut` | 8 px rise + fade, once, never replayed on scroll |
| Send tap feedback | `DizzyMotion.fast` + `snappy` | button scale 1.0 -> 0.94 -> 1.0, haptic light |
| Tick clock -> sent -> seen | `DizzyMotion.instant` | cross-fade, no bounce; state is truth, not decoration |
| Reaction pop | `DizzyMotion.instant` + `snappy` | 1.0 -> 1.15 -> 1.0, 48x48 hit target |
| Long-press sheet | `DizzyMotion.fast` + `easeOut` | slide up, scrim at 0.4, dismiss by drag or tap |
| Thread open | `DizzyMotion.fast` + `easeOut` | header name and avatar settle, list fades in |
| Typing dots | 900 ms loop, 3 dots staggered 150 ms | opacity 0.25 -> 1.0 -> 0.25; stops instantly on send |
| "New messages" pill | `DizzyMotion.fast` | appears only when scrolled away, tap jumps |
| Jump-to-parent flash | `DizzyMotion.slow` | one accent-tinted wash, not a strobe |
| Outgoing bubble | `DizzyGradients` + `DizzyGlow` | existing ember glow; do not add a second shadow |
| Spacing inside a bubble | `DizzySpace.sm` / `md` | 12 px vertical, 16 px horizontal; run grouping uses 4 px |
| Bubble corner | `DizzyRadius.lg` (16) with one 4 px tail | tail mirrors under RTL |

Rules that make it feel expensive rather than animated: every transition is
interruptible (a second message during an entrance does not queue); nothing
animates on scroll; `MediaQuery.disableAnimations` collapses all of the above
to `Duration.zero`; and the only glow in the list is the outgoing bubble's,
because a glow per item is the fastest way to lose 60 fps.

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

### Cross-cutting: accessibility and RTL

Motion lives in 7.1; these are the accessibility and directionality rules that
apply to every phase. They are cheap now and expensive to retrofit, so they are
part of each phase, not a later cleanup.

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
2. Client phases ship behind
   `RemoteConfigService.featureEnabled('social_chat_v2', fallback: false)`
   (P1-P4) and `featureEnabled('social_profile_v2', fallback: false)` (P5-P6).
   The explicit `fallback: false` is what makes an unseeded key default off -
   the signature default at `remote_config_service.dart:87` is `true` (see
   2.6 and D11). These are entries in the existing `features` JSON map.
3. Ring 1: this device (the RMX1921 that already validated 1.3.9). Ring 2:
   anyone who opts in from the profile hub. Ring 3: on by default.
4. Kill switch: flipping the flag returns the old chat surface. The schema
   stays; nothing breaks because the old client ignores the new columns.
   Exception: the block trigger and `take_token` wiring are safety, not
   features, so they are never behind the flag and take effect for every
   client the moment the migration lands.
5. No release tag, no push campaign, and no gateway change without your
   explicit go-ahead - the same rule that kept 1.3.10 unpublished.

### 9.1 Compatibility matrix (old client x new schema)

The migration is additive, but "additive" is a claim to prove, not assume.
This matrix is the proof obligation for every phase.

| Client | Schema | Behaviour | Must hold |
|---|---|---|---|
| old (1.3.10) | old | today | baseline |
| old (1.3.10) | new | old code, new columns | INSERT into `dm_messages` still succeeds (body CHECK relaxed, no new NOT NULL); old SELECT ignores unknown columns; old client never sees `dm_requests`, so a stranger's DM still appears in its inbox (accepted, temporary) |
| new | old | flag on, migration not applied | every new call must degrade, not crash: reactions/receipts read `[]`, `social_profiles` read falls back to `usernames`, `dm_requests` absence means "no requests", tombstone columns absent means "nothing deleted" |
| new | new | target | full feature set |

The "new client, old schema" row is the one that bites in practice, because a
flag can be flipped before a migration in a bad deploy order. Rule: the client
detects a missing RPC/table (PostgREST `PGRST202` / `42P01`) once, caches the
negative result for the session, and hides the dependent affordance. It does
not retry-loop and it does not crash. This is tested in P2 and P5 with the
migration deliberately withheld.

### 9.2 Push and notification deltas

Every new durable event has exactly one push decision, made now so it is not
improvised later:

| Event | Push? | Kind | Suppression |
|---|---|---|---|
| DM message | yes (exists) | `dm` | active thread, mute, quiet hours, `hide_message_preview` |
| Group message | yes (exists) | `group` | same |
| Friend request | yes (exists) | `friend_request` | cap 20/window |
| Reaction to my message | no | - | reaction is ambient; a push would be noise |
| Mention in a group | yes, new | `mention` | same pipeline, per-pair cooldown |
| New message request | yes, new | `friend_request` | cap applies; body never shown |
| Message deleted by sender | no | - | realtime UPDATE removes the bubble |

`PushRoute` already maps `dm`/`group` to `PushTarget.dm`/`group`; `mention`
reuses `PushTarget.group` with the message id carried for scroll-to. No new
notification service, no new FCM topic.

### 9.3 Instrumentation: how we prove the 100x numbers

Section 1's table is only real if it is measured. Each number gets one event,
emitted through the existing analytics/log path, not a new SDK:

- `chat_send_tap` -> `chat_bubble_local_echo` (ms delta = local echo).
- `chat_msg_inserted` with `client_ts` -> `chat_msg_rendered` (peer latency p50/p95).
- `chat_thread_open` -> `chat_seen_broadcast_sent` (seen latency).
- `chat_typing_sent` / `chat_typing_rendered` (typing latency, and expiry).
- `profile_open` -> `profile_first_paint` (cold/warm split).
- `chat_scroll_jank` frame budget sample on a 500-message thread (frame > 16.6 ms count).

Acceptance for the whole plan is a dashboard that shows these six, with the
before/after numbers from the same device. If a number cannot be measured, it
is removed from section 1 rather than hand-waved.

---

## 10. Test plan

- Unit: unread math from server cursors; receipt monotonicity; reaction
  aggregation; outbox state machine; keyset cursor construction.
- Widget: bubble states (sending/sent/seen/failed), long-press sheet, reply
  quote rendering with a deleted parent, typing indicator expiry, and the
  reduced-motion path (animations collapse to zero, content still appears).
- RLS (SQL): a non-participant cannot read reactions, receipts, or state rows;
  a sender cannot edit after 15 minutes; an owner can tombstone but not edit;
  a blocked pair cannot INSERT a DM (the trigger raises); a live row with an
  empty body is still rejected while a tombstone with an empty body is
  allowed; `search_users` never returns a `is_kids` social profile.
- Compatibility (SQL + client): with the migration withheld, a new client
  reads `[]` for reactions/receipts, falls back to `usernames` for identity,
  and hides requests instead of throwing. The old client still inserts a
  message into the new schema.
- Integration on device: airplane-mode send and reconnect; two-device unread
  and Seen; reaction under 400 ms; 500-message scroll; cold profile paint;
  the six instrumentation events from 9.3 actually arrive.
- Regression: the existing test suite (1,932 `test`/`testWidgets` call sites
  across 241 files at audit time) must stay green at every phase boundary.
  Any test that has to change gets an explicit note in the commit
  message explaining why the behaviour changed.

---

## 11. Decisions I need from you

The first question from the previous draft is now answered by the code, not by
preference: `profiles` exists but is a multi-row local store and `usernames` is
a rename ledger, so the public identity goes in a new `social_profiles` table
(section 5.6). It is no longer an open decision.

1. **Presence default: on or off?** On is friendlier; off is safer. I lean on,
   with a visible toggle, because the current hardcoded "Online" is already a
   promise we are breaking.
2. **Message requests for non-friends: ship in P6 or pull forward?** Pulling
   forward delays chat polish by about two days but prevents the first spam
   incident. Your call. The table and trigger already exist in 5.6 either way.
3. **Do we want the taste card at all?** It is the most differentiated thing
   in this plan and the only one that needs an explicit consent design.
4. **15-minute edit window and 30-day media retention: acceptable?**
5. **Kids profiles: hide the social tab entirely, or show it read-only?** D14
   assumes "absent if the only profile is a kids profile". Confirm.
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

---

## 13. Phase 1 implementation notes (2026-12-07)

Phase 1 (P1 + P3, no schema) landed in the working tree and is verified — see
`docs/qa/phase-progress.md`. Four honest limits of the no-schema pass:

1. **Peer last-seen is not readable client-side.** `devices` RLS is owner-only
   (`20260920_social_sync_foundation.sql:89`, "Users own their registered
   devices"; admins got a read policy in `20261033_admin_realtime.sql`). The
   "Active 12m ago" state therefore needs a security-definer presence RPC in
the P2 migration. Phase 1 ships foreground-only truth: typing / "Active now" /
`@handle` / "Offline".
2. **Report deferred to P6.** No client report path exists in `lib/` today;
   `ban_reports_appeals` is server-side only. Phase 1's long-press sheet
   omits Report rather than ship a dead button.
3. **Mute deferred to P2** (`dm_thread_state.muted_until`). No device-local
   fake toggle in Phase 1.
4. **Profile photos are device-local** (`ProfileAvatarService`: stored on this
   device, never uploaded). Phase 1 renders the resolver avatar (URL photo if
   one exists, preset token, or initial) in search, inbox, chat header,
   bubbles, and roster. Cross-device photos require the Storage +
   `social_profiles.avatar_path` sync designed in Phase 0 (this doc, §5.6
   amendment) and built in P5.

### §5.6 amendment — `avatar_path` (2026-12-07, Phase 0)

The owner requires a set profile picture to appear in search and messaging on
other devices. `profiles.avatar` is a monogram token and never uploaded, so:
add `avatar_path text` to `social_profiles` (storage **path**, private
`avatars` bucket, signed URLs on render); upload-on-change in P5; and update
`resolve_usernames` / `search_users` in the P2 migration to coalesce the synced
path ahead of `profiles.avatar`. Render fallback order is
signed avatar_path URL → resolved peer URL → preset token → name initial.
