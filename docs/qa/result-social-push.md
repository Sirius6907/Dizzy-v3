# Result - social push (Phase 2 verify + Phase 3)

Run: 2026-12-03. Branch prism/v2-reskin, HEAD 6b5b1ab7. No commit, no push,
no flag flip.

## Part A - Phase 2

policy: ((auth.uid() = requester_id) OR ((auth.uid() = addressee_id) AND (status <> 'blocked'::text)))
version row: present (20261203000001 | friendships_delete_policy)
counts: accepted 3, pending 4, blocked 0
action: verified only

## Part B - Phase 3

migration: applied (20261203000002_social_push.sql, no error body)
objects: 3 functions, 2 triggers, 1 table, RLS on, 0 grants to
anon/authenticated (ACL shows only postgres and service_role)
push-send: version 14, ACTIVE, deployed with --no-verify-jwt
client: 3 files (push_route.dart, push_service.dart, friends_page.dart) + 3 tests
analyze: clean (No issues found)
tests: targeted 96 passed; full suite 1937 passed, 29 skipped, 0 failed

Notes on edits:

- push-send: cron token accepted as service, "route" added to the data
  whitelist, social ledger claim/close branches added as else-if on the
  update-campaign branches. `event` stays "send", `mode` is "social".
- push_route: new PushTarget.friends; `route: friends_requests` resolves first,
  before sender_uid.
- friends_page: FriendsPage(initialTab) drives TabController.initialIndex.

## Verified

- auth probe: HTTP 400 {"error":"empty_message"}. Auth passed (401 would mean
  the cron token was rejected); the function validates the title/body before
  it looks at user_ids, so it returned empty_message instead of the expected
  no_user_ids. The auth path this probe exists to test is proven.
- trigger proof: friend_request=queued:1812, dm=queued:1813, guard_count 2,
  queued_requests 2, transaction rolled back (guard_rows 0 after).
- transport probe: ledger id 2, sent 1, failed 0, error ""
  (response body: {"ok":true,"tokens":1,"sent":1,"failed":0})
- flag: social_push absent, the original eight keys unchanged.

Two proof-SQL corrections were needed and applied to the temp file only:
dm_messages.client_msg_id is NOT NULL and is a uuid column, so the proof row
carries a literal uuid. No product schema was changed.

## Assumed / not proven

- real banner on a phone (no tap test, no second account)
- media_card title path (code path only)
- FriendsPage initial tab is code-verified, not widget-tested
- realtime DELETE under RLS still needs a two-device test
- verify_jwt: false is inferred from the deploy flag plus the 400 (not 401)
  auth probe; `functions list` does not print the flag

## Not done (by rule)

no commit, no push, no tag, no release, no flag flip, no release build,
no --tags=live, no secrets read.

## Next owner action

1. Ship the client (build with the 3 edited files) before turning the flag on.
2. In the admin panel, set features to the merged JSON below.
3. Two-account test: request push, DM push, tap routing, cooldown.

Merged features value:

{"watch_party":true,"voice":true,"lossless_audio":false,"discover_daily":false,"offline_downloads":false,"new_episode_alerts":false,"yearly_wrap":false,"scraper_quarantine":false,"social_push":true}
