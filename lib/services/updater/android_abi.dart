/// Device-ABI -> release-asset keyword mapping for the Android updater.
///
/// `Abi.current()` describes the ABI the Dart VM is running on, not the
/// phone. An install that runs 32-bit (older v7a builds, 32-bit ROMs) reports
/// `androidArm` even on arm64 hardware, which is how an arm64 phone was served
/// `Dizzy-v3-armeabi-v7a.apk`. Android's `Build.SUPPORTED_ABIS` is the device
/// truth: best ABI first, arm64 before armeabi on 64-bit hardware.
library;

/// Keywords per ABI family, most-specific first. `pickAndroidAsset` tries them
/// in order against the lowercased asset name.
const List<String> _arm64Keywords = [
  'arm64-v8a',
  'arm64_v8a',
  'arm64',
  'v8a',
  'aarch64',
];
const List<String> _v7aKeywords = [
  'armeabi-v7a',
  'armeabi_v7a',
  'armeabi',
  'v7a',
  'armv7',
  'arm-v7a',
];
const List<String> _x64Keywords = ['x86_64', 'x86-64', 'x64'];
const List<String> _x86Keywords = ['x86', 'x86_32', 'ia32'];

/// Maps one `Build.SUPPORTED_ABIS` entry to a family key, or null.
String? _familyFor(String abi) {
  final a = abi.toLowerCase().trim();
  if (a.isEmpty) return null;
  if (a.contains('arm64') || a == 'aarch64') return 'arm64';
  if (a.contains('armeabi') || a == 'arm' || a.startsWith('armv7')) return 'v7a';
  if (a.startsWith('x86_64') || a == 'x64' || a == 'amd64') return 'x86_64';
  if (a.startsWith('x86') || a == 'ia32') return 'x86';
  return null;
}

List<String> _keywordsForFamily(String family) {
  switch (family) {
    case 'arm64':
      return _arm64Keywords;
    case 'v7a':
      return _v7aKeywords;
    case 'x86_64':
      return _x64Keywords;
    case 'x86':
      return _x86Keywords;
  }
  return const [];
}

/// Ordered keyword list for the device's `SUPPORTED_ABIS` (best first).
///
/// The device's own preference decides which native build it gets: on an
/// x86_64 host that also lists `arm64-v8a` for ARM translation (emulators and
/// some Chromebooks), the native `x86_64` build must win. Picking the
/// translated arm64 build there installs a foreign-arch APK whose split
/// versionCode is also *lower* than the native one, which Android then rejects
/// as `INSTALL_FAILED_VERSION_DOWNGRADE`.
///
/// The one deliberate override is ARM 32-bit: a 64-bit ARM device must never
/// be handed the v7a build, whatever order the list arrived in, so `arm64`
/// keywords are promoted ahead of `v7a` whenever both are present.
///
/// Remaining families follow in device order, so a release that omits the
/// preferred ABI still lands on a closer match than the fat Universal APK.
List<String> androidArchKeywords(List<String> abis) {
  final families = <String>[];
  for (final abi in abis) {
    final family = _familyFor(abi);
    if (family != null && !families.contains(family)) families.add(family);
  }
  if (families.isEmpty) return const [];

  if (families.first == 'v7a' && families.contains('arm64')) {
    families
      ..remove('arm64')
      ..insert(0, 'arm64');
  }

  return [
    for (final family in families) ..._keywordsForFamily(family),
  ];
}
