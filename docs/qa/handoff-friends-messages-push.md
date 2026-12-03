# HANDOFF PROMPT: Friends + Messages bugfix, block policy migration, push notifications

You are taking over an in-progress engineering session on **Dizzy v3**, a Flutter
(Android/Windows/Linux) + Supabase app. A previous session already audited the
code and the live database. Your job is to finish the approved work without
re-doing the audit, without breaking anything, and without taking any action
that needs the owner's separate approval.

Read this whole file before touching code. Then work in phases, in order, and
post a short status after each phase.

---

## 1. Environment and repo state

- Repo: `C:\Users\opcha\Downloads\Dizzy-v3` (Windows, PowerShell, git).
- Branch: `prism/v2-reskin`, HEAD `6b5b1ab7`.
- Flutter/Dart: `C:\Users\opcha\flutter\bin\dart.bat`; `flutter` is available.
- Supabase CLI v2.117 is installed and the project is linked.
- Working tree note: there are **3 staged migration file renames** on top of
  `6b5b1ab7` (the three already-applied migrations `20261202000001`, `...02`,
  `...03`). Leave them exactly as they are. Do not unstage, rename, edit, or
  commit them.
- Repo has a lot of unrelated untracked files. Do not touch, delete, move, or
  add them: `.shotreview*`, `OPENCODE_*.md`, `assets/new_screenshots/`,
  `.probe/`, `scripts/probe/`, `tool/verify/brave_*.dart`,
  `tool/verify/cdp.dart`, `.kilo/worktrees/`, `installer/windows/Output/`.
- Do not edit `tool/verify/brave_smoke.dart` (owner-owned).

## 2. Hard rules (binding, no exceptions)

1. **No git commit, push, tag, release, or deploy.** Not even a "small" one.
   Leave all changes uncommitted in the working tree.
2. **No Supabase schema, policy, permission, or data change without an explicit
   per-action "yes" from the owner** for that exact statement. The owner
   approved the *intent* of the block-policy fix; you still post the exact SQL
   and wait for a yes before running it. That includes inserting a row into
   `supabase_migrations.schema_migrations`.
3. **Never run `supabase db push --include-all`.** For one-off DDL use
   `supabase db query --linked -f <file>`.
4. **Never print, paste, or commit secrets** (service role key, FCM service
   account JSON, anon keys beyond what is already public in the repo).
5. **No release build, no installer, no landing deploy.** Landing deploys only
   via `scripts/deploy_sites.ps1`, never `netlify deploy --prod --dir site`.
6. Do not touch these, they are deliberately frozen: `_selectionWindow`
   (1200 ms), the blocking config (`min_app_version=1.3.7`,
   `force_after=2026-11-29T00:00:00Z`), and the media_kit fork pin.
7. Do not "improve" unrelated code. No reformatting, no renames, no dependency
   bumps, no new packages unless the approved fix strictly needs one (it should
   not).
8. No source-ranking, bandwidth, or failover logic. No reverse-engineering or
   reimplementation of any streaming source. Both are out of scope.
9. Docs and PowerShell scripts you write must be **ASCII-only**.
10. Report **verified vs assumed** separately. Never say a notification was sent
    unless the send response has `sent > 0` and the matching `admin_push_events`
    row is closed.
11. If something is blocked or surprising, **stop and report**. Do not improvise
    a schema change, an RLS bypass, or a polling workaround.

## 3. Verified facts (do not re-derive; you may confirm cheaply)

Live database (confirmed by the previous session):

- `friendships`: 7 rows = 4 pending, 3 accepted, 0 blocked.
  PK is `(requester_id, addressee_id)`. No triggers on this table.
- `dm_threads`: 3 rows, columns are only
  `thread_id, user1_id, user2_id, created_at`. No `updated_at`.
  Not in the `supabase_realtime` publication.
- `dm_messages`: 12 rows, last message `2026-11-17 08:57:23+00`. In the
  publication. No triggers.
- Live policies:
  - `friendships` DELETE: `Users delete their own friendship rows`,
    USING `auth.uid() = requester_id OR auth.uid() = addressee_id`.
  - `friendships` INSERT: `auth.uid() = requester_id AND requester_id <> addressee_id AND status IN ('pending','blocked')`.
  - `friendships` SELECT/UPDATE: either participant.
  - `dm_threads` INSERT/SELECT/UPDATE: participant only. No DELETE policy.
- `remote_config.features` has **no** `dm` key, so
  `RemoteConfigService.featureEnabled('dm')` falls back to `true`. DMs are not
  paused in production.
- `blockUser`, `unblockUser`, `getBlockedUsers` currently have **no UI caller**
  in `lib/`. The feature is dead code in the app, but the RLS hole is live at
  the API level.
