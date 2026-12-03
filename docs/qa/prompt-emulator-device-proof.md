# Coworker prompt - Android emulator device proof for friends + DM push

Copy everything below into the coworker session. It is written as a standalone
brief.

---

## Mission

Prove, on Android emulators, that the Phase 3 social push work actually lands
on a phone: a friend request opens the Requests tab, a DM opens the right
conversation, taps work in background / foreground / cold-start, and the
server-side ledger shows a real send. Then write one honest evidence report.

This is a **verification job**, not a feature job. The code is already written
and unit-tested. Your value is refusing to claim "works" without device proof.

## Non-negotiable rules

1. No `git commit`, `git push`, `git tag`, no release build upload, no
   `supabase functions deploy`, no `supabase db push --include-all`.
2. Do not change the `social_push` flag. If it is off, the end-to-end tests are
   BLOCKED; report that and stop. The owner flips it, not you.
3. Never print, copy, or commit secrets: `.env`, `google-services.json`,
   service keys, FCM tokens, `supabase/.temp`, `android/app/dizzy.keystore`.
   Read-only SQL below must never select the `device_tokens.token` column.
4. Do not edit `tool/verify/brave_smoke.dart`, the 3 staged renames, or
   unrelated untracked files. Evidence files go to
   `%TEMP%\dizzy-push-evidence`, not into the repo.
5. Frozen values, do not touch: `_selectionWindow` = 1200 ms,
   `min_app_version` = 1.3.7, `force_after` = 2026-11-29T00:00:00Z,
   the media_kit fork pin.
6. Do not "fix" server code during the proof run. A server change needs a
   redeploy, which invalidates the proof. If you find a server bug, stop and
   report file:line plus evidence.
7. A client fix is allowed only if it blocks the proof (for example a crash on
   tap). Rebuild, reinstall, re-run the failing test, and record the second
   attempt in the report.

## Definition of done (hard gates)

You may write "working" only when all of these are true:

- `admin_push_events` has a fresh row for the tested push with `sent > 0`,
  `failed = 0`, empty `error`, and the row is closed (it was inserted with
  `sent = 0` first, then updated - check the final values, not the insert).
- `social_push_guard` shows the expected guard row for that kind.
- The emulator shows the banner and the tap lands on the expected screen,
  proven by a screenshot.
- The test was run with the app in the state named in the matrix (background,
  foreground, or force-stopped).

If any gate is missing, the result is "not verified", not "works on my
machine".

## Ground truth (2026-12-03)

- Repo: `C:\Users\opcha\Downloads\Dizzy-v3`, branch `prism/v2-reskin`,
  HEAD `6b5b1ab7`. The Phase 3 client fixes are **uncommitted working-tree
  edits**. Do not commit them.
- Build version: `1.3.8+1040` (`pubspec.yaml`).
- Supabase project ref: `tiasihuropxrbcxmxorj`.
- `push-send` is deployed at v14 with `verify_jwt: false`. Do not redeploy.
- Server `KINDS` already contains `social` and `announcements`. No server edit
  is needed for this proof.
- Owner account: `3c801c8b-b94f-46f5-a001-8eeb2b220bdd` (`@ashborn`).
- Test account B: owner-provided. If none exists, create one through the app's
  normal sign-up with a project-owned test mailbox; do not reuse the owner's
  personal credentials. If confirmation mail blocks sign-up, record
  `BLOCKED: no second account` and stop.

## Environment facts (already verified on this machine)

- Flutter: `C:\Users\opcha\flutter\bin\flutter.bat`
- adb: `C:\tools\platform-tools\adb.exe`
- Existing AVD: `dizzy_test` (Google platform)
- Application id: `com.sirius6907.dizzyv3`
- `.env` and `android/app/google-services.json` exist. Never print them.
- Known-good build command:
  `flutter build apk --debug --target-platform android-x64 --dart-define-from-file=.env`
- Known install command:
  `adb -s emulator-5554 install -r build\app\outputs\flutter-apk\app-debug.apk`

## Preflight - run in order, stop at the first hard failure

1. `git status --short` - confirm you are on `prism/v2-reskin` and that the
   Phase 3 files are modified but not staged/committed.
2. `C:\Users\opcha\flutter\bin\flutter.bat analyze lib test` - must say
   "No issues found".
3. Read flag state (read-only SQL):
   `select key, value from public.remote_config where key = 'features';`
   `social_push` must be `true`. If absent or `false`:
   **stop, report `BLOCKED: social_push flag is off`, do not flip it.**
