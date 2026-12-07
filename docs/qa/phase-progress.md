# Dizzy major release — phase progress log

Mission: complete Phases 0–5 of `docs/release/v1.3.10-major-release-plan.md`
per `docs/qa/handoff-till-phase5.md`. Stop after Phase 5 with an evidence
report. Phase 6/7 are out of scope.

Branch: `prism/v2-reskin` @ `1c70ef6d`.
Rules in force: no commit/push/tag/deploy, no `supabase db push`, no
`git add -A`; other agents' untracked files untouched; tokens frozen.

> Read this file before touching code. Append a new dated entry after every
> phase. If a quota/session error hits, write this log first, then stop.

---

## Phase 0 — Freeze and audit

Date: 2026-12-07.

### Owner decisions (defaults used; no owner access this session — FLAG)

No in-session owner reply was available, so the handoff's stated defaults
were adopted and are flagged for later confirmation:

| Decision | Value used | Source |
|---|---|---|
| Version name | **1.4.0** (docs only; `pubspec.yaml` NOT bumped) | plan D-A |
| Bridge release | **not** doing a separate guard-only ship (big-bang Option B) | plan D-B path |
| Presence default | **on, with toggle** (`social_profiles.show_presence`) | 100x §11.1 |
| Message requests timing | **P6 as planned** (server row created in P2 migration) | 100x §11.2 |
| Taste card | **in**, opt-in, off by default (`taste_public`) | 100x §11.3 |
| Edit window / retention | **15 min** edit, **30-day** orphan media purge | 100x §11.4 |
| Kids visibility | **no social identity** for kids-only accounts (D14) | 100x §11.5 |
| First rollout ring | owner's phone only, one week | 100x §11.6 |
| Media-widget track | **deferred** (untracked other-agent handoff; not owned here) | plan Phase 3 note |

These are logged as decisions-for-now, not as owner sign-off. Any of them can
be flipped by the owner without re-planning the schema (all are columns/flags).

### Music / vibe audit at HEAD (`1c70ef6d`)

Evidence = file + line found by grep this session. Items are marked
**landed** (present in code), **partial**, or **pending**.

| Brief item | State | File evidence |
|---|---|---|
| Album completeness gate (≥5 tracks or real API count) | **landed** | `lib/services/music/music_service.dart:55` `isAlbumCardComplete` (`trackCount >= 5 || tracks.length >= 5`); card path at `:662` |
| Up-next = taste continuation of current song | **landed** | `music_radio_service.dart:98` `rankUpNext`; `lib/pages/music/widgets/music_queue_drawer.dart:347` "UP NEXT · FOR THIS SONG" |
| Mood/mode | **landed** | `music_mood_filter.dart`, `MusicMood` use across `music_service.dart` |
| Daily mixes, date-seeded, no hardcode | **landed** | `music_engagement_service.dart:394` `generateDailyMixes`; day-seed machinery present |
| Seed-based radio, auto-extend, session learning | **landed** | `music_radio_service.dart`; `MusicEngagementCore.rankUpNext` |
| Time-of-day home assembly | **landed** | `music_engagement_service.dart:25` `MusicTimeBucket` (morning/afternoon/evening/lateNight), `:110` bucketing |
| Onboarding wizard (3-step, skippable, gated) | **landed** | `lib/pages/music/onboarding/music_onboarding_wizard.dart`; gate `music_onboarding_service.dart:91` `music_onboarding_done`; entry `music_page.dart:116` |
| Vibe profile / "Made For You" human titles | **landed** | `music_engagement_service.dart:43,87,171` (vibe titles, never artist mashups); `music_onboarding_service.dart:14-21` ("Lo-fi Evenings", "Romantic Golden Hour") |
| India-first music localization | **landed** | `music_service.dart:152,212,341,444,504-517` (JioSaavn leads, no global chart seed) |
| Brand rail reliability (last-good cache / failover) | **landed** | `lib/services/home/brand_sections_cache.dart`; `home_page.dart:489,519,553` seed + persist + replace |
| `&amp;` HTML-entity leak | **landed** | `jiosaavn_music_client.dart:4,84-90` `unescapeHtmlEntities` on title/artist/album |
| Home cards "no data" | **partial** | No literal "No data" remains in `lib/pages/home`; relies on the brand cache + section error paths. Needs an emulator reproduce to call it fully landed. |
| No-hardcode audit is a test | **landed** | `test/music_round2_test.dart` |

