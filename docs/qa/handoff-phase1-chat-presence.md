# HANDOFF PROMPT — Complete Dizzy Phase 1 (chat behaviour + presence + peer identity)

> **Superseded 2026-12-07** by `docs/qa/handoff-till-phase5.md`, which
> covers Phases 0–5 seamlessly. This file remains the detailed Phase 1
> implementation inventory that the newer prompt references — read both,
> follow the newer one.

Copy everything in the block below to the next agent. It is self-contained:
the work is ~85% implemented; the remaining 15% is verification, fixes, and
documentation. Do not restart the feature work.

---

You are completing **Phase 1 only** of the Dizzy 100x plan
(`docs/SOCIAL-CHAT-PROFILE-100X-PLAN-2026-12-07.md`, phases P1 + P3, plus one
owner-added requirement below) in `C:\Users\opcha\Downloads\Dizzy-v3`,
branch `prism/v2-reskin`. The implementation is already written in the
working tree. Your job: **verify it, fix what breaks, document the deltas,
and report.** Do not redesign, do not expand scope to P2/P4/P5/P6.

## Hard rules (repo law, do not violate)

1. **No `git commit`, `git push`, `git tag`, no Supabase deploy/migration,
   no Netlify deploy, no release.** Leave everything uncommitted for the
   owner. No `git add -A`, no stash/checkout/clean/reset.
2. Flutter is **not on PATH**. Use `C:\Users\opcha\flutter\bin\flutter.bat`.
3. Do not touch other agents' untracked files: `.probe/`, `.shotreview*`,
   `scripts/probe/`, `tool/verify/brave_*.dart`, `tool/verify/cdp.dart`,
   `assets/new_screenshots/`, `installer/windows/Output/`, `OPENCODE_*.md`,
   `coworker-dizzy-report.md`, `docs/qa/prompt-*.md`.
4. The working tree is intentionally dirty: the modified 100x plan doc
   contains the previous session's expansion plus an audit-corrections pass
   (stale line counts, `fallback: false` flag trap, D13/D15 fixes). Do not
   revert any of it. Two new release docs also exist and are out of scope
   unless Phase 1 verification touches them: `docs/release/v1.3.10-release-checklist.md`,
   `docs/release/v1.3.10-major-release-plan.md`.
5. Every claim in your final report needs evidence: a command + its output
   counts. No "should pass".
6. Owner's extra requirement driving the identity work (verbatim): *"agar
   profile pic set hoga to wo particular user search pe and messaging ke
   time bhi uska name and profile pic dikhna chahiye"* — when a user has a
   profile picture set, their **name and picture must show in user search
   and during messaging**. Final report in simple Hinglish-English.

## Already implemented (verify, don't redo)

### New files

- `lib/services/social/presence_service.dart` — `ChatEphemeralPresence`:
  Realtime Broadcast `typing` + foreground `ping` on one channel per
  conversation (`chat-ephemeral:<threadId>` DM, `chat-ephemeral-group:<id>`
  group). Typing throttled 1 event/2s on send side, 3s self-expiry on
  receive side, ping every 20s. Gated on `HeartbeatService.instance.consent`
  (consent OFF → broadcasts nothing). Notifiers: `peerTyping`,
  `peerLastPing`, `typingUids`. Fail-soft everywhere.
- `lib/widgets/social/peer_avatar.dart` — `PeerAvatar` + `isNetworkAvatarUrl`.
  URL → photo with initial underneath; short preset token (≤2 chars, not
  `default`/`?`) → token as label; else name initial. This guard exists
  because `profiles.avatar` holds monogram keys like `?`, and the real
  photo service (`ProfileAvatarService`) is **device-local, never
  uploaded** — so a peer's actual photo cannot render on another device
  yet (see Remaining item 6).
- `lib/widgets/social/chat_message_list.dart` — pure
  `buildChatRenderItems<T>(chronological, senderIdOf, timeOf)`: day
  separators + run flags (`isFirstInRun`/`isLastInRun`, 5-min same-sender
  runs) + `ChatDaySeparator`, `TypingIndicator` (900ms pulse),
  `formatChatClock`, `formatChatDayLabel`.
- `test/chat_phase1_test.dart` — grouping/day/run logic, formatters,
  avatar-url rules, `PeerAvatar` widget cases (token, initial,
  local-path-never-network), `seedResolvedMatches`. **Written but NOT YET
  RUN.**

### Edited files

- `lib/services/social/dizzy_social_service.dart` — added
  `seedResolvedMatches()`: seeds name/display/avatar caches from search
  results (publishes names notifier last, like `resolveUsernames`).
- `lib/pages/social/direct_message_page.dart` — reversed list +
  `ScrollController`; near-bottom follow logic with "N new messages" pill;
  chronological merge of server messages + outbox entries rendered as
  pending echoes (clock tick; red error + tap-to-retry when
  `DmOutbox.isExhausted`); day separators; peer avatar on last-in-run
  incoming bubbles; time+ticks under last-in-run; entrance animation
  (fade + 8px, `DizzyMotion.instant`, once per key via `_animSeen`);
  long-press sheet (Copy; Retry now / Remove from queue for pending only);
  header = `PeerAvatar` + presence dot (green only when ping fresh ≤45s)
  + display name primary + subtitle (`typing…` / `Active now` / `@handle`
  / `Offline`); typing row above composer; composer `onChanged` →
  `setTyping`; send stops typing + haptic + scroll-to-bottom; tap list
  dismisses keyboard.
- `lib/pages/social/group_chat_page.dart` — same reversed-list + pill +
  day-separator treatment; typing subtitle in header ("Ana is typing…" /
  "Ana and N others typing…") and typing row above composer; bubbles show
  sender name (first-in-run), avatar (last-in-run), clock (last-in-run);
  long-press copy on text bubbles; roster sheet uses `PeerAvatar`.
