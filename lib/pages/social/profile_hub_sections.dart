import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:dizzy/design/dizzy_tactile.dart';
import 'package:dizzy/design/dizzy_tokens.dart';
import 'package:dizzy/design/prism_tokens.dart';
import 'package:dizzy/widgets/tactile/dizzy_tactile_button.dart';
import 'package:dizzy/widgets/prism/prism_card.dart';

import 'package:dizzy/services/cloud/announcement_service.dart';
import 'package:dizzy/services/cloud/cloud_client.dart';
import 'package:dizzy/services/cloud/remote_config_service.dart';
import 'package:dizzy/services/device/device_id_service.dart';
import 'package:dizzy/services/social/dizzy_social_service.dart';
import 'package:dizzy/services/social/profile_avatar_service.dart';
import 'package:dizzy/widgets/guide/guide_card.dart';
import 'package:dizzy/widgets/profile/profile_avatar_sheet.dart';
import 'package:dizzy/services/updater/app_updater_service.dart';
import 'package:dizzy/services/updater/update_prefs.dart';
import 'package:dizzy/services/updater/update_state_machine.dart';
import 'package:dizzy/services/notification/notification_inbox.dart';
import 'package:dizzy/services/watchparty/party_voice_service.dart';
import 'package:dizzy/services/updater/update_stager.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../common/notification_center_sheet.dart';
import 'groups_page.dart';
import '../settings/watch_party_page.dart';
import '../settings/about_settings_page.dart';
import '../settings/appearance_settings_page.dart';
import '../settings/download_settings_page.dart';
import '../settings/privacy_settings_page.dart';
import '../settings/updates_settings_page.dart';
import '../../services/theme/app_theme_service.dart';
import '../../widgets/common/notify.dart';

/// Phase B (Profile Hub): sections under the profile header.
///
/// IA (plan §2b): My devices / Updates / Notifications / Privacy /
/// Background / Notices / App shortcuts. Every cloud call fails soft —
/// offline shows empty states, never an error. Admin badge comes from a
/// `admins` self-read (RLS), cached in a static notifier so the header
/// chip and this widget share one query.
class ProfileHubSections extends StatefulWidget {
  const ProfileHubSections({super.key});

  /// Shared admin flag — set once by the first sections load.
  static final ValueNotifier<bool> isAdmin = ValueNotifier<bool>(false);

  @override
  State<ProfileHubSections> createState() => _ProfileHubSectionsState();
}

class _ProfileHubSectionsState extends State<ProfileHubSections> {
  List<Map<String, dynamic>> _devices = [];
  bool _devicesLoaded = false;

  // Local prefs (Easy English toggles — Phase J/K wire real behavior).
  bool _notifDm = true;
  bool _notifFriend = true;
  bool _notifRoom = true;
  bool _bgAudio = true;
  bool _bgDownload = true;
  bool _bgVoice = true;

  static const _kNotifDm = 'hub_notif_dm_v1';
  static const _kNotifFriend = 'hub_notif_friend_v1';
  static const _kNotifRoom = 'hub_notif_room_v1';
  static const _kBgAudio = 'hub_bg_audio_v1';
  static const _kBgDownload = 'hub_bg_download_v1';
  static const _kBgVoice = 'hub_bg_voice_v1';

  @override
  void initState() {
    super.initState();
    _loadAdmin();
    _loadDevices();
    _loadPrefs();
  }

  Future<void> _loadAdmin() async {
    if (!CloudClient.isReady) return;
    final uid = CloudClient.db.auth.currentUser?.id;
    if (uid == null) return;
    try {
      final rows = await CloudClient.db
          .from('admins')
          .select('user_id')
          .eq('user_id', uid)
          .limit(1);
      ProfileHubSections.isAdmin.value = (rows as List).isNotEmpty;
    } catch (_) {
      // Fail-soft: no badge, never an error.
    }
  }