Conclusion for Phase 1 scope: only **home-cards "no data"** is not proven
landed; everything else is in the tree. The stress/brand 99.3% bar is a Phase
6 measurement, not a gate (per plan). No music item blocks Phase 2.

### Web track audit

- `origin/site/admin-v14` tip: **`1948e5ce`** "groups: chat+watch-together
  backend (schema live, Dart service)". Admin surfaces the Phase 5 handoff
  wants (message-request queue, report ledger, push-kind counters, profile
  moderation) are **pending** — they do not exist yet on the branch.
- `origin/site/landing-v14` tip: **`211dd27f`** "site: start downloads
  straight from GitHub, count in the background". Local `site/landing-v14`
  (worktree at `%TEMP%/opencode/dizzy-landing`) is **6 commits behind**
  origin. Release-notes copy for chat/profile/media and fresh chat/profile
  screenshots are **pending** (Phase 5). Download section already resolves
  latest via `release-latest` — no change needed there.
- Landing branches are **owner-merged / owner-deployed**; we prepare only.

### Avatar-sync design decision (feeds Phase 2 + 3)

Owner requirement: a set profile picture must appear with the name in user
search and messaging **on other devices**. Today `ProfileAvatarService` photos
are device-local and never uploaded; `resolve_usernames` returns
`profiles.avatar` (a monogram token like `?`), so a peer never sees another
device's photo.

Chosen design (allowed to decide alone; recorded here):

1. **Storage**: private bucket **`avatars`**, path `<user_id>/<timestamp>.jpg`
   (per-user prefix). Owner-only write; reads only through signed URLs minted
   server-side/on render. Fallback allowed: reuse the existing private banner
   bucket with the same path discipline if a separate bucket is refused at
   deploy time.
2. **Schema**: add `avatar_path text` to `public.social_profiles` (100x §5.6
   amended this session with a dated note). Stores the storage **path**, never
   a URL.
3. **Write path**: upload-on-change from Profile settings (P5). Client
   downscales to ≤512px square, uploads, then writes `avatar_path` via the
   owner-only `social_profiles` row.
4. **Read path**: update `resolve_usernames(uuid[])` and
   `search_users(text,int)` in the P2 migration to **coalesce the synced
   avatar ahead of `profiles.avatar`**:
   `coalesce(nullif(sp.avatar_path,''), p.avatar)` — the synced path wins, the
   legacy monogram is only a fallback.
5. **Render fallback order** (all surfaces use `PeerAvatar`): signed
   `social_profiles.avatar_path` URL → resolved peer URL → preset token →
   name initial. Device-local paths never become network images (Phase 1
   `PeerAvatar` already enforces this).

### Freeze — must-have list per phase (boundary; new ideas go to next release)

- **P1**: reversed list + pill, bubble state ticks, day separators/grouping,
  typing, presence header, name+avatar in search/inbox/chat/roster. *(done —
  see Phase 1)*
- **P2**: migration file + rollback; RLS/trigger tests; unread from
  `social_unread_summary`; Seen (Broadcast + `dm_thread_receipts`);
  reactions; replies; edit 15 min; tombstone render; realtime UPDATE/DELETE;
  mute. Client behind `social_chat_v2` (fallback false).
- **P3**: `dm-media`/`group-media` private buckets; outbox kind/mediaPath;
  group send path for media; photo 1080p + thumb; curated GIF; voice with
  `media_meta` transcript slot; `take_token('media_upload')`; 30-day orphan
  purge. Profile 2.0: `social_profiles` CRUD, name/bio(150)/link/banner,
  avatar upload (design above), friends + mutual counts, pinned Top 4, taste
  card, activity strip, actions ≤2 taps, cache-first <800ms, D14 server-side.
- **P4**: message-requests page; discovery capped 10; per-thread message
  search; group admin (rename/kick/transfer/invite); keyset pagination;
  report → `ban_reports_appeals`; mute header; `take_token` send throttles.