- `lib/pages/social/social_hub_page.dart` — inbox DM rows use `PeerAvatar`
  (`avatarFor(item.peerUid)`) instead of initial-only container.
- `lib/pages/social/friends_page.dart` — search results now seed the
  resolver cache; `_userRow` takes `title` (display name when present,
  else `@username`) + `avatarUrl`; search Chat button passes the match's
  avatar into the DM page; friends tab subtitle changed from the fake
  `'Online • Ready to sync'` to the real `@handle` (or nothing).

### Verification already done

- `flutter analyze --no-pub` on all 8 touched/new library files:
  **"No issues found!"** (run after all edits above).
- Nothing else has been run. No test file has been executed yet.

## Remaining work, in order

1. **Run the new tests:**
   `& 'C:\Users\opcha\flutter\bin\flutter.bat' test --no-pub test/chat_phase1_test.dart`
   Fix failures in the new code (not by weakening assertions without a
   reason you can state). Watch for: emoji token label length (`🔥` is
   2 UTF-16 units — intentional), static-cache pollution from the seed
   test (unique uid `seed-test-uid-1` was chosen deliberately).
2. **Run the existing relevant suites** (these widget tests pump the exact
   pages changed — expect possible finder/order breakage from the reversed
   lists and `_userRow` signature):
   `test/dizzy_social_service_test.dart`, `test/dizzy_friend_service_test.dart`,
   `test/friends_page_test.dart`, `test/group_chat_page_test.dart`,
   `test/dm_outbox_test.dart`, `test/social_hub_service_test.dart`,
   `test/profile_hub_test.dart`, `test/models/social/friendship_test.dart`.
   Fix test-vs-code mismatches on the code side when the code is right;
   only adjust a test when it pinned the old lying behaviour (e.g. tabs
   asserting `'Online • Ready to sync'` or find-by-`'@name'` title text).
   State each such change in your report.
3. **Re-run analyze** on the 8 files above plus `test/chat_phase1_test.dart`.
   Must be clean.
4. **Runtime self-review of the new code** (read the diffs; fix what you find):
   - DM/group bubble `Row(mainAxisSize.min)` + `Flexible` inside `Align`:
     long-word overflow behaviour; peer spacer width (28) matches avatar
     diameter (radius 14 ×2).
   - `_animatedIn` mutates `_animSeen` during build — confirm no
     setState-during-build issues; confirm initial history load animating
     every row once is acceptable or restrict to recent keys.
   - Presence: first ping at 900ms may fire before channel SUBSCRIBED
     (fail-soft `catchError` removed in favour of try/catch — errors are
     logged, not fatal); confirm `dispose()` removes the channel and nulls
     typing; confirm no notifier use-after-dispose in headers when the
     widget tree rebuilds after `dispose`.
   - Group media bubbles: builder wraps `_animatedIn` once (text branch
     wraps inside, media branch outside) — confirm no double animation.
   - DM media cards: builder wraps `Align` around `_buildMediaCardBubble`
     as before; pending items are never media cards (assert by kind check).
   - Seed cache: `resolvedNames` is the last write (listeners repaint once
     with all three maps) — keep that order.
5. **Append Phase 1 implementation notes to the 100x plan doc**
   (`docs/SOCIAL-CHAT-PROFILE-100X-PLAN-2026-12-07.md`, new short section 13):
   - Peer **last-seen is not readable client-side**: `devices` RLS is
     owner-only (`20260920_social_sync_foundation.sql:89` policy "Users own
     their registered devices"; only admins got a read policy in
     `20261033_admin_realtime.sql`). P3's "Active 12m ago" state therefore
     needs a security-definer presence RPC in the P2 migration — Phase 1
     ships foreground-only truth (typing / Active now / handle / Offline).
   - **Report** action deferred to P6: no client report path exists in
     `lib/` today (`ban_reports_appeals` table exists server-side only).
   - **Mute** deferred to P2 (`muted_until` server state); Phase 1 sheet
     deliberately omits it rather than fake a device-local toggle.
   - **Profile photos are device-local** (`ProfileAvatarService`: "stored
     on this device, never uploaded"). Phase 1 shows the resolver avatar
     (URL photo if one exists, preset token, or initial) in search,
     inbox, chat header, bubbles, and roster. Showing a peer's real photo
     to other devices requires upload (Storage + `social_profiles`,
     100x P5/§5.6) — say this plainly to the owner.
6. **(Optional, if time)** full suite:
   `flutter test --no-pub` (baseline at the 1.3.10 guard commit was 1,968
   passed / 29 skipped / 0 failed). Report the delta honestly.
7. **Final report** (Hinglish-English, simple words): what Phase 1 now
   does user-visibly (scroll/pill, pending ticks, typing, presence header,
   name+avatar in search/inbox/chat/roster), test counts before/after with
   evidence, every test file you had to touch and why, the three deferred
   items above in one line each, and the exact `git status`/`git diff --stat`
   for the Phase 1 files. End with: nothing committed, ready for owner's
   review.

## Acceptance criteria

- [ ] `test/chat_phase1_test.dart` passes.
- [ ] All suites in Remaining-2 pass (or each failure is explained and the
      fix is in code, not in a weakened assertion).
- [ ] Analyze clean on all touched files + new test.
- [ ] 100x plan doc has the §13 Phase 1 notes.
- [ ] No commit/push/tag/deploy/migration performed.
- [ ] Report states plainly: photos still don't sync between devices
      (Phase 5), last-seen needs the P2 RPC, report/mute are P6/P2.