- There is **no** friend-request or DM notification path anywhere: no push
  code, no in-app notification, no trigger. The 4 pending requests from
  Nov 6-9 were silent, not failed accepts.

Push infrastructure that already exists (verify before designing on top of it):

- Client: `lib/services/push/push_service.dart` (FCM token registration through
  the `register_device_token` RPC, foreground pushes go to the Notification
  Center, taps route through `lib/services/notification/push_route.dart`, which
  already understands `sender_uid`, `group_id`, `room_code`).
- Edge functions: `supabase/functions/push-send/index.ts` (modes `test`,
  `users`, `broadcast`, `update`; kinds `releases|updates|downloads|social|announcements`;
  `MAX_TOKENS=1000`; refuses real sends when `push_settings.sending_enabled`
  is false; ledger table `admin_push_events`) and
  `supabase/functions/push-brain/index.ts`.
- `dm_threads` is not in the realtime publication, which does not matter for
  server-side push; `dm_messages` and `friendships` are.

## 4. Phase 1 - approved app fixes (implement now)

All five fixes below are approved. Keep each diff minimal and in the style of
the surrounding code. English comments.

### Fix 1 (critical): first message in a new DM thread never appears live

File: `lib/pages/social/direct_message_page.dart`, `_loadHistory()` around
line 85.

Current bug:

```dart
final history = await DizzySocialService.loadThreadMessages(_threadId);
if (!mounted || history.isEmpty) return;   // early return skips _subscribe()
...
_subscribe();
```

On an empty thread (a brand-new friendship) `_subscribe()` is never called, so
the first message - sent or received - is written to the DB but does not appear
until the page is closed and reopened. Same for the "received first message"
case.

Required behaviour:

```dart
Future<void> _loadHistory() async {
  if (_threadId.isEmpty) return;
  final history = await DizzySocialService.loadThreadMessages(_threadId);
  if (!mounted) return;
  if (history.isNotEmpty) {
    setState(() {
      _messages
        ..clear()
        ..addAll(history);
      for (final m in _messages) {
        _remember(m);
      }
    });
  }
  // Subscribe even when the thread is empty: a brand-new conversation must
  // receive its first message live.
  _subscribe();
  DateTime? latest;
  for (final m in history) {
    if (latest == null || m.createdAt.isAfter(latest)) latest = m.createdAt;
  }
  if (latest != null) {
    unawaited(SocialHubService.markRead(_threadId, through: latest));
  }
}
```

`_subscribe()` already guards against double-subscribe (`_channel != null`) and
`_threadId.isEmpty`. Do not change `subscribeToThread`.

### Fix 3: search tab does not react to friendship changes; realtime misses DELETE

File: `lib/pages/social/friends_page.dart`, `_searchTab()` around line 261.

The rows call `DizzyFriendService.getStatus(...)` but nothing rebuilds the tab
when the notifier changes, so a request that the other user accepted still
shows "Sent" until the user re-searches or switches tabs.

Required: wrap the tab content in
`ValueListenableBuilder<List<Friendship>>(valueListenable: DizzyFriendService.friendships, builder: ...)` so the whole tab repaints on any friendship
change. Keep the existing loading / failed / empty branches and the existing
`_userRow` calls intact. Do not change `_requestsTab()` or `_friendsTab()` -
they already listen.

File: `lib/services/social/dizzy_friend_service.dart`, `startRealtime()` around
line 285.

Add a third handler after the insert and update handlers:

```dart
.onPostgresChanges(
  event: PostgresChangeEvent.delete,
  schema: 'public',
  table: 'friendships',
  callback: (_) => _refetchSoon(),
)
```

The callback ignores the payload and refetches, so it is safe even when the
DELETE payload only carries the primary key. Caveat to verify, not to guess:
Realtime DELETE delivery under RLS can depend on replica identity. If events do
not arrive when you test, **report it** and stop there - do not add polling or
change replica identity.

Do not modify `subscribeToFriendshipChanges()`; it is kept for tests.

### Fix 4a: block/unblock semantics (app side)

File: `lib/services/social/dizzy_friend_service.dart`.

Problems:

- `blockUser()` deletes the reverse row unconditionally, so if B blocked A and
  A calls `blockUser(B)`, A can erase B's block.
- `unblockUser()` deletes both directions, so it can erase the other user's
  block.
- `getBlockedUsers()` lists both directions, so it claims blocks the user never
  set.

Required behaviour:

- `blockUser(userId)`:
  - delete my own row first: `.eq('requester_id', uid).eq('addressee_id', userId)`;
  - delete the reverse row **only when it is not a block**:
    `.eq('requester_id', userId).eq('addressee_id', uid).neq('status', 'blocked')`
    (this still clears their pending request / accepted friendship, which is
    the intended reject-on-block semantics);
  - then upsert my `blocked` row exactly as today.