4. `select sending_enabled from public.push_settings;` must be `true`.
5. Confirm each account has at least one enabled Android token:
   `select user_id, enabled, app_version, last_nudged_at from public.device_tokens where user_id in ('<UID_A>', '<UID_B>');`
   Never select `token`.
6. Confirm emulator has Google Play services:
   `adb shell pm list packages | Select-String "com.google.android.gms"`
   If empty, this AVD cannot receive FCM. Create a Google Play image AVD and
   use that. AOSP images will fail this whole task.
7. Record emulator API level, model, and timezone in the report.

SQL helper for the whole job (CLI exits 1 even on success - judge by the JSON):

```powershell
@'
select id, event, mode, kind, target, tokens, sent, failed, error, created_at
from public.admin_push_events
order by created_at desc
limit 10;
'@ | Set-Content -Encoding ascii $env:TEMP\q.sql
supabase db query --linked -f "$env:TEMP\q.sql" 2>&1 | Out-String
```

## Setup

### 1. Build once, install on both emulators

```powershell
C:\Users\opcha\flutter\bin\flutter.bat build apk --debug --target-platform android-x64 --dart-define-from-file=.env
```

### 2. Two emulators (preferred: two AVDs)

```powershell
C:\Users\opcha\flutter\bin\flutter.bat emulators --launch dizzy_test
C:\Users\opcha\flutter\bin\flutter.bat emulators --create --name dizzy_test_2
C:\Users\opcha\flutter\bin\flutter.bat emulators --launch dizzy_test_2
C:\tools\platform-tools\adb.exe devices
```

If the second AVD cannot be created, run a read-only clone of the same AVD:

```powershell
C:\Users\opcha\AppData\Local\Android\Sdk\emulator\emulator.exe -avd dizzy_test -read-only -port 5556
```

Two emulators need roughly 4 GB of free RAM. If the host struggles, use one
emulator plus one physical phone and say so in the report.

### 3. Per-emulator hygiene

```powershell
C:\tools\platform-tools\adb.exe -s emulator-5554 shell svc power stayon true
C:\tools\platform-tools\adb.exe -s emulator-5554 shell dumpsys deviceidle whitelist +com.sirius6907.dizzyv3
C:\tools\platform-tools\adb.exe -s emulator-5554 shell pm grant com.sirius6907.dizzyv3 android.permission.POST_NOTIFICATIONS
C:\tools\platform-tools\adb.exe -s emulator-5554 install -r build\app\outputs\flutter-apk\app-debug.apk
```

Repeat with `emulator-5556` for account B. Sign in as A on one, B on the
other. Do not run both sessions as the same account.

### 4. Evidence folder

```powershell
New-Item -ItemType Directory -Force $env:TEMP\dizzy-push-evidence | Out-Null
```

Screenshot helper (binary-safe, do not use shell redirection):

```powershell
C:\tools\platform-tools\adb.exe -s emulator-5554 shell screencap -p /sdcard/s.png
C:\tools\platform-tools\adb.exe -s emulator-5554 pull /sdcard/s.png "$env:TEMP\dizzy-push-evidence\T1_banner.png"
```

## Test matrix

Prepare: A = sender, B = recipient. "Background" means B pressed Home, app
still alive. "Cold" means `adb shell am force-stop com.sirius6907.dizzyv3`.

### T1 - Friend request opens Requests (the regression)

1. Clear logcat on B: `adb -s emulator-5556 logcat -c`.
2. B: Home.
3. A: Friends > Search > `@<B handle>` > Send request.
4. Pass: banner appears on B within ~15 s; tap opens Friends with the
   **Requests** tab selected (not a DM); screenshot.
5. DB: newest `admin_push_events` row is `mode=users`, `kind=social`,
   `sent=1`, `error` empty; one `social_push_guard` row with
   `kind=friend_request`.
6. Fail if the tap opens `DirectMessagePage`. That is the exact bug the
   `routeHint` fix addresses.

### T1b - Friend-request guard

A cannot send a second request to B within 24 h (the row is suppressed by
`social_push_guard`). If the UI allows cancel/re-send, do it once; expect no
second banner and no second ledger row. Screenshot the absence is not useful;
record the DB row count instead.

### T2 - DM opens the right thread

1. B: Home.
2. A: open B's profile/chat, send one message.
3. Pass: banner shows A's handle and the message preview; tap opens
   `DirectMessagePage` for A with the message visible; screenshot.
4. DB: `admin_push_events` `kind=social`, `sent=1`, `error` empty;
   `social_push_guard` row `kind=dm` with the thread id.

