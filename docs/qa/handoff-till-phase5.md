# HANDOFF PROMPT — Complete Dizzy till Phase 5 (seamless, phase-gated)

Supersedes `docs/qa/handoff-phase1-chat-presence.md` (that prompt covered
Phase 1 only; its implementation-status section is folded into Phase 1
below). Copy the block below to the next agent. It is self-contained.

---

You are completing **Phases 0–5** of the Dizzy major-release plan
(`docs/release/v1.3.10-major-release-plan.md`) in
`C:\Users\opcha\Downloads\Dizzy-v3`, branch `prism/v2-reskin`, working
phase by phase without stopping between them except at the marked owner
gates. Phase 6 (hardening) and Phase 7 (release/tag/publish) are **not**
in this mission — stop after Phase 5 with a complete evidence report.

Source documents, in reading order:
1. `docs/release/v1.3.10-major-release-plan.md` — the plan you are executing.
2. `docs/SOCIAL-CHAT-PROFILE-100X-PLAN-2026-12-07.md` — the contract.
   Sections 4–5 are law; its §11 holds owner decisions; §9.1–9.3 rollout/
   push/instrumentation; §7.1 motion tokens; §8 budgets/a11y/RTL.
3. `docs/qa/handoff-phase1-chat-presence.md` — Phase 1 implementation status.
4. `docs/qa/handoff-updater-asset-guard.md` — updater guard evidence + rules.
5. Music briefs (Phase 0 audit input): `MUSIC_CREATOR_BRIEF.md`,
   `MUSIC_CREATOR_CONTINUATION.md`, `MUSIC_CREATOR_ROUND2.md`,
   `VIBE_ENGINE_BRIEF.md`, `STRESS_BRAND_BATTLE_BRIEF.md`, and the audit
   trail they reference in `docs/audit/2026-11-09-music-creator.md`.

## Hard rules (repo law)

1. **No `git commit/push/tag`, no release, no Netlify deploy** without the
   owner's explicit go-ahead *in that session*. No `git add -A`, stash,
   checkout, clean, or reset. All work stays uncommitted in the tree.
2. **Supabase**: never `supabase db push --include-all`. Applying the
   Phase 2 migration to any linked project is a marked owner gate (see
   Phase 2). Writing the migration file and testing it against a local/
   rolled-back transaction is not.