- `unblockUser(userId)`: delete only my own blocked row
  (`.eq('requester_id', uid).eq('addressee_id', userId).eq('status','blocked')`).
  Never touch the reverse row.
- `getBlockedUsers()`: filter `f.requesterId == uid` only (blocks I created),
  not "either participant".

### Fix 5: `dm_threads` upsert rewrites the participant columns

File: `lib/services/social/dizzy_social_service.dart`, `sendDirectMessage()`
around line 390.

Today every send runs an upsert that overwrites `user1_id` / `user2_id` with the
sender's orientation, flipping the pair for whoever wrote first. Harmless but
wrong. Add `ignoreDuplicates: true` to the upsert so an existing thread row is
never touched:

```dart
await CloudClient.db.from('dm_threads').upsert({
  'thread_id': threadId,
  'user1_id': myUid,
  'user2_id': recipientUid,
}, onConflict: 'thread_id', ignoreDuplicates: true);
```

Do not add columns, triggers, or an `updated_at` column.

### Fix 6: duplicate friends / blocked peers

File: `lib/services/social/dizzy_friend_service.dart`, `getFriends()` around
line 232 and `getBlockedUsers()` around line 259.

Legacy data can contain two accepted rows for the same pair (one per direction).
De-duplicate the peer id list, preserving order:

```dart
.map((f) => f.peerId(uid))
.toSet()
.toList();
```

Live data currently has 0 duplicate accepted pairs, so this is defensive only.
If you extract a pure helper to make this testable, keep it small and keep the
public methods' behaviour identical.

### Phase 1 tests

- `test/dizzy_friend_service_test.dart` already has cloud-unavailable guard
  tests. Add pure-logic coverage:
  - `statusFor`: accepted wins over pending; unrelated rows ignored; null when
    no relationship; pending when only pending exists.
  - dedupe helper if you extract one (two rows, same peer -> one id; order
    preserved).
- Do not attempt to mock Supabase for the async paths; the existing suite does
  not.
- If a widget test for `DirectMessagePage` would need a cloud fake, skip it and
  say so in the report.

### Phase 1 verification

Run and paste the actual output (tail is fine, failures in full):

```
flutter analyze lib test
flutter test test/dizzy_friend_service_test.dart test/dizzy_social_service_test.dart
flutter test --exclude-tags=live
```

Do not run `--tags=live` (network-dependent, separate task). Do not run a
release build.

## 5. Phase 2 - block policy migration (STOP for approval first)

Post this exact SQL to the owner and wait for a yes. Do not run it before that,
and do not insert a migration-history row before that.

```sql
-- friendships: an addressee may reject/unfriend, but must never delete a
-- block that the other user created.
drop policy if exists "Users delete their own friendship rows" on public.friendships;
create policy "Users delete their own friendship rows"
  on public.friendships
  for delete
  to authenticated
  using (
    auth.uid() = requester_id
    or (auth.uid() = addressee_id and status <> 'blocked')
  );
```

Notes:

- Verify the live policy text first (`pg_policies`); if it differs from the
  snippet in section 3, stop and report instead of dropping blindly.
- Migration file naming: `supabase/migrations/<14-digit-version>_friendships_delete_policy.sql`.
  Pick a version that does not collide with any existing file or with
  `supabase migration list --linked`; today is 2026-12-03, so something like
  `20261203000001` is fine. Do not rename any existing migration.
- Apply with `supabase db query --linked -f <file>`. The CLI exits 1 even on
  success; judge by the JSON body (`{"rows":[]}`) and a follow-up SELECT.
- Whether to record the version in `supabase_migrations.schema_migrations` is a
  separate yes/no. Ask. Do not write the history row silently.

### Phase 2 verification (inside one transaction, then rollback)

Prove three things without leaving data behind:

1. Addressee CANNOT delete a `blocked` row they did not create.
2. Addressee CAN still delete a `pending` row addressed to them (reject).
3. Requester can still delete their own `blocked` row (unblock).

Template (fixtures are inserted as the postgres role before switching to
`authenticated`; end with `rollback`):

```sql
begin;
-- pick two real uids from auth.users / friendships
-- insert fixture rows directly (bypasses RLS on purpose)
insert into public.friendships (requester_id, addressee_id, status)
values ('<uid_a>','<uid_b>','blocked')
on conflict (requester_id, addressee_id) do update set status='blocked';

set local role authenticated;
set local request.jwt.claims = '{"sub":"<uid_b>","role":"authenticated"}';
-- expect 0
delete from public.friendships
 where requester_id='<uid_a>' and addressee_id='<uid_b>';
reset role;
rollback;
```

Repeat for a `pending` row (expect 1) and for the requester deleting their own
blocked row (expect 1). Report the affected-row counts you actually observed.
If `set local role` / claims behave unexpectedly, stop and report the error
verbatim.

