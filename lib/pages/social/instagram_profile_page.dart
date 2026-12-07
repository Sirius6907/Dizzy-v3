import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:dizzy/design/dizzy_tactile.dart';
import 'package:dizzy/design/dizzy_tokens.dart';
import 'package:dizzy/design/prism_tokens.dart';
import 'package:dizzy/widgets/tactile/dizzy_tactile_button.dart';
import 'package:dizzy/widgets/prism/prism_card.dart';
import 'package:dizzy/services/social/dizzy_identity_service.dart';
import 'package:dizzy/services/social/dizzy_social_service.dart';
import 'package:dizzy/services/social/phone_link_service.dart';
import 'package:dizzy/services/social/profile_avatar_service.dart';
import 'package:dizzy/services/social/social_profile_service.dart';
import 'package:dizzy/services/cloud/cloud_client.dart';
import 'package:dizzy/widgets/social/peer_avatar.dart';
import 'friends_page.dart';
import 'package:dizzy/services/cloud/remote_config_service.dart';
import 'package:dizzy/services/device/device_id_service.dart';
import 'package:dizzy/models/continue_watching/continue_watching_item.dart';
import 'package:dizzy/services/continue_watching/continue_watching_service.dart';
import 'package:dizzy/services/manga/manga_service.dart';
import 'package:dizzy/models/manga/manga.dart';
import 'package:dizzy/models/manga/manga_chapter.dart';
import 'package:dizzy/pages/manga/manga_reader_page.dart';
import 'package:dizzy/services/my_list/my_list_service.dart';
import 'package:dizzy/models/my_list/my_list_item.dart';
import 'package:dizzy/models/movie/movie.dart';
import 'package:dizzy/pages/details/details_page.dart';
import 'package:dizzy/services/stats/watch_stats.dart';
import 'package:dizzy/widgets/common/dizzy_image.dart';
import 'package:dizzy/widgets/profile/profile_avatar.dart';
import 'package:dizzy/widgets/profile/profile_avatar_sheet.dart';
import 'edit_social_profile_page.dart';
import 'profile_hub_sections.dart';
import 'social_hub_page.dart';
import '../../services/social/social_hub_service.dart';
import '../../services/theme/app_theme_service.dart';
import '../../widgets/common/notify.dart';

/// Instagram-Grade Tactile Neo-Skeuomorphic Profile & Binge Hub.
/// 60-120 FPS performance, pure OLED true blacks, zero runtime shader cost.
class InstagramProfilePage extends StatefulWidget {
  const InstagramProfilePage({super.key});

  @override
  State<InstagramProfilePage> createState() => _InstagramProfilePageState();
}

