import 'package:flutter_test/flutter_test.dart';
import 'package:dizzy/services/updater/app_updater_service.dart';

/// Asset-selection contract for the dual-signing update channels:
/// - normal channel -> release-key installs (v1.1.7+) fetch Dizzy-v3-*.apk
/// - legacy channel -> debug-key installs (v1.1.3/v1.1.4) fetch
///                     Dizzy-v3-legacy-*.apk so the update carries the SAME
///                     key and Android accepts it IN PLACE (no uninstall).
///
/// Legacy names deliberately drop the arch-vendor token (arm64-v8a, armeabi-v7a,
/// x86_64) — see the pre-1.4.0 picker tests at the bottom for why that matters.
void main() {
  final assets = [
    {
      'name': 'Dizzy-v3-arm64-v8a.apk',
      'browser_download_url': 'https://x/Dizzy-v3-arm64-v8a.apk',
      'digest': 'sha256:aaa',
    },
    {
      'name': 'Dizzy-v3-armeabi-v7a.apk',
      'browser_download_url': 'https://x/Dizzy-v3-armeabi-v7a.apk',
      'digest': 'sha256:bbb',
    },
    {
      'name': 'Dizzy-v3-x86_64.apk',
      'browser_download_url': 'https://x/Dizzy-v3-x86_64.apk',
      'digest': 'sha256:ccc',
    },
    {
      'name': 'Dizzy-v3-Universal.apk',
      'browser_download_url': 'https://x/Dizzy-v3-Universal.apk',
      'digest': 'sha256:ddd',
    },
    {
      'name': 'Dizzy-v3-legacy-arm64.apk',
      'browser_download_url': 'https://x/Dizzy-v3-legacy-arm64.apk',
      'digest': 'sha256:eee',
    },
    {
      'name': 'Dizzy-v3-legacy-armeabi.apk',
      'browser_download_url': 'https://x/Dizzy-v3-legacy-armeabi.apk',
      'digest': 'sha256:fff',
    },
    {
      'name': 'Dizzy-v3-legacy-x64.apk',
      'browser_download_url': 'https://x/Dizzy-v3-legacy-x64.apk',
      'digest': 'sha256:111',
    },
    {
      'name': 'Dizzy-v3-legacy-Universal.apk',
      'browser_download_url': 'https://x/Dizzy-v3-legacy-Universal.apk',
      'digest': 'sha256:222',
    },
    {
      'name': 'Dizzy-macOS-arm64.dmg',
      'browser_download_url': 'https://x/Dizzy-macOS-arm64.dmg',
    },
  ];
  const arm64Keywords = ['arm64-v8a', 'arm64_v8a', 'arm64', 'v8a', 'aarch64'];

  group('pickAndroidAsset', () {
    test('normal channel picks the release APK and never a legacy one', () {
      final picked = AppUpdaterService.pickAndroidAsset(
        assets,
        archKeywords: arm64Keywords,
        legacyChannel: false,
      );
      expect(picked?['name'], 'Dizzy-v3-arm64-v8a.apk');
    });

    test('legacy channel picks the legacy-signed APK for the same ABI', () {
      final picked = AppUpdaterService.pickAndroidAsset(
        assets,
        archKeywords: arm64Keywords,
        legacyChannel: true,
      );
      expect(picked?['name'], 'Dizzy-v3-legacy-arm64.apk');
    });

    test('legacy channel matches armeabi installs on their 3rd keyword', () {
      final picked = AppUpdaterService.pickAndroidAsset(
        assets,
        archKeywords: const ['armeabi-v7a', 'armeabi_v7a', 'armeabi', 'v7a'],
        legacyChannel: true,
      );
      expect(picked?['name'], 'Dizzy-v3-legacy-armeabi.apk');
    });

    test('legacy channel falls back to normal assets while none exist', () {
      final withoutLegacy = assets
          .where((a) => !(a['name'] as String).contains('legacy'))
          .toList();
      final picked = AppUpdaterService.pickAndroidAsset(
        withoutLegacy,
        archKeywords: arm64Keywords,
        legacyChannel: true,
      );
      expect(picked?['name'], 'Dizzy-v3-arm64-v8a.apk');
    });

    test('unknown ABI keyword falls back to universal (legacy excluded)', () {
      final picked = AppUpdaterService.pickAndroidAsset(
        assets,
        archKeywords: const ['some-unknown-abi'],
        legacyChannel: false,
      );
      expect(picked?['name'], 'Dizzy-v3-Universal.apk');
    });

    test('unknown ABI keyword prefers standard release over universal', () {
      final withRelease = [
        ...assets,
        {
          'name': 'Dizzy-v3-release.apk',
          'browser_download_url': 'https://x/Dizzy-v3-release.apk',
          'digest': 'sha256:333',
        },
      ];
      final picked = AppUpdaterService.pickAndroidAsset(
        withRelease,
        archKeywords: const ['some-unknown-abi'],
        legacyChannel: false,
      );
      // Universal carries the base versionCode (no abiCode*1000 override) —
      // it must stay the LAST fallback so old installs never downgrade.
      expect(picked?['name'], 'Dizzy-v3-release.apk');
    });

    test('returns null when no APK assets exist', () {
      expect(
        AppUpdaterService.pickAndroidAsset(
          const [],
          archKeywords: arm64Keywords,
          legacyChannel: false,
        ),
        isNull,
      );
    });

    test('legacy channel falls back to universal when only legacy-universal exists', () {
      final legacyOnly = assets
          .where((a) => (a['name'] as String).contains('legacy'))
          .toList();
      final picked = AppUpdaterService.pickAndroidAsset(
        legacyOnly,
        archKeywords: const ['some-unknown-abi'],
        legacyChannel: true,
      );
      expect(picked?['name'], 'Dizzy-v3-legacy-Universal.apk');
    });
  });

  // The reported bug: a phone that is arm64 but was running a 32-bit build
  // has Abi.current() == androidArm, so the updater served the v7a APK.
  group('device ABI mapping (arm64 phone must not get v7a)', () {
    test('arm64 wins even when the list starts with v7a', () {
      expect(
        AppUpdaterService.archKeywordsForAbis(
          ['armeabi-v7a', 'arm64-v8a'],
        ).first,
        'arm64-v8a',
      );
    });

    test('64-bit phone list maps to arm64', () {
      expect(
        AppUpdaterService.archKeywordsForAbis(
          ['arm64-v8a', 'armeabi-v7a', 'armeabi'],
        ),
        contains('arm64-v8a'),
      );
    });

    test('32-bit-only device maps to v7a', () {
      expect(
        AppUpdaterService.archKeywordsForAbis(['armeabi-v7a', 'armeabi']).first,
        'armeabi-v7a',
      );
    });

    test('x86_64 emulator maps to the x64 asset', () {
      expect(
        AppUpdaterService.archKeywordsForAbis(['x86_64', 'x86']).first,
        'x86_64',
      );
    });

    // Regression (v1.3.9 retest): an x86_64 device that ALSO lists arm64-v8a
    // for ARM translation (emulators, some Chromebooks) must get its native
    // build. Hoisting arm64 over the device's preferred ABI downloaded the
    // arm64 split (versionCode 3041) onto an x86_64 install (5040), which
    // Android rejects as INSTALL_FAILED_VERSION_DOWNGRADE.
    test('x86_64 device listing arm64 translation maps to x86_64', () {
      expect(
        AppUpdaterService.archKeywordsForAbis(['x86_64', 'arm64-v8a']).first,
        'x86_64',
      );
    });

    test('x86_64 device picks the x86_64 APK, not the arm64 one', () {
      final picked = AppUpdaterService.pickAndroidAsset(
        assets,
        archKeywords: AppUpdaterService.archKeywordsForAbis(
          const ['x86_64', 'arm64-v8a'],
        ),
        legacyChannel: false,
      );
      expect(picked?['name'], 'Dizzy-v3-x86_64.apk');
    });

    test('x86_64 legacy install still gets the legacy x64 APK', () {
      final picked = AppUpdaterService.pickAndroidAsset(
        assets,
        archKeywords: AppUpdaterService.archKeywordsForAbis(
          const ['x86_64', 'arm64-v8a'],
        ),
        legacyChannel: true,
      );
      expect(picked?['name'], 'Dizzy-v3-legacy-x64.apk');
    });

    test('preferred ABI falls through to other families in device order', () {
      // A release without an x86_64 split must not dead-end on the fat
      // Universal APK when the device also supports arm64.
      final noX64 = assets
          .where((a) => !(a['name'] as String).contains('x86_64'))
          .toList();
      final picked = AppUpdaterService.pickAndroidAsset(
        noX64,
        archKeywords: AppUpdaterService.archKeywordsForAbis(
          const ['x86_64', 'arm64-v8a'],
        ),
        legacyChannel: false,
      );
      expect(picked?['name'], 'Dizzy-v3-arm64-v8a.apk');
    });

    test('unknown/empty list falls back to the VM ABI path', () {
      expect(AppUpdaterService.archKeywordsForAbis(const []), isEmpty);
      expect(AppUpdaterService.archKeywordsForAbis(const ['mips']), isEmpty);
    });

    test('an arm64 phone picks the arm64 APK', () {
      final picked = AppUpdaterService.pickAndroidAsset(
        assets,
        archKeywords: AppUpdaterService.archKeywordsForAbis(
          const ['arm64-v8a', 'armeabi-v7a'],
        ),
        legacyChannel: false,
      );
      expect(picked?['name'], 'Dizzy-v3-arm64-v8a.apk');
    });
  });

  // ─── Pre-1.4.0 apps (v1.1.3–v1.3.0) ship the OLD picker: an unfiltered
  // keyword loop over every .apk asset. Those installs must keep landing on the
  // NORMAL (release-key) APK deterministically — otherwise a release-key phone
  // could be handed a legacy APK and the install would be rejected. Legacy
  // names therefore avoid keyword #1 of every ABI (arm64-v8a, armeabi-v7a,
  // x86_64) so the first matching file is always the normal one, regardless of
  // GitHub asset ordering.
  group('pre-1.4.0 picker determinism (regression guard)', () {
    String? oldPickerUrl(List<dynamic> list, List<String> archKeywords) {
      final apks = list
          .where((a) => ((a['name'] as String?) ?? '').toLowerCase().endsWith('.apk'))
          .toList();
      if (apks.isEmpty) return null;
      for (final keyword in archKeywords) {
        final match = apks
            .where((a) => (a['name'] as String).toLowerCase().contains(keyword))
            .firstOrNull;
        if (match != null) return match['browser_download_url'] as String;
      }
      final universal = apks
          .where((a) => (a['name'] as String).toLowerCase().contains('universal'))
          .firstOrNull;
      return universal?['browser_download_url'] as String?;
    }

    const abiKeywords = {
      'arm64': ['arm64-v8a', 'arm64_v8a', 'arm64', 'v8a', 'aarch64'],
      'armeabi-v7a': ['armeabi-v7a', 'armeabi_v7a', 'armeabi', 'v7a', 'armv7'],
      'x86_64': ['x86_64', 'x86-64', 'x64'],
      'x86': ['x86', 'x86_32', 'ia32'],
      'unknown-defaults-to-arm64': ['arm64-v8a', 'arm64', 'v8a'],
    };

    for (final entry in abiKeywords.entries) {
      test('old app on ${entry.key} never receives a legacy APK', () {
        final url = oldPickerUrl(assets, entry.value);
        expect(url, isNotNull);
        expect(url, isNot(contains('legacy')));
        expect(url, contains('.apk'));
      });
    }

    test('still holds when legacy assets are listed FIRST (order-proof)', () {
      final legacyFirst = [
        for (final a in assets)
          if ((a['name'] as String).contains('legacy')) a,
        for (final a in assets)
          if (!(a['name'] as String).contains('legacy')) a,
      ];
      for (final entry in abiKeywords.entries) {
        final url = oldPickerUrl(legacyFirst, entry.value);
        expect(
          url,
          isNot(contains('legacy')),
          reason: 'legacy-first ordering must not leak legacy APKs to ${entry.key}',
        );
      }
    });
  });
}