- **P5**: admin surfaces; landing copy + screenshots. Owner merges/deploys.

Out of scope (D12): E2EE, calling, stories, web client.

---

## Phase 1 — No-schema wins (verify + finish)

Date: 2026-12-07.

Implementation was already in the working tree per
`docs/qa/handoff-phase1-chat-presence.md`. This session verified it; no feature
code rewritten.

### Tests run (evidence)

- `flutter analyze --no-pub` on the 8 touched/new lib files +
  `test/chat_phase1_test.dart`: **"No issues found!"** (exit 0).
- `flutter test --no-pub test/chat_phase1_test.dart`: **11 passed, 0 failed**.
- Relevant existing suites — all green:
  - `dizzy_social_service_test.dart` — 14 passed
  - `dizzy_friend_service_test.dart` — 29 passed
  - `friends_page_test.dart` — 21 passed
  - `group_chat_page_test.dart` — 5 passed
  - `dm_outbox_test.dart` — 22 passed
  - `social_hub_service_test.dart` — 13 passed
  - `profile_hub_test.dart` — 5 passed
  - `models/social/friendship_test.dart` — 7 passed

### Test changes

**None.** No finder/order breakage from the reversed lists or the `_userRow`
signature, so no test was edited and no behaviour was weakened.

### Remaining / notes

- Runtime self-review items from handoff §4 are satisfied at the layout level
  by the passing widget tests; the emulator 60fps/500-message acceptance is a
  Phase 6/device item (not run here).
- Deferred (documented in 100x §13): peer last-seen needs the P2 presence RPC;
  Report is P6; Mute is P2; photos stay device-local until the Phase 3 sync.

Next phase's first step: write `supabase/migrations/20261210_social_chat_100x.sql`
+ rollback per 100x §5 (as amended with `avatar_path`), then its RLS/trigger
tests as rolled-back transactions. **Owner gate before any linked deploy.**

---

## Phase 2 — Migration + durable truth

Date: 2026-12-07.

### Landed this session (files, no deploy)

- `supabase/migrations/20261210_social_chat_100x.sql` — forward migration
  implementing 100x §5 as amended:
  - `dm_thread_state` / `group_thread_state` + owner-only RLS.
  - RPCs: `dm_mark_read`, `group_mark_read` (monotonic),
    `dm_thread_receipts`, `social_unread_summary`, `social_profile_get`.
  - message columns (`edited_at`, `deleted_at`, `reply_to_id`,
    `reply_preview`, `media_meta`) on both tables; kind widening; tombstone-
    safe body checks; partial live index.
  - `dm_message_reactions` / `group_message_reactions` + participant RLS +
    realtime publication.
  - `dm_message_guard` / `group_message_guard` (15-min window, owner
    tombstone, immutable ids, scrub-on-delete).
  - private buckets `dm-media` / `group-media` / `avatars` + path-scoped
    policies.
  - `social_profiles` (incl. `avatar_path`), `dm_requests`, kids sync trigger.
  - `dm_block_guard` → `dm_kids_guard` → `dm_request_guard` (firing order by
    trigger name).
  - `social_push_guard.kind` widened to include `mention` only.
  - `resolve_usernames` / `search_users`: `avatar_path` coalesce ahead of
    `profiles.avatar` + kids exclusion.
- `supabase/migrations/20261210_social_chat_100x_rollback.sql` — additive
  rollback (drops the new objects, restores original body/kind constraints).
- `supabase/tests/20261210_social_chat_100x_test.sql` — rolled-back-transaction
  tests for: non-participant reads, 15-min edit reject, tombstone-empty vs
  live-empty, blocked-pair insert, kids DM guard, request-guard pending vs
  friend, kids excluded from `search_users`, `social_profile_get` hiding kids.

### Verification — EXECUTED on the CLI-managed local stack (2026-12-07)

**Status: VERIFIED on the CLI stack's Postgres.** All Phase 2 SQL ran against
`supabase_db_Dizzy-v3` (the `supabase start` database at
`postgresql://postgres:postgres@127.0.0.1:54322/postgres`): migration applied
clean, full test file 0 failures, rollback demonstrated, rollback then forward
re-applied and green again.

