# Handoff - updater asset integrity guard

Status: the code fix is committed and pushed. Branch `prism/v2-reskin`,
commit `223a1952`, owner go-ahead given on 2026-12-07. Read section 6 before
touching anything.

This file exists so the next agent does not have to re-derive the diagnosis,
and does not accidentally revert, commit, or clean up work that is not theirs.

---

## 1. What was actually broken

Not the updater logic. A release asset was clobbered by hand.

- CI for v1.3.9 built correct split APKs: arm64 `3041`, armeabi-v7a `2041`,
  x86_64 `5041`, Universal `1041`.
- On 2026-12-04 00:09Z `Dizzy-v3-arm64-v8a.apk` on the GitHub release was
  replaced with a **non-split** build carrying versionCode `1041`.
- Effect on users: arm64 phones (2041 installed) downloaded a `1041` APK.
  Android refused it as a downgrade. Clients older than the new guard show a
  generic "update did not finish"; nothing was corrupted.
- Effect on the website: the picker and the `dl` function were correct. They
  redirect to the same release asset, so arm64 web downloads were broken by the
  same bad file.

## 2. Production state (already changed, before this handoff)

One authorized action: the arm64 asset was restored from the CI artifact.

- Size 64,745,638 bytes
- sha256 `c8c0bf4d858a0f121a73a0e173701ad598b8ba952c8d21daab8c7fb6d2e9c17b`
- All 8 APK assets on the v1.3.9 release are now byte-identical to CI output.

No release edit, no new tag, no push campaign, no remote_config change.

### Confirmed on real hardware after the restore

The owner's own phone (RMX1921, arm64) was stuck on 1.3.8 and failed the update
on 2026-12-06. On 2026-12-07, after the asset restore and with no client change,
the same phone updated to 1.3.9 normally. That is the fix working on a real
device, not just an emulator.

Emulator confirmation, same day: a clean 1.3.7 arm64 install (`3039`) updated to
1.3.9 (`3041`) without error. The AVD process (qemu-system-x86_64) crashed with
`0xc0000005` a second after the install completed - a host crash in the x86 ARM
translation layer, not an app crash, and not related to the updater.

## 3. Code changes in the working tree

Tracked, modified:

| File | Change |
|---|---|
| `android/app/src/main/kotlin/com/sirius6907/dizzyv3/MainActivity.kt` | Native pre-flight: `probeApk`, `checkApk`, `sha256Hex`, `selfCertSha256`, `installedVersionCode`. `installApk` takes `expectedVersion` and returns `INVALID_APK`, `WRONG_PACKAGE`, `SIGNATURE_MISMATCH`, `DOWNGRADE_BLOCKED`, `VERSION_MISMATCH`. |
| `lib/services/updater/app_updater_service.dart` | `pickAndroidAsset` / `_findAndroidAsset`; `_archKeywordsForAbi` now delegates to `androidArchKeywords`. |
| `lib/services/updater/update_stager.dart` | `_probeStagedApk` gate before the state machine reaches `ready`; `reasonForInstallError`. |
| `lib/services/updater/update_state_machine.dart` | New `UpdateFailReason` values and their user copy. |
| `lib/widgets/updater/update_dialog.dart` | Surfaces the new failure reasons. |
| `lib/widgets/updater/release_notes_studio.dart` | Same copy path. |
| `lib/pages/social/profile_hub_sections.dart` | Same copy path. |
| `test/update_pipeline_test.dart` | Guard-mapping tests. |
| `test/updater_asset_selection_test.dart` | Asset-picker contract plus 4 hybrid-ABI regressions. |

New file, committed with the fix, required by it:

- `lib/services/updater/android_abi.dart` - `androidArchKeywords` with
  `_familyFor` / `_keywordsForFamily`.

`android_abi.dart` was untracked for a while and is easy to overlook. If a
build fails on a missing import, that file is the first thing to check.

### Why the ABI change was needed

The emulator reports `ro.product.cpu.abilist = x86_64,arm64-v8a`. The old
arm64-first scan made it download the arm64 split on an x86_64 device. The new
mapping follows `SUPPORTED_ABIS` device order, with one promotion: arm64-v8a
still beats 32-bit armeabi-v7a.

## 4. Verification evidence

- Targeted suites: 49/49 pass (`test/updater_asset_selection_test.dart`,
  `test/update_pipeline_test.dart`).