### T2b - 15-minute DM cooldown

1. Within 15 minutes of T2, send two more messages from A to B.
2. Pass: no second/third banner, no new ledger rows for that thread.
3. Then send from a different account/thread (or after 15 min) and confirm a
   banner does arrive. This proves the guard is scoped, not global.

### T2c - Active thread suppression

1. B: keep the A conversation open, app foreground.
2. A: send a message.
3. Pass: no banner while B is inside that thread; the message still appears.
4. Leave the thread (still foreground), send again: banner should appear.

### T3 - Cold-start tap (initial message)

1. `adb -s emulator-5556 shell am force-stop com.sirius6907.dizzyv3`
2. A sends a DM.
3. Tap the system notification.
4. Pass: app launches straight into the A conversation (the
   `getInitialMessage` path). Screenshot right after launch.
5. If Android 12+ shows a trampoline warning, record it; the tap must still
   land on the thread.

### T4 - In-app Notification Center row

1. Open the in-app Notification Center on B.
2. Pass: the social row exists with the right title/body; tapping it opens the
   same screen as the banner tap.

### T5 - Quiet hours suppress server-side

1. B: enable quiet hours in notification settings so the current local time is
   inside the window; keep Social enabled.
2. A sends a DM on a fresh thread.
3. Pass: no banner, no ledger row. `social_push_guard` also has no new row.
4. Disable quiet hours afterwards. Confirm normal delivery returns.

### T6 - Social kind switched off

1. B: turn off the Social notification kind.
2. A sends a DM on a fresh thread.
3. Pass: no banner and no ledger row.
4. Re-enable Social; confirm delivery returns.

### T7 - Foreground banner tap

1. B: app foreground, on Home (not in the chat).
2. A sends a DM.
3. Pass: in-app/local banner appears; tapping it opens the thread.

### T8 - Version gate (read-only, only if an old build is available)

If an emulator still has a build below `1.3.7`, an update campaign must skip
it. This is optional for this brief; note it as not run instead of guessing.

## Evidence to collect

For every T-number that ran:

- Screenshot file name and what it proves.
- `admin_push_events` row id, `sent`, `failed`, `error`, timestamp.
- `social_push_guard` row id / kind / created_at.
- Emulator API level and whether Play services were present.
- Logcat excerpt only if something failed (filter `Push|Firebase|FCM`).

One compact SQL bundle at the end (never `token`):

```sql
select id, event, mode, kind, target, tokens, sent, failed, error, created_at
from public.admin_push_events order by created_at desc limit 15;

select kind, recipient_id, entity_id, status, request_id, created_at
from public.social_push_guard order by created_at desc limit 15;

select user_id, enabled, app_version, last_nudged_at
from public.device_tokens where user_id in ('<UID_A>', '<UID_B>');
```

## Triage

- **No banner, no ledger row:** trigger did not fire or flag/quiet/off-kind
  gate blocked it. Check `social_push_guard`, `notification_settings`, then
  the trigger. Do not blame FCM first.
- **Ledger row exists, `sent=0`, `error=no_device_tokens`:** token missing or
  disabled for that account. Re-open the app, confirm re-registration, check
  `device_tokens.enabled`.
- **Ledger row `sent>0`, no banner:** device-side. Notification permission,
  channel disabled, battery/doze, or emulator without Play services.
- **Banner appears, wrong screen:** client routing bug. Capture the payload
  (`adb logcat` or the inbox row) and the screen; report, do not guess.
- **Banner appears twice:** check `notification_settings.off_kinds` and whether
  both the local banner and the system banner fired. Record it as a finding.
- **Supabase CLI exit 1:** normal for `db query`; judge the JSON body.

## Report

Write `docs/qa/result-emulator-device-proof.md` (ASCII) with:

1. Environment: AVDs, API levels, Play services, app version, accounts used
   (uids only, no handles if the owner prefers).
2. Results table: T-number, state (background/foreground/cold), PASS / FAIL /
   NOT RUN, evidence file, ledger row id.
3. Hard-gate statement: for each PASS, quote `sent`, `failed`, `error`.
4. Findings: every deviation, with file:line only if you have proof.
5. Not verified: anything you could not run (old-version gate, physical phone
   behavior, OEM battery killers).
6. Blockers and owner actions.
7. A short Hinglish summary at the top: what worked, what did not, what the
   owner must do next.

Keep it honest. "Not run" is a valid, useful result. Do not pad the report
with claims the evidence does not support.