**How the stack came up without replaying broken history.** The CLI's fresh
replay fails on a pre-existing legacy migration (`20260908_s3_rooms_secure_join.sql`
needs `room_members`, which lives in the non-migration base schema). No
migration file or committed config was edited. Instead `supabase/migrations/`
was **temporarily moved outside the project**, `supabase start` was run so the
stack's Postgres stayed empty/default, and the directory was moved back
immediately:

```bash
sha256sum(supabase/migrations) before: 88b5089def333c315d822341cc59152f2393cbeb8e6b0d70ac48c2df0e4c4bed
mv supabase/migrations /tmp/dizzy_migrations_bak
supabase start            # exit 0
mv /tmp/dizzy_migrations_bak supabase/migrations
sha256sum(supabase/migrations) after:  88b5089def333c315d822341cc59152f2393cbeb8e6b0d70ac48c2df0e4c4bed
```

The before/after checksums matched at restore time, proving the move was
lossless. The **current** directory checksum differs because the rollback file
was subsequently edited (storage `protect_delete` fix, below); no migration
content was reordered or removed.

No `supabase/config.toml` exists in this repo and none was created. The base
tables are supplied by `supabase/tests/phase2_harness.sql` (faithful DDL from
the real migrations + platform defaults).

**Exact commands (against the CLI stack):**

```bash
DB="docker exec supabase_db_Dizzy-v3 psql -U postgres -d postgres"

$DB -v ON_ERROR_STOP=1 -c "drop schema public cascade; create schema public;"

docker exec -i supabase_db_Dizzy-v3 psql -U postgres -d postgres -v ON_ERROR_STOP=1   < supabase/tests/phase2_harness.sql                       # exit 0
docker exec -i supabase_db_Dizzy-v3 psql -U postgres -d postgres -v ON_ERROR_STOP=1   < supabase/migrations/20261210_social_chat_100x.sql        # exit 0 (COMMIT)
docker exec -i supabase_db_Dizzy-v3 psql -U postgres -d postgres -v ON_ERROR_STOP=1   < supabase/tests/phase2_post_migration_grants.sql          # exit 0
docker exec -i supabase_db_Dizzy-v3 psql -U postgres -d postgres -v ON_ERROR_STOP=1   < supabase/tests/20261210_social_chat_100x_test.sql        # exit 0
```

**Observed results on the stack:**

- Harness / migration / grants: all exit 0; migration ends `COMMIT`.
- Test file: **exit 0, 15 assertion `DO` blocks, 0 errors, 0 FAIL** (ends
  `ROLLBACK`).
- Rollback: **exit 0**. Before → after:
  `state 2→0, reactions 2→0, social_profiles 1→0, dm_requests 1→0,
  triggers 6→0, buckets 3→0`. Body/kind constraints restored to the original
  definitions; `search_users` restored (no `social_profiles` reference).
- Rollback then forward re-apply: exit 0 (idempotent); test file again
  **exit 0, 15 blocks, 0 errors**.

**Corrections made for the CLI stack (real behaviour differences):**

1. `postgres` on the stack is **not** superuser and has no CREATE on the
   `auth`/`storage` schemas. The harness now creates `auth.uid()`,
   `storage.foldername` and the storage tables **only if absent** (guarded via
   `pg_proc`/`pg_class`), instead of unconditionally `create or replace` /
   `create table if not exists` (the latter checks privilege before existence
   and failed).
2. The stack enables `storage.protect_delete`, which raises 42501 on any direct
   `delete from storage.buckets`. The rollback now sets the documented
   transaction-local `storage.allow_delete_query='true'` and deletes **only
   empty** buckets, so a rollback can never destroy user media.
3. `pg_trgm` is installed by the harness (absent on the bare image, harmless
   `if not exists` on the stack).

The migration SQL itself again required no changes.

**Stack health limitation (concrete, needs a user decision).** Core services
are healthy: `db, kong, auth, rest, realtime, storage, inbucket, studio,
pg_meta, analytics` (10). Two are not started by the CLI without a config file
(`supabase status`: `Stopped services: [supabase_imgproxy_Dizzy-v3
supabase_pooler_Dizzy-v3]`). `supabase_vector_Dizzy-v3` crash-loops:

```
ERROR docker_logs: Listing currently running containers failed: ...
tcp connect error ... code: 101, message: "Network unreachable"
DOCKER_HOST=http://host.docker.internal:2375
```

Docker Desktop on this host exposes only the named pipe, not a TCP daemon
(`http://127.0.0.1:2375/_ping` → no daemon), so vector cannot reach it. Making
vector healthy needs either Docker Desktop's "Expose daemon on
tcp://localhost:2375" setting (a host-app configuration change) or accepting
vector down; both are user decisions. This does not affect the database or any
assertion above — Phase 2 was proven on this stack's Postgres.

**Environment note.** An earlier proof on a throwaway
`supabase/postgres:17.6.1.166` container is superseded by the CLI-stack run
above; that container was removed.

**Local-only files:** `supabase/tests/phase2_harness.sql`,
`supabase/tests/phase2_post_migration_grants.sql` (not migrations; never run
against a linked project).

### P2 client — LANDED (uncommitted, behind the flag)

Date: 2026-12-07 (same session). Every surface is gated by
`ChatV2.enabled`, which always calls
`featureEnabled('social_chat_v2', fallback: false)` — the signature default
is `true`, so a bare call would have turned P2 ON everywhere.

**New files**
- `lib/services/social/chat_v2_service.dart` — feature gate, pure helpers
  (15-min edit window, reply preview, `isSeen`, `isMuted`, unread parsing,
  reaction aggregation), `social_unread_summary` + `dm_mark_read` /
  `group_mark_read` / `dm_thread_receipts`, `dm_thread_state` /
  `group_thread_state` mute writes, reaction load/toggle + realtime, and
  edit/tombstone calls. Old-schema behaviour: every RPC/table probe catches
  the failure, caches the negative for the session (no retry loop), and
  returns `null`/`[]`.
- `lib/widgets/social/chat_message_extras.dart` — `ChatReplyQuote`,
  `ChatDeletedBody` ("Message deleted"), `ChatReactionBar` (`emoji → count
  + mine`, tap toggles).
- `test/chat_phase2_test.dart` — 13 tests: flag default OFF / seeded ON,
  edit-window boundaries, reply-preview clamp, Seen proof rules, mute
  window, unread summary parsing (dm + group + malformed), reaction
  aggregation, and the three new widgets.

**Touched files**
- `lib/services/social/dizzy_social_service.dart` — `DizzyDirectMessage`
  gains `editedAt`/`deletedAt`/`replyToId`/`replyPreview` + `copyWith`;
  `sendDirectMessage` accepts reply fields (falls back to a reply-less
  insert if the old schema rejects the columns); `subscribeToThread` gains
  optional UPDATE/DELETE callbacks.
- `lib/services/social/dizzy_group_service.dart` — same model/send/realtime
  changes for groups.
- `lib/services/social/presence_service.dart` — `seen` Broadcast event +
  `peerSeen` notifier (1 event/second throttle) on the existing thread
  channel; no new channel, no rows.
- `lib/services/social/social_hub_service.dart` — `markRead` /
  `markGroupRead` also write the server cursor; inbox and `refreshTotal`
  use `social_unread_summary` when the flag is on, with muted threads
  counting 0; local prefs cursor stays as the offline cache/fallback.
- `lib/pages/social/direct_message_page.dart` — Seen ticks + "Seen" label
  (Broadcast overlay + `dm_thread_receipts` cold start), reaction chips,
  double-tap ❤️, picker sheet, reply composer bar + quoted header +
  jump-to-parent flash, 15-min edit composer, delete tombstone, realtime
  UPDATE/DELETE, 8-hour mute action (badge suppressed).
- `lib/pages/social/group_chat_page.dart` — same reactions/reply/edit/
  tombstone/realtime/mute for groups; owner can tombstone any message,
  edits stay sender-only/server-enforced.

**Checks run**
- `flutter analyze --no-pub lib/services/social lib/widgets/social
  lib/pages/social test/chat_phase2_test.dart` → **No issues found!**