- `flutter analyze --no-pub`: clean on all touched files.
- Emulator proof that the guard fires (x86_64, 5040 installed, bad 1041 asset
  staged):

  ```
  [UpdateStager] staged APK rejected: DOWNGRADE_BLOCKED version_code_downgrade
  {apkVersionCode: 3041, installedVersionCode: 5040, apkVersionName: 1.3.9}
  ```

- Full suite (`flutter test --no-pub`, 2026-12-07): 1968 passed, 29 skipped,
  0 failed. `All tests passed.`

## 5. Limits of the fix

- The shipped v1.3.9 build does **not** contain the guard or the ABI fix. Users
  on 1.3.9 still get the old silent failure if an asset is bad again. Shipping
  the guard needs a new version and a new release.
- No cross-ABI auto-fallback by design: a rejected APK is deleted, the retry
  re-downloads. Do not add a fallback chain for an impossible state.
- `installAbort`, `downloadFail` and `none` intentionally share one generic
  "did not finish" message. That is not a bug.
- Split versionCode mapping: base +1000 (v7a), +2000 (arm64-v8a), +4000
  (x86_64). `1.3.9+1041` is 2041 / 3041 / 5041.

## 6. Rules that carry over (do not relitigate)

From `RELEASE_CHECKLIST.md` and the coworker briefs:

1. No `git commit`, push, tag, release, or deploy without the owner's explicit
   go-ahead for that action.
2. Do not `git add`, `git stash`, `git checkout --`, `git clean`, or
   `git reset`. Leave other agents' work alone.
3. Not mine, do not touch, delete, move, or add:
   `.shotreview*`, `.probe/`, `scripts/probe/`, `tool/verify/brave_*.dart`,
   `tool/verify/cdp.dart`, `assets/new_screenshots/`, `installer/windows/Output/`,
   `OPENCODE_*.md`, `coworker-dizzy-report.md`, `docs/qa/prompt-*.md`.
4. Do not edit `tool/verify/brave_smoke.dart` (owner-owned).
5. Frozen: `_selectionWindow` = 1200 ms, `min_app_version` = 1.3.7,
   `force_after` = 2026-11-29T00:00:00Z, the media_kit fork pin.
6. Docs and SQL comments are ASCII, English. Code is English.
7. `flutter` is not on PATH. Use `C:\Users\opcha\flutter\bin\flutter.bat`.
8. No secrets in docs, code, commits, or chat. Do not print `.env`,
   `google-services.json`, or the keystore.
9. Do not `adb uninstall` or clear app data without asking.

## 7. 1.3.10 build, verified locally

Built 2026-12-07 with
`flutter build apk --release --split-per-abi --dart-define-from-file=.env`.
Checked with `aapt2 dump badging`:

| File | versionCode | versionName | native-code | bytes |
|---|---|---|---|---|
| `app-armeabi-v7a-release.apk` | `2042` | 1.3.10 | armeabi-v7a | 62,191,334 |
| `app-arm64-v8a-release.apk` | `3042` | 1.3.10 | arm64-v8a | 64,706,878 |
| `app-x86_64-release.apk` | `5042` | 1.3.10 | x86_64 | 68,128,862 |
| `app-release.apk` (universal) | `1042` | 1.3.10 | all four | 221,315,356 |

Both guard layers are present in the arm64 APK, not just in the source tree:

- `classes.dex` contains `DOWNGRADE_BLOCKED`, `SIGNATURE_MISMATCH`,
  `WRONG_PACKAGE`, `INVALID_APK`, `VERSION_MISMATCH`,
  `version_code_downgrade` (the Kotlin pre-flight).
- `lib/arm64-v8a/libapp.so` contains `DOWNGRADE_BLOCKED`,
  `SIGNATURE_MISMATCH`, `WRONG_PACKAGE`, `INVALID_APK` (the Dart gate).

Do not rebuild these to "verify" them; the numbers above are the reference.

## 8. Open owner decisions

- Publish 1.3.10? Builds are verified locally, see section 7. Not tagged, not
  uploaded, site untouched. A tag push is the publish action, and CI rebuilds
  and uploads on tag. Needs an explicit yes.
- Post-publish asset verification in CI: `build.yml` verifies certs and the
  `MIN_VERSION_CODE` floor before upload, but nothing re-checks live release
  assets against CI output after publishing. That gap is how the bad asset went
  unnoticed. Fixing it is a workflow change, not started, needs a go-ahead.