class _InstagramProfilePageState extends State<InstagramProfilePage>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  String _deviceCode = '...';
  String _username = 'binge_master';
  WatchStats _stats = WatchStats.empty;
  int _chaptersRead = 0;
  SocialProfile? _social;

  bool get _socialV2 => RemoteConfigService.featureEnabled(
    'social_profile_v2',
    fallback: false,
  );

  Future<void> _loadSocial() async {
    if (!_socialV2) return;
    try {
      final mine = await SocialProfileService.loadMine();
      final uid =
          CloudClient.isReady ? CloudClient.db.auth.currentUser?.id : null;
      final peer = uid == null ? null : await SocialProfileService.loadPeer(uid);
      if (!mounted) return;
      setState(() => _social = peer ?? mine);
    } catch (_) {
      // Social block is decoration until the RPC exists; fail-soft.
    }
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadProfileData();
  }

  Future<void> _loadProfileData() async {
    final code = await DeviceIdService.initialize();
    // v1.3.3-T1.1: refresh saved @username before reading it below.
    await DizzySocialService.loadCurrentUsername();
    // Real stats: watch time + streak from Continue Watching, chapters
    // from manga reading history. Fail-soft — zeros on any error.
    var stats = WatchStats.empty;
    var chapters = 0;
    try {
      final items = List<ContinueWatchingItem>.from(
        ContinueWatchingService.activeItems.value,
      );
      stats = WatchStats.aggregate(items);
    } catch (_) {}
    try {
      final history = await MangaService().getReadingHistory();
      chapters = history.length;
    } catch (_) {}
    unawaited(_loadSocial());
    if (mounted) {
      setState(() {
        _deviceCode = code;
        _username =
            DizzySocialService.currentUsername.value ??
            'user_${code.toLowerCase()}';
        _stats = stats;
        _chaptersRead = chapters;
      });
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  /// Phase 5 (100x P5): social identity block under the device stats
  /// identity row — display name, bio, link and the friends count.
  Widget _socialHeaderBlock(Color ink, Color inkSoft) {
    final social = _social;
    if (social == null) return const SizedBox.shrink();
    final name = (social.displayName ?? '').trim();
    final bio = (social.bio ?? '').trim();
    final link = (social.link ?? '').trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: PrismSpace.md),
        if (name.isNotEmpty)
          Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: ink,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
        if (bio.isNotEmpty) ...[
          const SizedBox(height: PrismSpace.xxs),
          Text(bio, style: TextStyle(color: inkSoft, fontSize: 13)),
        ],
        if (link.isNotEmpty) ...[
          const SizedBox(height: PrismSpace.xxs),
          GestureDetector(
            onTap: () async {
              final uri = Uri.tryParse(
                link.startsWith('http') ? link : 'https://$link',
              );
              var opened = false;
              if (uri != null) {
                try {
                  opened = await launchUrl(
                    uri,
                    mode: LaunchMode.externalApplication,
                  );
                } catch (_) {
                  opened = false;
                }
              }
              if (!opened && mounted) {
                DizzyNotify.show(
                  context,
                  "That link couldn't open.",
                  tone: NotifyTone.warn,
                );
              }
            },
            child: Text(
              link,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: inkSoft,
                fontSize: 12.5,
                decoration: TextDecoration.underline,
              ),
            ),
          ),
        ],
        const SizedBox(height: PrismSpace.xxs),
        TextButton(
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => const FriendsPage(initialTab: 2),
            ),
          ),
          child: Text(
            '${social.friends} friend${social.friends == 1 ? '' : 's'}',
            style: TextStyle(
              color: inkSoft,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }

  /// Pinned favourites (owner-chosen, max 4), opt-in taste card, and a
  /// recents line — all behind `social_profile_v2`.
  Widget _socialExtras(
    Color ink,
    Color inkSoft,
    Color panel,
    Color hairline,
  ) {
    final social = _social;
    if (social == null) return const SizedBox.shrink();
    final pinned = social.pinnedTitles;
    final taste = social.taste;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Pinned favourites',
                style: TextStyle(
                  color: ink,
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            TextButton(
              onPressed: _pickPinned,
              child: const Text('Edit'),
            ),
          ],
        ),
        if (pinned.isEmpty)
          Text(
            'No pinned favourites yet — tap Edit to choose up to 4.',
            style: TextStyle(color: inkSoft, fontSize: 12.5),
          )
        else
          SizedBox(
            height: 104,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: pinned.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (ctx, i) {
                final p = pinned[i];
                final title = (p['title'] ?? '').toString();
                final poster = (p['poster'] ?? '').toString();
                return SizedBox(
                  width: 68,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: poster.isEmpty
                            ? Container(
                                width: 68,
                                height: 84,
                                color: panel,
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.movie_rounded,
                                  color: inkSoft,
                                ),
                              )
                            : Image.network(
                                poster,
                                width: 68,
                                height: 84,
                                fit: BoxFit.cover,
                                errorBuilder: (_, __, ___) => Container(
                                  width: 68,
                                  height: 84,
                                  color: panel,
                                  alignment: Alignment.center,
                                  child: Icon(
                                    Icons.movie_rounded,
                                    color: inkSoft,
                                  ),
                                ),
                              ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: inkSoft, fontSize: 10.5),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        if (social.tastePublic && taste != null) ...[
          const SizedBox(height: DizzySpace.md),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(DizzySpace.md),
            decoration: BoxDecoration(
              color: panel,
              borderRadius: BorderRadius.circular(DizzyRadius.md),
              border: Border.all(color: hairline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Taste card',
                  style: TextStyle(
                    color: ink,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: DizzySpace.xs),
                if (taste.genres.isNotEmpty)
                  Text(
                    taste.genres.take(5).join(' · '),
                    style: TextStyle(color: inkSoft, fontSize: 12.5),
                  ),
                if (taste.langs.isNotEmpty)
                  Text(
                    taste.langs.take(4).join(' · '),
                    style: TextStyle(color: inkSoft, fontSize: 12.5),
                  ),
                const SizedBox(height: DizzySpace.xxs),
                Text(
                  '${taste.events} titles tracked',
                  style: TextStyle(color: inkSoft, fontSize: 11.5),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: DizzySpace.sm),
        ValueListenableBuilder<List<ContinueWatchingItem>>(
          valueListenable: ContinueWatchingService.activeItems,
          builder: (context, items, _) {
            if (items.isEmpty) return const SizedBox.shrink();
            final titles = items
                .take(3)
                .map((i) => i.title)
                .join(' · ');
            return Text(
              'Recently watched: $titles',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: inkSoft, fontSize: 12),
            );
          },
        ),
      ],
    );
  }

  Future<void> _pickPinned() async {
    final items = ContinueWatchingService.activeItems.value.take(12).toList();
    if (items.isEmpty) {
      DizzyNotify.show(
        context,
        'Watch something first — pinned favourites come from your watching list.',
        tone: NotifyTone.warn,
      );
      return;
    }
    final selected = <String>{
      for (final p in (_social?.pinnedTitles ?? const []))
        (p['id'] ?? '').toString(),
    };
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final picked = await showDialog<List<Map<String, dynamic>>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor:
              AppThemeService.currentPalette.value.scaffoldBackgroundColor,
          title: Text(
            'Pin up to 4 favourites',
            style: TextStyle(color: ink, fontWeight: FontWeight.w800),
          ),
          content: SizedBox(
            width: 320,
            height: 320,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final item in items)
                  CheckboxListTile(
                    dense: true,
                    title: Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: ink),
                    ),
                    subtitle: Text(
                      [item.type, if (item.year != null) item.year!].join(' · '),
                      style: TextStyle(color: ink, fontSize: 11),
                    ),
                    value: selected.contains(item.id),
                    onChanged: (on) {
                      setLocal(() {
                        if (on == true) {
                          if (selected.length < 4) selected.add(item.id);
                        } else {
                          selected.remove(item.id);
                        }
                      });
                    },
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                final result = <Map<String, dynamic>>[
                  for (final item in items)
                    if (selected.contains(item.id))
                      {
                        'id': item.id,
                        'title': item.title,
                        'poster': item.posterUrl ?? '',
                      },
                ];
                Navigator.of(ctx).pop(result);
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final ok = await SocialProfileService.savePinnedTitles(picked);
    if (!mounted) return;
    if (ok) {
      setState(() {
        _social = (_social ?? const SocialProfile()).copyWith(
          pinnedTitles: picked,
        );
      });
    } else {
      DizzyNotify.show(
        context,
        "Couldn't save favourites — check net, then try again.",
        tone: NotifyTone.warn,
      );
    }
  }

  void _showClaimUsernameDialog() {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final well = isLight ? PrismLight.raisedBottom : PrismDark.sunken;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    final controller = TextEditingController(text: _username);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: hairline),
        ),
        title: Text(
          'Choose Username',
          style: TextStyle(
            color: ink,
            fontSize: DizzyType.title,
            fontWeight: DizzyType.wBold,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Your unique @username lets friends find and invite you.',
              style: TextStyle(color: inkSoft, fontSize: 13),
            ),
            const SizedBox(height: DizzySpace.sm),
            TextField(
              controller: controller,
              style: TextStyle(color: ink),
              decoration: InputDecoration(
                prefixText: '@ ',
                prefixStyle: TextStyle(
                  color: isLight ? PrismAccent.text(true) : DizzyGlow.beam,
                  fontWeight: FontWeight.bold,
                ),
                filled: true,
                fillColor: well,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: hairline),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel', style: TextStyle(color: inkSoft)),
          ),
          DizzyTactileButton(
            height: 38,
            onTap: () async {
              final val = controller.text.trim();
              if (val.isEmpty) return;
              Navigator.pop(ctx);
              final res = await DizzySocialService.claimUsername(val);
              if (res['success'] == true) {
                setState(() => _username = res['username']);
                if (mounted) {
                  DizzyNotify.show(
                    context,
                    'Username updated to @$_username',
                    tone: NotifyTone.success,
                  );
                }
              } else {
                if (mounted) {
                  DizzyNotify.show(
                    context,
                    res['error'] ?? 'Could not claim username',
                    tone: NotifyTone.warn,
                  );
                }
              }
            },
            child: Text(
              'Save',
              style: TextStyle(color: ink, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  void _showLinkAccountSheet() {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final linkedKind = DizzyIdentityService.linkedKind.value;
    final savedPhone = PhoneLinkService.phoneNumber.value;
    final phoneOk = PhoneLinkService.phoneVerified.value;
    showModalBottomSheet(
      context: context,
      backgroundColor: panel,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(DizzySpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Link Phone or Email',
              style: TextStyle(
                color: ink,
                fontSize: DizzyType.title,
                fontWeight: DizzyType.wBold,
              ),
            ),
            const SizedBox(height: DizzySpace.xs),
            Text(
              linkedKind != null
                  ? 'Linked with ${linkedKind == 'phone' ? 'phone' : 'email'} (${DizzyIdentityService.linkedIdentifier.value ?? ''}). One link is enough — everything stays in sync.'
                  : 'Sync your Watchlist, history, and friends across phone and PC effortlessly.',
              style: TextStyle(color: inkSoft, fontSize: 13),
            ),
            const SizedBox(height: DizzySpace.lg),
            DizzyTactileButton(
              onTap: () {
                Navigator.pop(ctx);
                _startPhoneLink();
              },
              gradient: DizzyGradients.beamButton,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.phone_iphone_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    savedPhone == null
                        ? 'Link Phone Number'
                        : (phoneOk
                              ? 'Phone $savedPhone ✓'
                              : 'Phone $savedPhone · verify soon'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: DizzySpace.sm),
            DizzyTactileButton(
              onTap: () {
                Navigator.pop(ctx);
                _startEmailLink();
              },
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.email_outlined, color: ink, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    'Link Google / Email',
                    style: TextStyle(color: ink, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Phone link: number → OTP → verify + merge into one account.
  /// Fail-soft everywhere, Easy English only.
  Future<void> _startPhoneLink() async {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final well = isLight ? PrismLight.raisedBottom : PrismDark.sunken;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    final controller = TextEditingController();
    final phone = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: hairline),
        ),
        title: Text(
          'Link Phone Number',
          style: TextStyle(
            color: ink,
            fontSize: DizzyType.title,
            fontWeight: DizzyType.wBold,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // v1.3.3-T1.3: missed-call verify. Supabase SMS is costly, so the
            // number saves instantly (unverified badge) and verification
            // completes with one free missed call.
            Text(
              'Give one missed call — fully free. Your number saves right away.',
              style: TextStyle(color: inkSoft, fontSize: 13),
            ),
            const SizedBox(height: DizzySpace.sm),
            TextField(
              controller: controller,
              keyboardType: TextInputType.phone,
              style: TextStyle(color: ink),
              decoration: InputDecoration(
                hintText: '+91 98765 43210',
                hintStyle: TextStyle(color: inkSoft),
                filled: true,
                fillColor: well,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: hairline),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel', style: TextStyle(color: inkSoft)),
          ),
          DizzyTactileButton(
            height: 38,
            onTap: () {
              final v = controller.text.trim();
              if (v.isEmpty) return;
              Navigator.pop(ctx, v);
            },
            child: Text(
              'Continue',
              style: TextStyle(color: ink, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
    if (phone == null || phone.isEmpty || !mounted) return;
    await _startMissedCallLink(phone);
  }

  /// v1.3.3-T1.3: missed-call link — save number → show gateway → poll.
  /// Fail-soft everywhere, Easy English only.
  Future<void> _startMissedCallLink(String rawPhone) async {
    DizzyNotify.show(context, 'Saving number...', tone: NotifyTone.info);
    Map<String, dynamic> res;
    try {
      res = await PhoneLinkService.requestLink(rawPhone);
    } catch (_) {
      res = {'success': false};
    }
    if (!mounted) return;
    if (res['success'] != true) {
      DizzyNotify.show(
        context,
        (res['error']?.toString().isNotEmpty ?? false)
            ? res['error'].toString()
            : "Couldn't save number — check it, then try again.",
        tone: NotifyTone.warn,
      );
      return;
    }
    if (res['status'] == 'verified') {
      setState(() {});
      DizzyNotify.show(context, 'Phone verified ✓', tone: NotifyTone.success);
      return;
    }
    final gateway = res['gateway_number']?.toString() ?? '';
    if (!mounted) return;
    if (gateway.isEmpty) {
      // Stub mode: gateway key isn't live yet. Number stays saved with an
      // unverified badge — verification unlocks with the next update.
      setState(() {});
      DizzyNotify.show(
        context,
        'Number saved ✓ missed-call verify opens with the next update.',
        tone: NotifyTone.success,
      );
      return;
    }
    final dialed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final isLight = AppThemeService.currentPalette.value.isLight;
        final ink = isLight ? PrismLight.ink : Colors.white;
        final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
        final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
        final hairline = isLight
            ? PrismLight.borderSubtle
            : Colors.white.withValues(alpha: 0.08);
        return AlertDialog(
          backgroundColor: panel,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: hairline),
          ),
          title: Text(
            'Give a missed call',
            style: TextStyle(
              color: ink,
              fontSize: DizzyType.title,
              fontWeight: DizzyType.wBold,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Ring once and cut — fully free, no talk time used.',
                style: TextStyle(color: inkSoft, fontSize: 13),
              ),
              const SizedBox(height: DizzySpace.sm),
              SelectableText(
                gateway,
                style: TextStyle(
                  color: ink,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 2,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Later', style: TextStyle(color: inkSoft)),
            ),
            DizzyTactileButton(
              height: 38,
              onTap: () async {
                final uri = Uri(scheme: 'tel', path: gateway);
                try {
                  await launchUrl(uri);
                } catch (_) {}
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: Text(
                'Call now',
                style: TextStyle(color: ink, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        );
      },
    );
    if (dialed != true || !mounted) {
      setState(() {});
      return;
    }
    DizzyNotify.show(
      context,
      'Waiting for your call...',
      tone: NotifyTone.info,
    );
    bool ok = false;
    try {
      ok = await PhoneLinkService.pollVerified();
    } catch (_) {}
    if (!mounted) return;
    setState(() {});
    DizzyNotify.show(
      context,
      ok
          ? 'Phone verified ✓'
          : "Didn't catch the call — try again in a minute.",
      tone: ok ? NotifyTone.success : NotifyTone.warn,
    );
  }

  /// Email link (works with Gmail too): address → OTP → verify + merge.
  Future<void> _startEmailLink() async {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final well = isLight ? PrismLight.raisedBottom : PrismDark.sunken;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    final controller = TextEditingController();
    final email = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: panel,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: hairline),
        ),
        title: Text(
          'Link Google / Email',
          style: TextStyle(
            color: ink,
            fontSize: DizzyType.title,
            fontWeight: DizzyType.wBold,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Any email works — Gmail included. We mail you a code.',
              style: TextStyle(color: inkSoft, fontSize: 13),
            ),
            const SizedBox(height: DizzySpace.sm),
            TextField(
              controller: controller,
              keyboardType: TextInputType.emailAddress,
              style: TextStyle(color: ink),
              decoration: InputDecoration(
                hintText: 'you@gmail.com',
                hintStyle: TextStyle(color: inkSoft),
                filled: true,
                fillColor: well,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: hairline),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('Cancel', style: TextStyle(color: inkSoft)),
          ),
          DizzyTactileButton(
            height: 38,
            onTap: () {
              final v = controller.text.trim();
              if (v.isEmpty || !v.contains('@')) return;
              Navigator.pop(ctx, v);
            },
            child: Text(
              'Send Code',
              style: TextStyle(color: ink, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
    if (email == null || email.isEmpty || !mounted) return;
    DizzyNotify.show(context, 'Sending code...', tone: NotifyTone.info);
    final ok = await DizzyIdentityService.requestEmailOtp(email);
    if (!mounted) return;
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't send code — check net, then try again.",
        tone: NotifyTone.warn,
      );
      return;
    }
    _showOtpDialog(email: email);
  }

  /// 6-digit OTP entry → verify + atomic merge of old anonymous data.
  /// Resend is cooldown-guarded (30s) so rapid taps don't burn the
  /// Supabase email rate limit.
  void _showOtpDialog({String? phone, String? email}) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final well = isLight ? PrismLight.raisedBottom : PrismDark.sunken;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    final controller = TextEditingController();
    var busy = false;
    var cooldown = 0;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: panel,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: hairline),
          ),
          title: Text(
            'Enter Code',
            style: TextStyle(
              color: ink,
              fontSize: DizzyType.title,
              fontWeight: DizzyType.wBold,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Code sent to ${phone ?? email} ✓ check inbox + spam folder. It expires soon.',
                style: TextStyle(color: inkSoft, fontSize: 13),
              ),
              const SizedBox(height: DizzySpace.sm),
              TextField(
                controller: controller,
                keyboardType: TextInputType.number,
                maxLength: 6,
                style: TextStyle(
                  color: ink,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 6,
                ),
                decoration: InputDecoration(
                  hintText: '••••••',
                  hintStyle: TextStyle(color: inkSoft),
                  filled: true,
                  fillColor: well,
                  counterText: '',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: hairline),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx),
              child: Text('Cancel', style: TextStyle(color: inkSoft)),
            ),
            TextButton(
              onPressed: (busy || cooldown > 0)
                  ? null
                  : () async {
                      setD(() {
                        busy = true;
                        cooldown = 30;
                      });
                      final ok = phone != null
                          ? await DizzyIdentityService.requestPhoneOtp(phone)
                          : await DizzyIdentityService.requestEmailOtp(
                              email ?? '',
                            );
                      if (!ctx.mounted) return;
                      setD(() => busy = false);
                      if (!mounted) return;
                      DizzyNotify.show(
                        context,
                        ok
                            ? 'Fresh code sent ✓ check inbox + spam.'
                            : "Couldn't resend — check net, then try again.",
                        tone: ok ? NotifyTone.info : NotifyTone.warn,
                      );
                      // Cooldown ticker: re-enable Resend after 30s.
                      while (cooldown > 0 && ctx.mounted) {
                        await Future.delayed(const Duration(seconds: 1));
                        if (!ctx.mounted) return;
                        setD(() => cooldown--);
                      }
                    },
              child: Text(
                cooldown > 0 ? 'Resend ($cooldown)' : 'Resend',
                style: TextStyle(color: inkSoft),
              ),
            ),
            DizzyTactileButton(
              height: 38,
              onTap: busy
                  ? null
                  : () async {
                      final code = controller.text.trim();
                      if (code.length < 4) return;
                      setD(() => busy = true);
                      final ok = await DizzyIdentityService.verifyOtpAndMerge(
                        token: code,
                        phone: phone,
                        email: email,
                      );
                      if (!ctx.mounted) return;
                      Navigator.pop(ctx);
                      if (!mounted) return;
                      if (ok) {
                        setState(() {});
                        DizzyNotify.show(
                          context,
                          'Account linked! Sync is on everywhere.',
                          tone: NotifyTone.success,
                        );
                      } else {
                        DizzyNotify.show(
                          context,
                          'Wrong or expired code — ask for a fresh one.',
                          tone: NotifyTone.warn,
                        );
                      }
                    },
              child: Text(
                busy ? 'Checking...' : 'Verify',
                style: TextStyle(color: ink, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeService.currentPalette.value;
    final isLight = palette.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    final accentText = isLight ? PrismAccent.text(true) : DizzyGlow.beam;
    return Scaffold(
      backgroundColor: palette.scaffoldBackgroundColor,
      body: SafeArea(
        child: NestedScrollView(
          headerSliverBuilder: (context, innerBoxIsScrolled) {
            return [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DizzySpace.md,
                  ),
                  child: Column(
                    children: [
                      const SizedBox(height: DizzySpace.sm),
                      const Align(
                        alignment: Alignment.centerLeft,
                        child: _ProfileBackButton(),
                      ),
                      const SizedBox(height: DizzySpace.md),
                      // Identity block: the photo is the anchor, the name is
                      // the loudest thing on the page, and the device code
                      // is support info — small, quiet, last.
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          ValueListenableBuilder<String?>(
                            valueListenable: ProfileAvatarService.path,
                            builder: (context, localPath, _) {
                              if ((localPath ?? '').isEmpty &&
                                  (_social?.avatarPath ?? '').isNotEmpty) {
                                return PeerAvatar(
                                  avatarUrl: _social!.avatarPath,
                                  fallbackName: _username,
                                  radius: 43,
                                  backgroundColor: panel,
                                  textColor: ink,
                                );
                              }
                              return ProfileAvatar(
                                size: 86,
                                username: _username,
                                editable: true,
                                onTap: () => ProfileAvatarSheet.show(
                                  context,
                                  username: _username,
                                ),
                              );
                            },
                          ),
                          const SizedBox(width: PrismSpace.md),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        '@$_username',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: ink,
                                          fontSize: 23,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: -0.7,
                                          height: 1.1,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: PrismSpace.xs),
                                    Tooltip(
                                      message: 'Edit username',
                                      child: GestureDetector(
                                        onTap: _showClaimUsernameDialog,
                                        child: Container(
                                          width: 28,
                                          height: 28,
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: panel,
                                            border: Border.all(color: hairline),
                                          ),
                                          child: Icon(
                                            Icons.edit_rounded,
                                            size: 14,
                                            color: inkSoft,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: PrismSpace.xs),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius:
                                            BorderRadius.circular(PrismRadius.sm),
                                        color: panel,
                                        border: Border.all(color: hairline),
                                      ),
                                      child: Text(
                                        'DEVICE: $_deviceCode',
                                        style: TextStyle(
                                          color: accentText,
                                          fontSize: PrismType.micro,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: 0.5,
                                        ),
                                      ),
                                    ),
                                    const ProfileHubAdminBadge(),
                                  ],
                                ),
                                // Shown only while there is no photo: one
                                // quiet line beats a hidden gesture.
                                ValueListenableBuilder<String?>(
                                  valueListenable: ProfileAvatarService.path,
                                  builder: (context, path, _) {
                                    if ((path ?? '').isNotEmpty) {
                                      return const SizedBox.shrink();
                                    }
                                    return Padding(
                                      padding:
                                          const EdgeInsets.only(top: PrismSpace.xs),
                                      child: GestureDetector(
                                        onTap: () => ProfileAvatarSheet.show(
                                          context,
                                          username: _username,
                                        ),
                                        child: Text(
                                          'Add a profile photo',
                                          style: TextStyle(
                                            color: accentText,
                                            fontSize: PrismType.micro,
                                            fontWeight: FontWeight.w600,
                                            letterSpacing: 0.1,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      if (_socialV2) _socialHeaderBlock(ink, inkSoft),
                      const SizedBox(height: PrismSpace.xl),
                      // Binge stats — three separate clay tiles, one number
                      // each. Labels are micro-caps so the numerals own the
                      // row, and every numeral sits in the same 28px slot so
                      // "12h 30m" cannot shove its tile taller than the rest.
                      Row(
                        children: [
                          Expanded(
                            child: _ProfileStat(
                              value: _stats.hoursLabel,
                              label: 'Watched',
                              icon: Icons.schedule_rounded,
                              color: isLight
                                  ? PrismAccent.accentTextLight
                                  : DizzyGlow.beam,
                              glow: DizzyGlow.beam,
                            ),
                          ),
                          const SizedBox(width: PrismSpace.sm),
                          Expanded(
                            child: _ProfileStat(
                              value: '${_stats.currentStreakDays}d',
                              label: 'Streak',
                              icon: Icons.local_fire_department_rounded,
                              color: isLight
                                  ? PrismAccent.starTextLight
                                  : DizzyGlow.gold,
                              glow: DizzyGlow.gold,
                            ),
                          ),
                          const SizedBox(width: PrismSpace.sm),
                          Expanded(
                            child: _ProfileStat(
                              value: '$_chaptersRead',
                              label: 'Chapters',
                              icon: Icons.menu_book_rounded,
                              color: isLight
                                  ? const Color(0xFF6D28D9)
                                  : DizzyGlow.violet,
                              glow: DizzyGlow.violet,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: DizzySpace.md),
                      // Action Row
                      Row(
                        children: [
                          Expanded(
                            child: DizzyTactileButton(
                              onTap: _showLinkAccountSheet,
                              height: 42,
                              gradient: DizzyIdentityService.isLinked
                                  ? null
                                  : DizzyGradients.emberButton,
                              child: ValueListenableBuilder<String?>(
                                valueListenable:
                                    DizzyIdentityService.linkedKind,
                                builder: (c, kind, _) => Text(
                                  kind != null
                                      ? 'Account Linked ✓'
                                      : 'Link Phone / Gmail',
                                  style: TextStyle(
                                    color: kind != null ? ink : Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: DizzySpace.xs),
                          DizzyTactileButton(
                            height: 42,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            onTap: () => SocialHubPage.show(context),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ValueListenableBuilder<int>(
                                  valueListenable:
                                      SocialHubService.totalUnread,
                                  builder: (c, unread, _) => Badge(
                                    isLabelVisible: unread > 0,
                                    label: Text(
                                      unread > 99 ? '99+' : '$unread',
                                    ),
                                    child: Icon(
                                      Icons.hub_rounded,
                                      size: 18,
                                      color: ink,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'Social',
                                  style: TextStyle(
                                    color: ink,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: DizzySpace.xs),
                          Tooltip(
                            message: 'Copy profile link',
                            child: DizzyTactileButton(
                              width: 44,
                              height: 42,
                              padding: EdgeInsets.zero,
                              onTap: () {
                                Clipboard.setData(
                                  ClipboardData(
                                    text: 'dizzy://user/$_username',
                                  ),
                                );
                                DizzyNotify.show(
                                  context,
                                  'Profile link copied!',
                                  tone: NotifyTone.success,
                                );
                              },
                              child: Icon(
                                Icons.share_rounded,
                                size: 18,
                                color: ink,
                              ),
                            ),
                          ),
                          if (RemoteConfigService.featureEnabled(
                            'social_profile_v2',
                            fallback: false,
                          )) ...[
                            const SizedBox(width: DizzySpace.xs),
                            Tooltip(
                              message: 'Edit profile',
                              child: DizzyTactileButton(
                                width: 44,
                                height: 42,
                                padding: EdgeInsets.zero,
                                onTap: () async {
                                  final saved = await Navigator.of(
                                    context,
                                  ).push<bool>(
                                    MaterialPageRoute(
                                      builder: (_) =>
                                          const EditSocialProfilePage(),
                                    ),
                                  );
                                  if (saved == true) unawaited(_loadSocial());
                                },
                                child: Icon(
                                  Icons.edit_rounded,
                                  size: 18,
                                  color: ink,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (_socialV2)
                        _socialExtras(ink, inkSoft, panel, hairline),
                      const SizedBox(height: DizzySpace.md),
                      // Phase B — Account Hub sections (plan §2b).
                      const ProfileHubSections(),
                      const SizedBox(height: DizzySpace.md),
                    ],
                  ),
                ),
              ),
              SliverPersistentHeader(
                pinned: true,
                delegate: _SliverAppBarDelegate(
                  TabBar(
                    controller: _tabController,
                    indicatorColor: DizzyGlow.red,
                    indicatorWeight: 3,
                    labelColor: ink,
                    unselectedLabelColor: inkSoft,
                    tabs: const [
                      Tab(
                        icon: Icon(Icons.play_circle_outline_rounded),
                        text: 'Watching',
                      ),
                      Tab(
                        icon: Icon(Icons.bookmark_border_rounded),
                        text: 'Saved',
                      ),
                      Tab(icon: Icon(Icons.menu_book_rounded), text: 'Read'),
                    ],
                  ),
                ),
              ),
            ];
          },
          body: TabBarView(
            controller: _tabController,
            children: [_buildWatchingTab(), _buildSavedTab(), _buildReadTab()],
          ),
        ),
      ),
    );
  }

  Widget _buildGridPlaceholder(String text) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    return Center(
      child: Text(
        text,
        style: TextStyle(
          color: isLight ? PrismLight.inkSoft : Colors.white60,
          fontSize: 13,
        ),
      ),
    );
  }

  /// Tab 1 — Watching: live Continue Watching (tap = resume, ✕ = remove).
  Widget _buildWatchingTab() {
    return ValueListenableBuilder<List<ContinueWatchingItem>>(
      valueListenable: ContinueWatchingService.activeItems,
      builder: (context, items, _) {
        if (items.isEmpty) {
          return _buildGridPlaceholder(
            'Nothing playing yet — start a movie, it shows up here.',
          );
        }
        return _posterGrid(
          count: items.length,
          imageUrl: (i) => items[i].posterUrl ?? items[i].backdropUrl ?? '',
          label: (i) => items[i].title,
          sub: (i) {
            final it = items[i];
            final pct = (it.progressPercent * 100).round();
            if (it.season != null && it.episode != null) {
              return 'S${it.season} E${it.episode} • $pct%';
            }
            return '$pct% watched';
          },
          progress: (i) => items[i].progressPercent,
          onTap: (i) =>
              ContinueWatchingService.resumePlayback(context, items[i]),
          onRemove: (i) => ContinueWatchingService.removeItem(items[i]),
        );
      },
    );
  }

  /// Tab 2 — Saved: My List watchlist (tap = details, ✕ = remove).
  Widget _buildSavedTab() {
    return ValueListenableBuilder<List<MyListItem>>(
      valueListenable: MyListService.items,
      builder: (context, items, _) {
        if (items.isEmpty) {
          return _buildGridPlaceholder(
            'Your Watchlist is empty — save anything to find it here.',
          );
        }
        return _posterGrid(
          count: items.length,
          imageUrl: (i) => items[i].poster ?? '',
          label: (i) => items[i].title,
          sub: (i) => items[i].year?.toString() ?? items[i].type,
          onTap: (i) {
            final it = items[i];
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => DetailsPage(
                  movie: Movie(
                    id: it.imdbId ?? (it.tmdbId?.toString() ?? it.uniqueKey),
                    name: it.title,
                    poster: it.poster,
                    year: it.year?.toString(),
                    type: it.type,
                    addonBaseUrl: '',
                  ),
                ),
              ),
            );
          },
          onRemove: (i) => MyListService.remove(items[i]),
        );
      },
    );
  }

  /// Tab 3 — Read: manga reading history (tap = resume chapter).
  Widget _buildReadTab() {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: MangaService().getReadingHistory(),
      builder: (context, snap) {
        // Live-refresh when history changes elsewhere.
        return ValueListenableBuilder<int>(
          valueListenable: MangaService.readingHistoryRevision,
          builder: (context, _, __) {
            final history = snap.data ?? const [];
            if (history.isEmpty) {
              final msg = snap.connectionState == ConnectionState.waiting
                  ? 'Loading your manga...'
                  : 'No manga yet — open one, it shows up here.';
              return _buildGridPlaceholder(msg);
            }
            return _posterGrid(
              count: history.length,
              imageUrl: (i) {
                final m = history[i]['manga'];
                if (m is Map) {
                  final s = m['cover_small']?.toString() ?? '';
                  final n = m['cover_normal']?.toString() ?? '';
                  return s.isNotEmpty ? s : n;
                }
                return '';
              },
              label: (i) {
                final m = history[i]['manga'];
                if (m is Map) return m['title']?.toString() ?? 'Manga';
                return 'Manga';
              },
              sub: (i) {
                final ch = history[i]['chapterIndex'];
                return ch is int ? 'Chapter ${ch + 1}' : 'Reading';
              },
              onTap: (i) => _resumeManga(history[i]),
            );
          },
        );
      },
    );
  }

  /// Resume a manga history entry in the reader. Fail-soft, Easy English.
  void _resumeManga(Map<String, dynamic> entry) {
    try {
      final mangaJson = entry['manga'];
      if (mangaJson is! Map) return;
      final manga = Manga.fromJson(Map<String, dynamic>.from(mangaJson));
      final chaptersRaw = entry['chapters'];
      final chapters = chaptersRaw is List
          ? chaptersRaw
                .whereType<Map>()
                .map((c) => MangaChapter.fromJson(Map<String, dynamic>.from(c)))
                .toList()
          : <MangaChapter>[];
      final chapterIndex = entry['chapterIndex'] is int
          ? entry['chapterIndex'] as int
          : 0;
      final pageIndex = entry['pageIndex'] is int
          ? entry['pageIndex'] as int
          : 0;
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => MangaReaderPage(
            manga: manga,
            chapters: chapters,
            currentChapterIndex: chapterIndex,
            resumePageIndex: pageIndex,
          ),
        ),
      );
    } catch (_) {
      DizzyNotify.show(
        context,
        "Couldn't open that manga right now.",
        tone: NotifyTone.warn,
      );
    }
  }

  /// Shared 3-column poster grid with tap (+ optional long-press remove).
  /// Covers are capped via DizzyImage (no RAM blowups), one ✕ per card.
  Widget _posterGrid({
    required int count,
    required String Function(int) imageUrl,
    required String Function(int) label,
    required String Function(int) sub,
    double Function(int)? progress,
    required void Function(int) onTap,
    void Function(int)? onRemove,
  }) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    return GridView.builder(
      padding: const EdgeInsets.all(DizzySpace.md),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: DizzySpace.sm,
        crossAxisSpacing: DizzySpace.sm,
        childAspectRatio: 0.52,
      ),
      itemCount: count,
      itemBuilder: (context, i) {
        final url = imageUrl(i);
        final pct = progress?.call(i);
        return GestureDetector(
          onTap: () => onTap(i),
          onLongPress: onRemove == null ? null : () => onRemove(i),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: url.isNotEmpty
                          ? DizzyImage(
                              imageUrl: url,
                              kind: DizzyImageKind.card,
                              fit: BoxFit.cover,
                              width: double.infinity,
                              height: double.infinity,
                            )
                          : Container(
                              color: panel,
                              child: const Center(
                                child: Text(
                                  '🎬',
                                  style: TextStyle(fontSize: 28),
                                ),
                              ),
                            ),
                    ),
                    if (onRemove != null)
                      Positioned(
                        top: 4,
                        right: 4,
                        child: GestureDetector(
                          onTap: () => onRemove(i),
                          child: Container(
                            padding: const EdgeInsets.all(4),
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.black54,
                            ),
                            child: const Icon(
                              Icons.close_rounded,
                              size: 14,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    if (pct != null && pct > 0)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: ClipRRect(
                          borderRadius: const BorderRadius.vertical(
                            bottom: Radius.circular(10),
                          ),
                          child: LinearProgressIndicator(
                            value: pct.clamp(0.0, 1.0),
                            minHeight: 3,
                            backgroundColor: Colors.black54,
                            valueColor: const AlwaysStoppedAnimation<Color>(
                              DizzyGlow.red,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                label(i),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: ink,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                sub(i),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: inkSoft, fontSize: 11),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// One number per tile, centred by construction rather than by padding
/// guesswork. The numeral lives in a fixed-height, full-width slot with
/// [FittedBox] at scaleDown, so a long label ("12h 30m") shrinks instead of
/// growing the tile and knocking the row out of alignment.
class _ProfileStat extends StatelessWidget {
  const _ProfileStat({
    required this.value,
    required this.label,
    required this.icon,
    required this.color,
    required this.glow,
  });

  final String value;
  final String label;
  final IconData icon;
  final Color color;
  final Color glow;

  @override
  Widget build(BuildContext context) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final inkSoft = isLight ? PrismLight.inkSoft : PrismDark.inkSoft;

    return PrismCard(
      padding: const EdgeInsets.fromLTRB(8, 14, 8, 12),
      glowColor: glow,
      shadowScale: 0.8,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: double.infinity,
            height: 30,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.center,
              child: Text(
                value,
                maxLines: 1,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: color,
                  fontSize: 23,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.6,
                  height: 1.0,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          const SizedBox(height: 7),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 11, color: color.withValues(alpha: 0.8)),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: inkSoft,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.9,
                    height: 1.0,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Clay back chip. This page is always pushed as a route, so popping is
/// the correct exit and the header previously gave no hint of one.
class _ProfileBackButton extends StatelessWidget {
  const _ProfileBackButton();

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeService.currentPalette.value;
    final isLight = palette.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    return Semantics(
      button: true,
      label: 'Back',
      child: Material(
        color: panel,
        shape: CircleBorder(side: BorderSide(color: hairline)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => Navigator.of(context).maybePop(),
          child: SizedBox(
            width: 38,
            height: 38,
            child: Icon(Icons.arrow_back_rounded, size: 20, color: ink),
          ),
        ),
      ),
    );
  }
}

class _SliverAppBarDelegate extends SliverPersistentHeaderDelegate {
  final TabBar _tabBar;
  _SliverAppBarDelegate(this._tabBar);

  @override
  double get minExtent => _tabBar.preferredSize.height;
  @override
  double get maxExtent => _tabBar.preferredSize.height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final palette = AppThemeService.currentPalette.value;
    return Container(color: palette.appBarBackgroundColor, child: _tabBar);
  }

  @override
  bool shouldRebuild(_SliverAppBarDelegate oldDelegate) => false;
}