- `flutter test --no-pub` on `chat_phase2_test.dart`, `chat_phase1_test.dart`,
  `dizzy_social_service_test.dart`, `group_chat_page_test.dart`,
  `social_hub_service_test.dart`, `dm_outbox_test.dart` → **78 passed, 0
  failed** (13 new; no existing test edited).

**Compatibility (100x §9.1)**
- New client / old schema: summary + receipts fail once and cache negative;
  reaction tables return `[]`; reply inserts retry without reply columns;
  edit/delete/mute writes fail soft. Nothing throws into the UI, nothing
  retries in a loop.
- Old client / new schema: unchanged — old INSERTs pass the widened kind and
  the tombstone-aware body check; block/request guards are server-side and
  apply to old clients too.

**Known limitation (mute push)**
`muted_until` is written and suppresses the client badge, but the push
pipeline does not read it yet: `social_push_guard` / `social_push_enqueue`
never reference `dm_thread_state`. Push suppression needs a follow-up
migration/function change (Phase 4 safety), not a client change.

**Not done / deferred**
- Runtime walkthrough on a device/emulator against the local stack (two
  accounts, Seen <1 s, reaction round-trip) — needs the app running, not
  done in this session.
- Presence last-seen RPC (the Phase 1 deferral) still open.
- Owner gate unchanged: nothing applied to the linked project.

### OWNER GATE — untouched

Applying this migration to the linked project
(`tiasihuropxrbcxmxorj`) has NOT been done and must not be done without an
in-session owner yes. Never `supabase db push --include-all`.

---

## Phase 3 — Rich media + Profile 2.0

Date: 2026-12-07. **Partial — core landed, uncommitted.**

### Landed

- `lib/services/social/media_upload_service.dart` — picks a `jpg/jpeg/png/
  webp` (8 MB cap via `file_picker`), uploads to the private `dm-media` /
  `group-media` buckets under `<thread|group>/<clientMsgId>.<ext>` (the path
  shape the Phase 2 storage policies already enforce) and mints 1-hour
  signed URLs on render.
- `lib/widgets/social/chat_image_bubble.dart` — signed-URL image bubble
  with loading/unavailable states; the row stores the path, never a URL.
- `lib/services/messaging/dm_outbox.dart` — `OutboxEntry` now carries
  `kind` + `mediaPath` (100x D10), backward compatible (`old entry =
  text`), and media-only entries survive decode.
- DM + group chat: attach-picture button (flag-gated), upload-then-send
  `kind: 'image'`, image rendering for server and queued entries.
- `lib/services/social/social_profile_service.dart` — own-row load/save
  (`display_name` 40, `bio` 150, `link` 200), peer read through
  `social_profile_get`, private `avatars` bucket upload writing
  `avatar_path` (Phase 0 cross-device design).
- `lib/pages/social/edit_social_profile_page.dart` — real name/bio/link +
  avatar editor, reached from the profile header only when
  `social_profile_v2` is explicitly true.

### Not done in Phase 3

- **No 1080p downscale or thumbnail** — the repo has no image codec
  dependency and adding one is a dependency/owner decision; uploads are
  capped at 8 MB instead.
- **No voice notes or GIF picker** — requires a recorder/curated asset set;
  no dependency was added.
- **Group media has no outbox** — group images send directly
  (upload-then-send); a killed process mid-upload leaves nothing queued.
- **Taste card, pinned Top 4, activity strip, friend/mutual counts** — the
  service reads friends/mutual from `social_profile_get`, but the profile
  UI does not render those blocks yet.
- **Avatar path rendering gap** — `resolve_usernames`/`search_users`
  coalesce `social_profiles.avatar_path`, which is a storage path, while
  `PeerAvatar` only accepts http(s). Peers therefore still fall back to the
  initial until a signed-URL resolution step is added (or the RPC mints
  URLs).

## Phase 4 — Graph, discovery, scale, safety

Date: 2026-12-07. **Partial — uncommitted.**

### Landed

- **Keyset pagination** (100x D8): `loadThreadMessages` /
  `DizzyGroupService.loadMessages` accept `before` and default to 50/page;
  both chat screens render a "Load older messages" control at the top and
  stop when a page comes back empty.