Also re-check afterwards: policy text in `pg_policies`, and that
`select count(*) from public.friendships` is unchanged.

## 6. Phase 3 - push notifications for friend requests and DMs (PLAN ONLY)

This is approved in principle but **not** for implementation. Do not write a
migration, deploy a function, or change the client until the owner approves a
written plan. Deliver a plan, then stop.

What the owner wants:

- A friend request must produce a notification for the addressee.
- A new DM must produce a notification for the recipient.
- Copy: English only, human, includes the **@username** of the sender (never a
  device id or raw uid), short (roughly 6-12 words), no corporate tone.
- Tapping it must land in the right place: friend requests -> Friends/Requests
  tab; DMs -> that conversation.
- No spam: no duplicate push for the same message, no notification for a user's
  own action, no notification while the recipient is already inside that thread
  / has the app foregrounded in that conversation (the client already ignores
  foreground alerts; still confirm it).
- Respect existing per-kind notification prefs and quiet hours where the client
  controls them.

Investigate before proposing (read-only; SQL is fine, no writes):

1. Is `pg_net` enabled? `select extname from pg_extension where extname='pg_net';`
2. Do any existing migrations call an edge function from the DB (grep for
   `net.http_post`, `supabase_functions.http_request`, `vault`)? If a pattern
   already exists, reuse it instead of inventing one.
3. `admin_push_events` columns and how a send is recorded as closed. How does
   the update campaign write its ledger row?
4. `push_settings.sending_enabled` current value.
5. `device_tokens`: columns, how many rows for the two test accounts, which
   platforms.
6. Is any notification preference stored server-side, or only in
   `SharedPreferences` on the device (`lib/services/notification/notification_prefs.dart`)?
   If it is device-only, say so explicitly - it changes the design.
7. What `NotificationKind` values exist and which channel `social` maps to.
8. How `push_route.dart` decides where a tap lands today, and whether
   `sender_uid` alone is enough (it probably is).

Plan must answer, in this order:

- **Trigger shape.** AFTER INSERT on `friendships` where `status='pending'`, and
  AFTER INSERT on `dm_messages`. SECURITY DEFINER, `search_path` pinned, no
  secrets in the function body.
- **Transport.** Prefer the existing `push-send` in `mode:"users"` with
  `kind:"social"` and `data.sender_uid/sender_name/avatar`. State exactly how
  the DB authenticates to it without embedding the service-role key (Vault +
  pg_net, or an internal function with a shared secret). If a new edge function
  is needed, say why and what it does.
- **Recipient resolution.** Addressee for requests; the other participant of
  `dm_threads` for messages. Skip when recipient == sender, when a `blocked` row
  exists in either direction, and when the DM recipient is the same account.
- **Anti-spam.** Concrete rule and where it is enforced (e.g. one push per
  thread per N minutes, or only when the thread has no newer unread message).
  No full queue, no ranking, no retry engine.
- **Copy.** 3-4 concrete patterns with the username variable, plus the exact
  title and body lengths. No emoji unless the owner asks.
- **Failure handling.** Push failure must never block the friend request or the
  message write. State the ordering.
- **Rollout.** Trigger + function deploy steps, feature flag (use the existing
  `remote_config.features` map with a new key), and how to turn it off fast.
- **Exact cost of approval.** List every DB object created/changed, every
  function deployed, and every client file touched.
- **Verification plan.** Two real accounts, `sent > 0`, closed ledger row,
  backgrounded app, tap routing, block case, self case, cooldown case.

Do not claim push works until a real send returns `sent > 0` and the ledger row
is closed.

## 7. How to report

After each phase, post:

- **Done** - what changed, file + line, one-line rationale per change.
- **Verified** - command, key output lines, and the number you observed.
- **Assumed** - anything not directly proven.
- **Blocked / needs approval** - the exact question or SQL, nothing vague.
- **Not touched** - anything you deliberately left alone.

Keep the owner's time: no walls of logs, but never hide a failure. If a test
fails for a reason unrelated to this work, say so and show the failing name.

## 8. Stop conditions

Stop and ask, do not guess, if:

- you need any schema change beyond the single DELETE policy above;
- you need to deploy or invoke an edge function for a real send;
- a DELETE realtime event does not arrive, or RLS behaves differently from the
  policy text;
- a test fails in a way you cannot attribute precisely;
- anything requires a secret to be read, printed, or stored;
- you are tempted to touch a frozen setting or an unrelated file.

## 9. Out of scope

- Push for group chat, watch parties, releases, or updates.
- Any change to the DM UI beyond the fixes above.
- Any migration-history cleanup for older drift.
- Release build, installer, landing deploy, tag, commit, push.
- Source ranking, provider failover, scraper changes.