3. Flutter is **not on PATH**: `C:\Users\opcha\flutter\bin\flutter.bat`.
4. Do not touch other agents' untracked files: `.probe/`, `.shotreview*`,
   `scripts/probe/`, `tool/verify/brave_*.dart`, `tool/verify/cdp.dart`,
   `assets/new_screenshots/`, `installer/windows/Output/`, `OPENCODE_*.md`
   (read-only reference only — they belong to the admin/landing agents;
   coordinate, don't edit their prompts), `coworker-dizzy-report.md`,
   `docs/qa/prompt-*.md`.
5. Exactly two themes (Light/Dark Clay via existing palette tokens). No new
   hard-coded colors/sizes/durations — `lib/design/dizzy_tokens.dart` is
   frozen; map onto `DizzyMotion`/`DizzySpace`/`DizzyRadius`/`DizzyType`.
6. Evidence for every claim: test output counts, analyze output, or an
   emulator screenshot under `artifacts/audit-dsh/` (~540px JPEG). No
   "should work".
7. **Continuity protocol (mandatory)**: after each phase, append to the
   Progress Log at the bottom of this prompt's working copy
   (`docs/qa/phase-progress.md` — create it): phase, date, what landed
   (files), tests run with counts, decisions taken, what remains, next
   phase's first step. If you hit a free-quota error, write the progress
   log *first*, then stop. The next session reads `phase-progress.md`
   before touching code. All handoffs in this repo died mid-task; don't
   be the next one.

## Decisions: what you may decide alone vs must ask the owner

Decide alone (note it in the progress log): implementation structure,
widget decomposition, test design, naming inside existing conventions,
order *within* a phase, and the avatar-sync mechanism in Phase 3 (below)
among the options stated there.

Ask the owner (stop that phase, continue with independent work if any):
- Phase 0: version name (plan recommends **1.4.0**; do not bump `pubspec.yaml`
  until told — version bump mechanically belongs to release), bridge
  release yes/no, and the 100x plan §11 six decisions (presence default,
  message-requests timing, taste card yes/no, 15-min edit window + 30-day
  retention, kids-profile visibility, first rollout ring).
- Phase 2 gate: applying the migration anywhere linked.
- Phase 5 gates: merging web branches to main, any Netlify deploy.
- Any destructive action, any secret handling, any schema change beyond
  100x §5 as amended in Phase 0.

## Phase 0 — Freeze and audit (2–3 days of work, do first)

- [ ] Record owner decisions above in `phase-progress.md`. If the session
      has no owner access, proceed with these defaults and flag them:
      version **1.4.0** (docs only, no bump yet), taste card **in**,
      presence default **on with toggle**, edit window **15 min**,
      retention **30 days**, kids accounts **no social identity** (D14),
      requests **P6 as planned** — all per the 100x plan's stated leans.
- [ ] Music/vibe audit: every item in `MUSIC_CREATOR_ROUND2.md` (album
      completeness gate ≥5 tracks or real API count, up-next as taste
      continuation, mood/mode) and `VIBE_ENGINE_BRIEF.md` (home cards
      "no data", brand rail reliability, India localization) marked
      landed/partial/pending **at HEAD** with file evidence. Only
      partial+pending enter Phase 1. The stress brief's 99.3% bar becomes
      a Phase 6 measurement, not a gate.
- [ ] Web audit: state of `site/admin-v14` and `origin/site/landing-v14`
      (tip, what's missing for Phase 5), and the local landing worktree's
      behind-by-N state. Note: landing branches are owner-merged; you
      prepare, owner merges.
- [ ] **Avatar-sync design decision (feeds Phase 2 + 3)**: today
      `ProfileAvatarService` photos are device-local, never uploaded, and
      `resolve_usernames` returns `profiles.avatar` (a monogram key like
      `?`). The owner requires a set profile pic to be visible in search
      and messaging on other devices. Design: add `avatar_path` to
      `social_profiles` (§5.6 table as written has none — amend it in the
      100x doc with a dated note), a private `avatars` bucket (or reuse
      banner storage), upload-on-change from profile settings, and update
      `resolve_usernames`/`search_users` in the same migration to coalesce
      the synced URL ahead of `profiles.avatar`. Record the choice and
      the fallback order in `phase-progress.md`.
- [ ] Freeze the must-have list per phase in `phase-progress.md`. The 100x
      D12 out-of-scope list (E2EE, calling, stories, web client) stays out
      unless the owner moves an item in, in writing.

## Phase 1 — No-schema wins (mostly implemented; verify + finish)

Status: implemented in the working tree, analyze-clean at the time of
writing, **tests not yet run**. Full implementation inventory is in
`docs/qa/handoff-phase1-chat-presence.md` — read its "Already implemented"
and "Verification already done" sections and treat them as ground truth.

- [ ] Run `test/chat_phase1_test.dart`, then the existing relevant suites
      (`dizzy_social_service`, `dizzy_friend_service`, `friends_page`,
      `group_chat_page`, `dm_outbox`, `social_hub_service`, `profile_hub`,
      `models/social/friendship`). Reversed lists and the `_userRow`
      signature change may break finders; fix code when code is wrong,
      adjust tests only when they pinned old lying behaviour (e.g.
      `'Online • Ready to sync'`, `'@name'`-only titles) — list every
      test change in the progress log.
- [ ] Runtime self-review per that handoff's item 4 (bubble Row/Flexible
      layout, `_animSeen` during build, presence subscribe timing +
      dispose, group media double-wrap check, seed publish order).
- [ ] Music remainders from the Phase 0 audit (each with its brief's
      evidence rule; extend music services, never rewrite
      `music_player_controller.dart`/`music_queue_ops.dart` contracts).
- [ ] Append the implementation notes to the 100x doc (new §13): peer
      last-seen blocked by owner-only `devices` RLS (needs P2 RPC);
      Report deferred to P6 (no client path exists); Mute deferred to P2
      server `muted_until`; photos device-local until Phase 3 sync.
- Gate: analyze clean, new+relevant suites green, progress log updated.

## Phase 2 — Migration + durable truth (100x P2, ~4–5 days)

Write `supabase/migrations/20261210_social_chat_100x.sql` + rollback file
per 100x §5 **as amended in the working-tree doc** (it already contains:
`dm_thread_state`/`group_thread_state`, tombstone-safe body checks for
both message tables, reaction tables, edit/delete trigger rules,
`social_profiles` — plus your Phase 0 `avatar_path` amendment —
`dm_requests`, `dm_block_guard` **and** `dm_request_guard` triggers,
kind-widening, `social_push_guard` kind widening to include `mention`
only). RPCs: `dm_mark_read`, `group_mark_read`, `dm_thread_receipts`,
`social_unread_summary`, `social_profile_get`; updated
`resolve_usernames`/`search_users` (avatar coalesce + kids exclusion per
D14). Confirm real constraint names from the April schema before dropping
anything (the plan flags this for kind checks).

- [ ] RLS/trigger tests as rolled-back transactions: non-participant
      cannot read reactions/receipts/state; edit after 15 min rejected;
      owner tombstones group messages but cannot edit body; blocked pair
      INSERT raises; tombstone with empty body allowed, live empty body
      rejected; `search_users` never returns a kids social profile;
      request-guard creates `pending` only for non-friend pairs and block
      guard fires first (trigger naming order).
- [ ] Client P2 behind `featureEnabled('social_chat_v2', fallback: false)`
      (signature default is `true` — bare calls would be ON; see 100x
      §2.6/D11): server unread via `social_unread_summary`, Seen via
      Broadcast + `dm_thread_receipts`, reactions (double-tap + picker,
      `emoji → count + mine`), replies with denormalized preview, edit
      within 15 min, tombstone rendering, realtime UPDATE/DELETE handling.
      Mute (`muted_until`) suppresses push + badge.
- [ ] Compatibility proven both ways (100x §9.1 matrix): old client on new
      schema still inserts; new client on old schema degrades to `[]`/
      `usernames` fallback without throwing (missing RPC/table cached
      negative for the session, no retry loop).
- **OWNER GATE**: applying the migration to the linked Supabase project.
  Prepare everything, present the file + test evidence + rollback, wait.
  Do not deploy without an explicit yes in-session.

## Phase 3 — Rich media + Profile 2.0 (100x P4+P5, ~9–10 days)

- P4: buckets `dm-media`/`group-media` (private, first-segment
  participant policies, MIME allowlist per §5.5, 25MB cap, 1h signed URLs
  minted on render, path stored in row). Extend `DmOutbox` with
  kind/mediaPath (D10) — pending bubbles from Phase 1 must keep working.
  Groups have **no outbox today** (`DizzyGroupService.sendMessage` is
  direct): design the group equivalent (upload-then-send with a local
  queued bubble or a minimal group outbox) inside existing discipline —
  sleuth `dizzy_group_service.dart` first, decide in progress log.
  Photo downscale 1080p + thumbnail in `media_meta`; GIF = small curated
  set, no new provider key/dependency; voice = hold-to-record, waveform,
  1x/1.5x/2x, slide-up cancel, **transcript slot in `media_meta` from day
  one** (§8). Per-user daily upload quota via `take_token('media_upload')`;
  30-day orphan purge documented.
- P5: `social_profiles` CRUD (owner write policy; peer read only via
  `social_profile_get`), display name/bio(150)/link/banner + **avatar
  upload wired to the Phase 0 sync design** (this is what makes the
  owner's name+pic requirement true across devices — `PeerAvatar` already
  renders URL/token/initial everywhere from Phase 1). Friends + mutual
  counts from `friendships` (never followers), pinned Top 4, taste card
  only if Phase 0 said yes (opt-in publish of `taste_profiles`, off by
  default, verified removable by a second account), activity strip from
  existing events with per-item hide, Message/Share/Block/Report actions
  ≤2 taps, cache-first paint <800ms. Kids rule D14 enforced in RPCs +
  triggers, not UI hiding.
- Gate: analyze + suites green; airplane-mode mid-upload → reconnect
  delivers exactly once (existing `client_msg_id` idempotency).

## Phase 4 — Graph, discovery, scale, safety (100x P6, ~5 days)

- Message requests page (first non-friend DM lands in Requests; the
  Phase 2 request-guard already creates the row — this phase is the UI +
  accept/delete/block actions).
- Discovery: "People with your taste" + "Friends of friends", capped 10,
  reuse `search_users`/`resolve_usernames` — no second ranking path.
  Message search: per-thread, local-first only.
- Group admin finally: rename (owner), kick member (owner), transfer
  ownership, invite link respecting `group_members` role checks
  (`dizzy_group_service.dart` gains these mutations; add RLS tests).
- Pagination everywhere (keyset, 50/page — the DM `limit: 100` becomes
  first page, not the archive; group `loadMessages` likewise).
- Safety: report from any message with reason picker →
  `ban_reports_appeals` (wire the client path Phase 1 deliberately
  omitted); mute from thread header (server `muted_until` from Phase 2);
  block from profile + thread (trigger already live). Abuse throttling:
  `take_token` in DM + group send paths (100x P6 numbers unless Phase 0
  changed them).

## Phase 5 — Web tracks (prepare; owner merges/deploys)

### Status in this tree (2026-12-07, uncommitted)

- **Landing — integrated.** `site/` was read out of `site/landing-v14` with
  `git archive` (no checkout, no branch switch) and copied over this tree:
  20 named screenshots replace `shot-01…11.webp`, `og.jpg`/`gen_og.py`
  replace `og.png`, and `index.html` / `main.js` / `main.css` /
  `releases.json` are the branch's rewritten page. On top of that copy the
  release-notes block now covers the shipped social work (replies,
  reactions, 15-min edit, Seen, tombstones, photo messages) and profile 2.0
  + Requests replace the resolve/sources notes. `node --check` passes on
  `site/assets/js/main.js`. Not deployed (owner gate).
- **Admin — surfaces added in this tree.** `site/admin-v14`'s tip
  (`1948e5ce`) is the merge-base and an ancestor of this branch, so no
  branch content was missing; the Phase 5 gap was the new surfaces.
  `admin-dashboard/` now has, under Moderation: a message-requests queue
  (state filter, Accept/Delete), social-profile moderation (search by
  handle/name/id, clear bio/link/avatar/all, social ban), and social push
  counters by kind; realtime wiring and the tab loader are updated.
  These read through new admin-only RPCs in
  `supabase/migrations/20261211_admin_phase5_social.sql` (+ rollback):
  `admin_dm_requests`, `admin_dm_request_decide`, `admin_social_profiles`,
  `admin_social_profile_clear`, `admin_social_push_counts`. The existing
  reports/appeals ledger is unchanged and already covers
  `user_reports` + `ban_appeals`.
- **Screenshots.** The rail is the branch's 20 named captures (home,
  music, manga/anime, downloads, settings, social, watch party). No new
  chat/profile capture was taken: that needs a signed-in device session
  against the live schema, which this unapplied state cannot provide, so
  `social.webp` is the social-surface shot.