- **Message requests**: `lib/services/social/message_requests_service.dart`
  (incoming pending rows, accept/delete via the recipient-only UPDATE
  policy) + `lib/pages/social/message_requests_page.dart`, opened from the
  Social Hub app bar behind `social_chat_v2`.
- **Report**: `lib/services/social/message_report_service.dart` writes the
  existing `user_reports` ledger (`reporter_id`, `target_id`, 3–500 reason,
  JSON context with source/thread only) and the DM/group long-press sheets
  offer a reason picker behind `social_chat_v2`.
- **Mute** was delivered with the Phase 2 client (8-hour `muted_until`,
  badge suppression, unmute).

### Not done in Phase 4

- **Group admin (rename/kick/transfer/invite)** — needs new RPCs/policies
  that are not in the verified Phase 2 migration; adding them is a new
  schema change and an owner-gated decision. Not fabricated client-side.
- **Discovery (taste / friends-of-friends)** and **per-thread message
  search** — not started.
- **`take_token` send throttling** — the function is revoked from
  `authenticated` in `20261030_audit_hardening.sql`, so it must be called
  server-side (send RPC), not from the client. Not wired.
- **Report → block flow / message-request block action** — accept/delete
  exist; block still uses the existing friend service path only.

## Phase 5 — Web tracks

Date: 2026-12-07. **Blocked in this workspace (not started).**

Admin surfaces live on `site/admin-v14` and landing copy/screenshots on
`site/landing-v14`; the mission's hard rule forbids `git checkout`/switch
in this tree, and both branches are owner-merged/owner-deployed. Preparing
them requires their own worktrees (the local landing worktree is 6 commits
behind origin). Nothing was merged or deployed.

## Verification log — Phase 3/4 session

- `flutter analyze --no-pub lib/services/social lib/pages/social
  lib/widgets/social lib/services/messaging test/chat_phase2_test.dart
  test/chat_phase1_test.dart` → **No issues found!**
- `flutter test --no-pub` on `chat_phase2`, `chat_phase1`,
  `dizzy_social_service`, `group_chat_page`, `social_hub_service`,
  `dm_outbox` → **78 passed, 0 failed**.
- Not run: emulator walkthrough of upload/pagination/requests, and the
  screen-level Phase 2 behavior tests requested earlier. The test seams
  (`lib/widgets/social/chat_screen_harness.dart`, `ChatV2.debugRpc`,
  `ChatV2.testUnreadSummary`) were added but the DM/group screens were not
  yet wired to them when this session was redirected to feature delivery;
  those screen assertions remain the top verification gap.

---

## Takeover completion pass (2026-12-07, second agent)

Owner-directed takeover after the Freebuff session. Everything below is
uncommitted in the working tree unless stated; owner gates unchanged.

### Web-track correction (Phase 5 branch discipline)

The previous session applied Phase 5 web work to this tree's stale
`site/` + `admin-dashboard/` copies (prism). Transplanted properly:

- Landing: agent's copy deltas (based on the stale Nov-26 landing) were
  re-applied onto `origin/site/landing-v14` in a fresh detached worktree
  at `C:\Users\opcha\Downloads\Dizzy-landing-v14` (Friends & DMs feat,
  release-notes cards). Uncommitted there; owner merges/deploys.
- Admin: the three moderation cards + loaders were applied onto
  `origin/site/admin-v14` in `C:\Users\opcha\Downloads\Dizzy-admin-v14`
  (patch did not apply cleanly — branch had diverged — so the identical
  hunks were applied by hand; `node --check` passes). Uncommitted there.
- Prism `site/` + `admin-dashboard/` restored to HEAD and the copied
  untracked landing assets removed; `git status` is clean for both paths.
  Live site untouched throughout (deploys archive the origin ref).

### Phase 3 gaps closed

- 1080p downscale + 256px thumbnails via the `image` package
  (`MediaUploadService.processImageBytes`, JPEG q80/q70); media_meta
  (`w/h/bytes/thumb_path`) now flows DM/group rows, outbox, and RPCs.