  Future<void> _loadDevices() async {
    if (!CloudClient.isReady) {
      if (mounted) setState(() => _devicesLoaded = true);
      return;
    }
    final uid = CloudClient.db.auth.currentUser?.id;
    if (uid == null) {
      if (mounted) setState(() => _devicesLoaded = true);
      return;
    }
    try {
      final rows = await CloudClient.db
          .from('devices')
          .select(
            'device_id,device_code,platform,app_version,last_seen_at,revoked_at',
          )
          .eq('user_id', uid)
          .order('last_seen_at', ascending: false)
          .limit(20);
      if (!mounted) return;
      setState(() {
        _devices = rows
            .map((r) => Map<String, dynamic>.from(r as Map))
            .toList();
        _devicesLoaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _devicesLoaded = true);
    }
  }

  Future<void> _loadPrefs() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (!mounted) return;
      setState(() {
        _notifDm = p.getBool(_kNotifDm) ?? true;
        _notifFriend = p.getBool(_kNotifFriend) ?? true;
        _notifRoom = p.getBool(_kNotifRoom) ?? true;
        _bgAudio = p.getBool(_kBgAudio) ?? true;
        _bgDownload = p.getBool(_kBgDownload) ?? true;
        _bgVoice = p.getBool(_kBgVoice) ?? true;
      });
    } catch (_) {}
  }

  Future<void> _setPref(String key, bool v, void Function(bool) apply) async {
    apply(v);
    setState(() {});
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(key, v);
    } catch (_) {}
  }

  // ── Devices ─────────────────────────────────────────────────────

  String get _myCode => DeviceIdService.deviceCode.value ?? '';

  bool _isThisDevice(Map<String, dynamic> d) =>
      (d['device_code'] ?? '').toString().trim() == _myCode;

  void _showDevicesSheet() {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    showModalBottomSheet(
      context: context,
      backgroundColor: panel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: const EdgeInsets.all(DizzySpace.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'My devices',
                style: TextStyle(
                  color: ink,
                  fontSize: DizzyType.title,
                  fontWeight: DizzyType.wBold,
                ),
              ),
              const SizedBox(height: DizzySpace.xs),
              Text(
                'Every phone or PC signed in to your account. Remove one and it must be linked again to continue.',
                style: TextStyle(color: inkSoft, fontSize: 13),
              ),
              const SizedBox(height: DizzySpace.md),
              if (!_devicesLoaded)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: DizzySpace.lg),
                  child: Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: DizzyGlow.beam,
                    ),
                  ),
                )
              else if (_devices.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: DizzySpace.lg),
                  child: Center(
                    child: Text(
                      'No devices yet — open Dizzy on another phone to see it here.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: inkSoft, fontSize: 13),
                    ),
                  ),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: _devices.length,
                    itemBuilder: (_, i) {
                      final d = _devices[i];
                      final mine = _isThisDevice(d);
                      final revoked = d['revoked_at'] != null;
                      final seen = DateTime.tryParse(
                        d['last_seen_at']?.toString() ?? '',
                      );
                      return PrismCard(
                        margin: const EdgeInsets.only(bottom: DizzySpace.sm),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              (d['platform'] ?? '').toString() == 'android'
                                  ? Icons.phone_android_rounded
                                  : Icons.computer_rounded,
                              color: inkSoft,
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Text(
                                        DeviceIdService.displayCode(
                                          (d['device_code'] ?? '').toString(),
                                        ),
                                        style: TextStyle(
                                          color: ink,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      if (mine)
                                        _chip(
                                          'This device',
                                          isLight
                                              ? PrismAccent.successTextLight
                                              : DizzyGlow.beam,
                                        ),
                                      if (revoked)
                                        _chip(
                                          'Removed',
                                          isLight
                                              ? PrismAccent.text(true)
                                              : DizzyGlow.red,
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${d['app_version'] ?? 'unknown'}'
                                    '${seen != null ? ' · last seen ${_ago(seen)}' : ''}',
                                    style: TextStyle(
                                      color: inkSoft,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (!mine && !revoked)
                              DizzyTactileButton(
                                height: 30,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                onTap: () async {
                                  final ok = await DizzyDialogs.confirm(
                                    ctx,
                                    title: 'Remove this device?',
                                    line:
                                        'It will be signed out. To use Dizzy there again, link it with a code.',
                                    confirmLabel: 'Remove',
                                    danger: true,
                                  );
                                  if (!ok || ctx.mounted != true) return;
                                  try {
                                    await CloudClient.db
                                        .from('devices')
                                        .update({
                                          'revoked_at': DateTime.now()
                                              .toIso8601String(),
                                        })
                                        .eq('device_id', d['device_id']);
                                    if (!ctx.mounted) return;
                                    DizzyNotify.show(
                                      ctx,
                                      'Device removed.',
                                      tone: NotifyTone.success,
                                    );
                                    await _loadDevices();
                                    if (mounted) setState(() {});
                                  } catch (_) {
                                    if (!ctx.mounted) return;
                                    DizzyNotify.show(
                                      ctx,
                                      "Couldn't remove that device — check net.",
                                      tone: NotifyTone.warn,
                                    );
                                  }
                                },
                                child: Text(
                                  'Remove',
                                  style: TextStyle(
                                    color: isLight
                                        ? PrismAccent.text(true)
                                        : DizzyGlow.red,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  static Widget _chip(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(6),
      color: color.withValues(alpha: 0.15),
      border: Border.fromBorderSide(BorderSide(color: color, width: 0.5)),
    ),
    child: Text(
      text,
      style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold),
    ),
  );

  static String _ago(DateTime t) {
    final diff = DateTime.now().difference(t);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  // ── Sheets: Notifications / Background ──────────────────────────

  void _showToggleSheet({
    required String title,
    required String line,
    required List<
      ({String label, String hint, bool value, void Function(bool) set})
    >
    toggles,
  }) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    showModalBottomSheet(
      context: context,
      backgroundColor: panel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: const EdgeInsets.all(DizzySpace.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: ink,
                  fontSize: DizzyType.title,
                  fontWeight: DizzyType.wBold,
                ),
              ),
              const SizedBox(height: DizzySpace.xs),
              Text(line, style: TextStyle(color: inkSoft, fontSize: 13)),
              const SizedBox(height: DizzySpace.sm),
              for (final t in toggles)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    t.label,
                    style: TextStyle(color: ink, fontSize: 14),
                  ),
                  subtitle: Text(
                    t.hint,
                    style: TextStyle(color: inkSoft, fontSize: 11),
                  ),
                  value: t.value,
                  activeThumbColor: DizzyGlow.beam,
                  onChanged: (v) {
                    t.set(v);
                    setSheet(() {});
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Builders ────────────────────────────────────────────────────

  Widget _sectionCard({
    required IconData icon,
    required String title,
    String? subtitle,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final inkFaint = isLight ? PrismLight.inkFaint : Colors.white38;
    return PrismCard(
      margin: const EdgeInsets.only(bottom: DizzySpace.sm),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      onTap: onTap,
      child: Row(
        children: [
          Icon(icon, color: DizzyGlow.beam, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: ink,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(color: inkSoft, fontSize: 11.5),
                  ),
                ],
              ],
            ),
          ),
          trailing ??
              Icon(Icons.chevron_right_rounded, color: inkFaint, size: 20),
        ],
      ),
    );
  }

  Widget _groupLabel(String text) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    return Padding(
      padding: const EdgeInsets.only(top: DizzySpace.sm, bottom: DizzySpace.xs),
      child: Text(
        text,
        style: TextStyle(
          color: isLight ? PrismLight.inkSoft : Colors.white60,
          fontSize: 11,
          fontWeight: FontWeight.bold,
          letterSpacing: 1.1,
        ),
      ),
    );
  }

  // ── Phase I2/I3: staged-update row + What's new ──────────────────────────

  static String _easyFailReason(UpdateFailReason r) {
    switch (r) {
      case UpdateFailReason.checksumFail:
        return 'The file came out damaged — tap to download it again.';
      case UpdateFailReason.installAbort:
        return 'The install was cancelled.';
      case UpdateFailReason.installPermission:
        return 'Allow "Install unknown apps" for Dizzy, then tap Try again.';
      case UpdateFailReason.downgradeBlocked:
        return 'This update would install an older build than the one you '
            'have, so Android blocked it. The release is being fixed — '
            'try again later.';
      case UpdateFailReason.incompatibleApk:
        return 'The downloaded file does not match this app, so it was not '
            'installed. Try again in a few minutes.';
      case UpdateFailReason.wifiBlocked:
        return 'Waiting for Wi-Fi (you turned on Wi-Fi-only downloads).';
      case UpdateFailReason.downloadFail:
      case UpdateFailReason.none:
        return 'The download stopped. Check your connection and try again.';
    }
  }

  Future<void> _installStaged() async {
    try {
      final f = await UpdateStager.fileFor(UpdateStateMachine.targetVersion);
      await UpdateStager.installApk(f.path);
    } catch (e) {
      debugPrint('[Hub] staged install failed: $e');
    }
  }

  Future<void> _retryStage() async {
    try {
      final info = await AppUpdaterService().checkForUpdates(
        ignoreDismissed: true,
      );
      if (info == null) return;
      await UpdateStager.stage(
        info.downloadUrl,
        info.latestVersion,
        expectedSha256: info.sha256,
        requireWifi: await UpdatePrefs.wifiOnly,
      );
    } catch (e) {
      debugPrint('[Hub] staged retry failed: $e');
    }
  }

  Widget _pill(
    String label, {
    required VoidCallback onTap,
    bool primary = true,
  }) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final accentText = isLight ? PrismAccent.starTextLight : DizzyGlow.gold;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: DizzySpace.md,
          vertical: 6,
        ),
        decoration: BoxDecoration(
          color: primary ? DizzyGlow.volt : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          border: primary ? null : Border.all(color: accentText),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: primary ? DizzyVoid.voidA : accentText,
          ),
        ),
      ),
    );
  }

  /// Live row for the staged-update state machine (plan §2d).
  Widget _updateStatusRow(BuildContext context) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    return ListenableBuilder(
      listenable: Listenable.merge([
        UpdateStateMachine.state,
        UpdateStateMachine.progress,
      ]),
      builder: (context, _) {
        final s = UpdateStateMachine.state.value;
        if (s == UpdateRunState.idle || s == UpdateRunState.done) {
          return const SizedBox.shrink();
        }

        final progress = UpdateStateMachine.progress.value;
        var title = '';
        var sub = '';
        var actions = <Widget>[];
        var accent = DizzyGlow.volt;

        switch (s) {
          case UpdateRunState.downloading:
            title = 'Downloading update…';
            sub =
                '${(progress * 100).round()}% · keeps going in the background';
            accent = DizzyGlow.beam;
            break;
          case UpdateRunState.ready:
            title = 'Update ready to install';
            sub = 'v${UpdateStateMachine.targetVersion} downloaded and checked';
            accent = DizzyGlow.volt;
            actions = [
              _pill('Install now', onTap: _installStaged),
              const SizedBox(width: 8),
              _pill(
                'Not now',
                onTap: () =>
                    UpdateStager.discard(UpdateStateMachine.targetVersion),
                primary: false,
              ),
            ];
            break;
          case UpdateRunState.installing:
            title = 'Opening the installer…';
            sub = 'Follow the prompt to finish updating.';
            accent = DizzyGlow.gold;
            break;
          case UpdateRunState.failed:
            title = 'Update didn\'t finish';
            sub = _easyFailReason(UpdateStateMachine.reason);
            accent = DizzyGlow.red;
            actions = [
              _pill('Try again', onTap: _retryStage),
              const SizedBox(width: 8),
              _pill(
                'Discard',
                onTap: () => UpdateStateMachine.set(UpdateRunState.idle),
                primary: false,
              ),
            ];
            break;
          case UpdateRunState.idle:
          case UpdateRunState.done:
            return const SizedBox.shrink();
        }

        return Container(
          margin: const EdgeInsets.only(bottom: DizzySpace.sm),
          padding: const EdgeInsets.all(DizzySpace.md),
          decoration: BoxDecoration(
            color: panel,
            borderRadius: BorderRadius.circular(DizzyRadius.lg),
            border: Border.all(color: accent.withValues(alpha: 0.45)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    s == UpdateRunState.failed
                        ? Icons.error_outline_rounded
                        : Icons.system_update_rounded,
                    size: 16,
                    color: accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        color: ink,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                sub,
                style: TextStyle(color: inkSoft, fontSize: 12, height: 1.35),
              ),
              if (s == UpdateRunState.downloading) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: progress <= 0 ? null : progress,
                    minHeight: 6,
                    backgroundColor: hairline,
                    color: accent,
                  ),
                ),
              ],
              if (actions.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(spacing: 8, children: actions),
              ],
            ],
          ),
        );
      },
    );
  }

  /// I3: "What's new" — release notes cached at check time, hidden once that
  /// version is the one installed.
  Widget _whatsNewRow(BuildContext context) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final inkFaint = isLight ? PrismLight.inkFaint : Colors.white38;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    return FutureBuilder<({String version, String notes, String date})?>(
      future: () async {
        final rel = await UpdatePrefs.lastRelease();
        if (rel == null) return null;
        final pkg = await PackageInfo.fromPlatform();
        return rel.version == pkg.version ? null : rel;
      }(),
      builder: (context, snap) {
        final rel = snap.data;
        if (rel == null) return const SizedBox.shrink();
        return ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: const Icon(
            Icons.new_releases_rounded,
            size: 18,
            color: DizzyGlow.gold,
          ),
          title: Text(
            'What\'s new in v${rel.version}',
            style: TextStyle(
              color: ink,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          subtitle: Text(
            'See what changed before you update',
            style: TextStyle(color: inkSoft, fontSize: 12),
          ),
          trailing: Icon(Icons.chevron_right_rounded, color: inkFaint),
          onTap: () => showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              backgroundColor: panel,
              title: Text('What\'s new in v${rel.version}'),
              content: SingleChildScrollView(
                child: Text(
                  rel.notes.isEmpty
                      ? 'No release notes for this version.'
                      : rel.notes,
                  style: TextStyle(color: inkSoft, fontSize: 13, height: 1.5),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Got it'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Phase K3 — "return to room": the voice call is still live even
        // when this screen is not, so the Hub says so and offers the way
        // back in one tap.
        ListenableBuilder(
          listenable: PartyVoiceService.connected,
          builder: (context, _) {
            if (!PartyVoiceService.connected.value) {
              return const SizedBox.shrink();
            }
            final room = PartyVoiceService.currentRoomCode;
            return _sectionCard(
              icon: Icons.graphic_eq_rounded,
              title: "You're in voice",
              subtitle: room == null || room.isEmpty
                  ? 'Tap to go back to the party'
                  : 'Live in room $room — tap to return',
              onTap: () => _go(context, const WatchPartyPage()),
            );
          },
        ),
        _groupLabel('TOGETHER'),
        _sectionCard(
          icon: Icons.groups_rounded,
          title: 'Groups',
          subtitle: 'Chat & watch together with your crew',
          onTap: () => _go(context, const GroupsPage()),
        ),
        _groupLabel('MY STUFF'),
        ValueListenableBuilder<String?>(
          valueListenable: ProfileAvatarService.path,
          builder: (context, photoPath, _) => _sectionCard(
            icon: Icons.account_circle_rounded,
            title: 'Profile photo',
            subtitle: (photoPath ?? '').isNotEmpty
                ? 'Your own picture · tap to change'
                : 'Optional — use a photo instead of your initials',
            onTap: () => ProfileAvatarSheet.show(
              context,
              username: DizzySocialService.currentUsername.value,
            ),
          ),
        ),
        _sectionCard(
          icon: Icons.devices_rounded,
          title: 'My devices',
          subtitle: 'Phones & PCs on your account · tap to remove one',
          onTap: _showDevicesSheet,
        ),
        _sectionCard(
          icon: Icons.system_update_alt_rounded,
          title: 'Updates',
          subtitle: 'Check for the latest Dizzy version',
          onTap: () => _go(context, const UpdatesSettingsPage()),
        ),
        _updateStatusRow(context),
        _whatsNewRow(context),
        _groupLabel('PING ME'),
        _sectionCard(
          icon: Icons.notifications_none_rounded,
          title: 'Notifications',
          subtitle: 'Direct messages, friend requests, room invites',
          onTap: () => _showToggleSheet(
            title: 'Notifications',
            line: 'Choose what may pop up while Dizzy is open.',
            toggles: [
              (
                label: 'Direct messages',
                hint: 'New chats from friends',
                value: _notifDm,
                set: (v) => _setPref(_kNotifDm, v, (x) => _notifDm = x),
              ),
              (
                label: 'Friend requests',
                hint: 'Someone wants to add you',
                value: _notifFriend,
                set: (v) => _setPref(_kNotifFriend, v, (x) => _notifFriend = x),
              ),
              (
                label: 'Room invites',
                hint: 'Watch Together invitations',
                value: _notifRoom,
                set: (v) => _setPref(_kNotifRoom, v, (x) => _notifRoom = x),
              ),
            ],
          ),
        ),
        _groupLabel('KEEP RUNNING'),
        _sectionCard(
          icon: Icons.battery_saver_outlined,
          title: 'Background',
          subtitle: 'Music, downloads & voice when Dizzy is minimized',
          onTap: () => _showToggleSheet(
            title: 'Background',
            line:
                'All ON keeps things alive when you switch apps. Battery '
                'saver settings on your phone may still pause them.',
            toggles: [
              (
                label: 'Music keeps playing',
                hint: 'Controls stay on your lock screen',
                value: _bgAudio,
                set: (v) => _setPref(_kBgAudio, v, (x) => _bgAudio = x),
              ),
              (
                label: 'Downloads continue',
                hint: 'Finish files while you are in another app',
                value: _bgDownload,
                set: (v) => _setPref(_kBgDownload, v, (x) => _bgDownload = x),
              ),
              (
                label: 'Voice stays on',
                hint: 'Watch Together mic keeps working when minimized',
                value: _bgVoice,
                set: (v) => _setPref(_kBgVoice, v, (x) => _bgVoice = x),
              ),
            ],
          ),
        ),
        _groupLabel('SAFETY & PRIVACY'),
        _sectionCard(
          icon: Icons.lock_outline_rounded,
          title: 'Privacy',
          subtitle: 'What Dizzy may collect · delete my cloud data',
          onTap: () => _go(context, const PrivacySettingsPage()),
        ),
        _groupLabel('NOTICES'),
        ValueListenableBuilder<List<InboxItem>>(
          valueListenable: NotificationInbox.items,
          builder: (context, items, _) {
            final unread = NotificationInbox.unreadCount(items);
            return _sectionCard(
              icon: Icons.notifications_none_rounded,
              title: 'Notification Center',
              subtitle: items.isEmpty
                  ? 'Download news, updates and messages land here'
                  : unread > 0
                  ? '$unread new · tap to open'
                  : '${items.length} · tap to open',
              trailing: unread > 0
                  ? Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: DizzyGlow.red,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        NotificationInbox.badgeCount(items).toString(),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    )
                  : null,
              onTap: () => NotificationCenterSheet.show(context),
            );
          },
        ),
        _buildNotices(),
        _groupLabel('APP SHORTCUTS'),
        _sectionCard(
          icon: Icons.palette_outlined,
          title: 'Appearance',
          subtitle: 'Theme, layout & feel',
          onTap: () => _go(context, const AppearanceSettingsPage()),
        ),
        _sectionCard(
          icon: Icons.download_rounded,
          title: 'Downloads',
          subtitle: 'Save location & behavior',
          onTap: () => _go(context, const DownloadSettingsPage()),
        ),
        _sectionCard(
          icon: Icons.help_outline_rounded,
          title: 'Help',
          subtitle: 'Take the 3-card tour',
          onTap: () => GuideCard.show(context, AppGuides.tour),
        ),
        _sectionCard(
          icon: Icons.info_outline_rounded,
          title: 'About Dizzy',
          subtitle: 'Version & credits',
          onTap: () => _go(context, const AboutSettingsPage()),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: ProfileHubSections.isAdmin,
          builder: (context, admin, _) => admin
              ? _sectionCard(
                  icon: Icons.admin_panel_settings_outlined,
                  title: 'Admin Console',
                  subtitle: 'Open the fleet dashboard',
                  onTap: () async {
                    final uri = Uri.parse('https://dizzy-s-admin.netlify.app');
                    try {
                      await launchUrl(
                        uri,
                        mode: LaunchMode.externalApplication,
                      );
                    } catch (_) {
                      if (context.mounted) {
                        DizzyNotify.show(
                          context,
                          "Couldn't open the dashboard — check net.",
                          tone: NotifyTone.warn,
                        );
                      }
                    }
                  },
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  /// Notices = server notice text + active announcements (dismissable).
  Widget _buildNotices() {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    return ValueListenableBuilder<int>(
      valueListenable: RemoteConfigService.revision,
      builder: (context, _, __) {
        final notice = RemoteConfigService.activeNotice;
        return ValueListenableBuilder<List<AppAnnouncement>>(
          valueListenable: AnnouncementService.active,
          builder: (context, list, _) {
            if (notice.isEmpty && list.isEmpty) {
              return _sectionCard(
                icon: Icons.campaign_outlined,
                title: 'Notices',
                subtitle: 'No notices right now.',
                onTap: () {},
                trailing: const SizedBox.shrink(),
              );
            }
            return Column(
              children: [
                if (notice.isNotEmpty)
                  _sectionCard(
                    icon: Icons.campaign_outlined,
                    title: 'Important notice',
                    subtitle: notice,
                    onTap: () {},
                    trailing: const SizedBox.shrink(),
                  ),
                for (final a in list)
                  PrismCard(
                    margin: const EdgeInsets.only(bottom: DizzySpace.sm),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.notifications_active_outlined,
                          color: DizzyGlow.gold,
                          size: 20,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                a.title,
                                style: TextStyle(
                                  color: ink,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (a.body.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  a.body,
                                  style: TextStyle(
                                    color: inkSoft,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: inkSoft,
                          ),
                          tooltip: 'Dismiss',
                          onPressed: () => AnnouncementService.dismiss(a.id),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  void _go(BuildContext context, Widget page) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
  }
}

/// Admin chip for the profile header — reads the shared notifier set by
/// [ProfileHubSections] (single `admins` self-read, RLS-gated).
class ProfileHubAdminBadge extends StatelessWidget {
  const ProfileHubAdminBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final gold = isLight ? PrismAccent.starTextLight : DizzyGlow.gold;
    return ValueListenableBuilder<bool>(
      valueListenable: ProfileHubSections.isAdmin,
      builder: (context, admin, _) {
        if (!admin) return const SizedBox.shrink();
        return Align(
          alignment: Alignment.centerLeft,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              color: gold.withValues(alpha: 0.15),
              border: Border.fromBorderSide(
                BorderSide(color: gold, width: 0.5),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.verified_user_rounded, size: 12, color: gold),
                const SizedBox(width: 4),
                Text(
                  'ADMIN',
                  style: TextStyle(
                    color: gold,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.8,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