- **Verification.** `flutter analyze --no-pub` on the whole project reports
  only one pre-existing `info` in `tool/verify/brave_smoke.dart` (another
  agent's protected file, not touched). `flutter test --no-pub` on the
  full suite: **2005 passed, 29 skipped, exit 0**, including
  `test/chat_screens_phase2_test.dart` (13 screen-level tests).
  `node --check` passes on both `admin-dashboard/app.js` and
  `site/assets/js/main.js`.
- **Owner gate (one item): applying that migration.** The dashboard signs
  in with the anon key and RLS denies it `dm_requests` /
  `social_profiles` / `social_push_guard`, so the three new cards render an
  inline "function does not exist" hint until the migration is applied to
  the project. The migration was **not** applied here (linked project
  untouched, local `supabase_db_Dizzy-v3` is not running). Merge/deploy is
  likewise owner-only; nothing was committed, merged or deployed.

- Admin (`site/admin-v14` branch work, per its own prompt's rules — own
  branch, staged adds only): surfaces for the new systems — message
  requests queue, reports ledger (`ban_reports_appeals` viewer),
  push-kind counters, social-profile moderation basics. The app agent
  does not merge; hand off branch state in the progress log.
- Landing (`origin/site/landing-v14`): release-notes copy for major
  features (chat seen/reactions/media, profile 2.0, requests), fresh
  screenshots (chat/profile surfaces; ≥20 shots rule in
  `scripts/deploy_sites.ps1` — fetch origin first, the local landing
  worktree is behind), download section already resolves latest via
  `release-latest` so no change needed there beyond copy. Deploy only on
  explicit in-session go-ahead:
  `pwsh scripts/deploy_sites.ps1 -Target landing -Tag <version>`
  (never deploy `prism/v2-reskin:site/` — stale page, Nov 26 incident).
- Gate: branches documented in progress log with exact commits/files;
  nothing merged or deployed without the owner.

## Per-phase gates (every phase, no exceptions)

- [ ] `flutter analyze --no-pub` clean on touched files.
- [ ] Targeted suites for touched areas green; full suite at Phase 2, 4,
      and 5 boundaries (baseline: 1,968 passed / 29 skipped at the guard
      commit; report deltas, never hide a red).
- [ ] `phase-progress.md` updated before moving on.
- [ ] `git diff --stat` reviewed by you for scope creep (only the phase's
      files changed; other agents' untracked work untouched).

## Explicitly NOT in this mission

Phase 6 hardening/eval runs, Phase 7 release (version bump, changelog
release entry, tag, CI watch, `assert_release.ps1`, site deploy for the
release — procedure already written in
`docs/release/v1.3.10-release-checklist.md`), push campaigns, any
`pubspec.yaml` version change, E2EE/calling/stories/web client.

## Final report (at Phase 5 completion)

Simple Hinglish-English, evidence-first: per-phase what landed (files +
test counts), every test you changed and why, every owner-gate you hit
and its state, the deferred list (Phase 6/7 items, post-publish CI asset
verification follow-up from the updater handoff §8), current
`git status --short` + `git diff --stat` scoped to your files, and one
plain paragraph on what a user will see differently after each phase.
Close with: nothing committed/pushed/tagged/deployed by you.