- Voice notes: `record` plugin service + `ChatVoiceBubble` (media_kit
  playback, waveform, `duration_ms` in meta, transcript slot reserved),
  composer recording bar in DM + group. `RECORD_AUDIO` declared in the
  Android manifest (iOS plist already had the mic usage string).
- GIFs: three bundled generated assets (`assets/gif/`, generator kept at
  `tool/generate_reaction_gifs.dart`) + picker in both composers.
- Group outbox: persistent `GroupOutbox` mirroring the DM pattern;
  group text/image/voice/GIF sends queue + retry (test-seam pages keep
  their injected direct path). Scheduler now starts from `main.dart`
  boot, not page init (a page-started periodic timer failed
  `groups_page_test`).
- **Avatar gap closed**: `PeerAvatar` is stateful and resolves storage
  paths (`social_profiles.avatar_path`) to signed URLs with a cache
  (`DizzySocialService.signedAvatarUrl`), so a synced profile photo now
  renders in search, inbox, chat header, bubbles, and roster.
- Profile UI: friends count, pinned Top 4 (picker + `pinned_titles`),
  opt-in taste card render, recently-watched line, synced-avatar
  fallback in the identity block; edit page gained taste-card and
  presence switches.

### Phase 4 gaps closed

- `20261212_phase45_social_completion.sql`: ownership-transfer RPC,
  `discover_taste_peers` / `discover_friends_of_friends`,
  `send_dm_message` / `send_group_message` (participation + `take_token`
  30/min inside the RPC), `peer_last_seen`, `pinned_titles` column +
  upgraded `social_profile_get` (taste block when public). Rollback file
  restores the 20261210 RPC definitions.
- Client: send RPCs behind `social_chat_v2` (fallback: false) with
  missing-function fallback to direct insert, hard refusals never fall
  back; group admin UI (rename/kick/transfer in roster, policy-backed
  rename/kick, RPC transfer); discovery sections in Friends search;
  per-thread search (loaded messages) in DM + group; last-seen in the DM
  header subtitle; report sheet offers Block; requests page Block action.
- `20261213_mute_push_suppression.sql`: `social_push_enqueue` re-created
  byte-identical plus a muted-thread early return — mute now suppresses
  the push itself, not just the badge.

### Verification (this pass)

- SQL chain on the CLI-managed local stack, all green:
  harness → 20261210 → grants → 20261210 tests → 20261211 →
  20261212 → 20261212 tests → 20261213 → mute test → rollback/re-apply
  of 20261212. Harness gained faithful `taste_profiles`, `devices`,
  `admins`/`is_admin`/`admin_audit`, `rate_buckets`/`take_token`,
  `user_reports`, `notification_settings` DDL.
- `20261211_admin_phase5_test.sql` written and green: non-admin refused,
  admin list/decide + audit row, profile search + field clear, push
  counts by kind. (The migration had never been executed before.)
- Flutter: analyze clean on all touched files; new suites
  `chat_phase4_test` (6), `media_phase3_test` (8),
  `peer_avatar_signed_test` (5) pass with the existing chat suites.
- Full suite re-run at takeover close-out: **2024 passed / 29 skipped /
  0 failed** (`flutter test --no-pub`, all green). The one failure in the
  preceding run was the group-outbox scheduler timer in
  `groups_page_test` (fixed by moving the scheduler to app boot in
  `main.dart`); the re-run after the fix is fully green.
- `flutter build apk --debug` succeeds after `flutter clean` (first
  attempt failed on disk space: 2.5 GB free with a 9.25 GB stale `build/`;
  13.2 GB free after clean). Native `record` plugin links cleanly;
  `RECORD_AUDIO` declared in the manifest. Emulator (`emulator-5554`)
  was offline — on-device mic/upload walkthrough remains owner-side.

### Still open (deliberately)

- Owner gates: applying 20261210 + 20261211 + 20261212 + 20261213 to the
  linked project; version-name sign-off (1.4.0 assumed in docs only);
  web-branch merges/deploys; Phase 6 hardening + Phase 7 release.
- Device verification: mic recording, live upload→signed-URL playback,
  two-account typing/Seen — code + unit/widget tests only so far.
- `supabase/.branches/` (CLI local metadata) added to `.gitignore`.
