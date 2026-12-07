import 'dart:async';
import 'package:flutter/material.dart';
import 'package:dizzy/design/dizzy_tactile.dart';
import 'package:dizzy/design/dizzy_tokens.dart';
import 'package:dizzy/design/prism_tokens.dart';
import 'package:dizzy/widgets/tactile/dizzy_tactile_button.dart';
import 'package:dizzy/widgets/social/peer_avatar.dart';
import 'package:dizzy/services/social/dizzy_social_service.dart';
import 'package:dizzy/services/social/chat_v2_service.dart';
import 'package:dizzy/services/social/dizzy_friend_service.dart';
import 'package:dizzy/models/social/friendship.dart';
import '../../services/theme/app_theme_service.dart';
import 'direct_message_page.dart';
import '../../widgets/common/notify.dart';

typedef UserLookup = Future<List<DizzyUserMatch>> Function(String query);

/// Friends — find by @username, send requests, accept/reject, chat.
/// Three tabs: Search / Requests (badge) / Friends. Fail-soft, Easy English.
class FriendsPage extends StatefulWidget {
  const FriendsPage({super.key, this.lookup, this.initialTab = 0});

  /// Override for tests and alternative identity backends.
  final UserLookup? lookup;

  /// 0 Search, 1 Requests, 2 Friends. Push taps open Requests.
  final int initialTab;

  @override
  State<FriendsPage> createState() => _FriendsPageState();
}

class _FriendsPageState extends State<FriendsPage>
    with SingleTickerProviderStateMixin {
  static const _debounceDelay = Duration(milliseconds: 400);
  static const _lookupTimeout = Duration(seconds: 8);

  late TabController _tabs;
  final TextEditingController _search = TextEditingController();
  Timer? _debounce;
  List<DizzyUserMatch> _results = [];
  bool _searching = false;
  bool _searchFailed = false;
  bool _hasSearched = false;
  int _generation = 0;
  final Set<String> _busyIds = {};
  Future<List<DiscoveryPeer>>? _tasteFuture;
  Future<List<DiscoveryPeer>>? _fofFuture;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTab.clamp(0, 2),
    );
    DizzyFriendService.loadFriendships().then((_) => _resolvePeerNames());
    // Every friendship refresh (realtime event, accept, block …) re-resolves
    // the peer names, so new friends never show the short-id fallback.
    DizzyFriendService.friendships.addListener(_resolvePeerNames);
    DizzySocialService.resolvedNames.addListener(_onNamesResolved);
    // Live status: incoming requests and accepts repaint as they happen.
    DizzyFriendService.startRealtime();
    // Phase 4 discovery (20261212 RPCs), fetched once behind the chat flag.
    if (ChatV2.enabled) {
      _tasteFuture = ChatV2.discoverTastePeers();
      _fofFuture = ChatV2.discoverFriendsOfFriends();
    }
  }

  /// Resolve real @usernames for every peer in the friendship graph —
  /// friends, incoming AND outgoing requests (the sender side needs names
  /// too). Fail-soft: unresolved uids keep the short fallback label.
  void _resolvePeerNames() {
    final uids = <String>{};
    for (final f in DizzyFriendService.friendships.value) {
      uids.add(f.requesterId);
      uids.add(f.addresseeId);
    }
    uids.remove(DizzyFriendService.myUid);
    uids.removeWhere((u) => u.isEmpty);
    if (uids.isNotEmpty) {
      unawaited(DizzySocialService.resolveUsernames(uids));
    }
  }

  void _onNamesResolved() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _generation++;
    DizzyFriendService.friendships.removeListener(_resolvePeerNames);
    DizzySocialService.resolvedNames.removeListener(_onNamesResolved);
    _tabs.dispose();
    _search.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  /// Handles an @handle the same as its bare form.
  static String _normalize(String raw) =>
      raw.trim().replaceFirst(RegExp(r'^@'), '').trim();

  void _onSearchChanged(String q) {
    _debounce?.cancel();
    // Every edit invalidates the in-flight answer before the new debounce
    // even fires, so a slow old lookup can never repaint this screen.
    _generation++;
    setState(() {
      _searching = false;
      _searchFailed = false;
      _hasSearched = false;
      _results = [];
    });
    if (_normalize(q).length < 2) return;
    _debounce = Timer(_debounceDelay, () => _runSearch(q));
  }

  Future<void> _runSearch(String raw) async {
    _debounce?.cancel();
    _debounce = null;
    final query = _normalize(raw);
    final generation = ++_generation;
    if (query.length < 2) {
      if (mounted) {
        setState(() {
          _searching = false;
          _searchFailed = false;
          _hasSearched = false;
          _results = [];
        });
      }
      return;
    }
    setState(() {
      _searching = true;
      _searchFailed = false;
    });
    try {
      final res = await Future.sync(
        () => (widget.lookup ?? DizzySocialService.searchUsers)(query),
      ).timeout(_lookupTimeout);
      if (!mounted || generation != _generation) return;
      // Seed the shared resolver cache so each row's name + picture render
      // from the search result itself, not a later resolve round-trip.
      DizzySocialService.seedResolvedMatches(res);
      setState(() {
        _results = res;
        _searching = false;
        _searchFailed = false;
        _hasSearched = true;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _results = [];
        _searching = false;
        _searchFailed = true;
        _hasSearched = false;
      });
    }
  }

  Future<void> _send(String uid, String name) async {
    setState(() => _busyIds.add(uid));
    final ok = await DizzyFriendService.sendRequest(uid);
    if (!mounted) return;
    setState(() => _busyIds.remove(uid));
    DizzyNotify.show(
      context,
      ok
          ? 'Request sent to @$name!'
          : "Couldn't send — check net, then try again.",
      tone: ok ? NotifyTone.success : NotifyTone.warn,
    );
  }

  Future<void> _accept(String uid) async {
    setState(() => _busyIds.add(uid));
    final ok = await DizzyFriendService.acceptRequest(uid);
    if (!mounted) return;
    setState(() => _busyIds.remove(uid));
    DizzyNotify.show(
      context,
      ok ? 'You are now friends! Say hi 👋' : "Couldn't accept right now.",
      tone: ok ? NotifyTone.success : NotifyTone.warn,
    );
  }

  Future<void> _reject(String uid) async {
    setState(() => _busyIds.add(uid));
    await DizzyFriendService.rejectRequest(uid);
    if (!mounted) return;
    setState(() => _busyIds.remove(uid));
  }

  void _chat(String uid, String name, {String? avatarUrl}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DirectMessagePage(
          recipientUid: uid,
          recipientUsername: name,
          recipientAvatar: avatarUrl ?? DizzySocialService.avatarFor(uid),
        ),
      ),
    );
  }

  /// Username for a uid: current search results first, then the shared
  /// resolver cache (`resolve_usernames` RPC), then the human display name.
  String _labelFor(String uid) {
    for (final m in _results) {
      if (m.userId == uid && m.username.isNotEmpty) return m.username;
    }
    final handle = DizzySocialService.usernameFor(uid);
    if (handle.isNotEmpty) return handle;
    return DizzySocialService.displayNameFor(uid);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeService.currentPalette.value;
    final isLight = palette.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    return Scaffold(
      backgroundColor: palette.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: palette.appBarBackgroundColor,
        surfaceTintColor: Colors.transparent,
        title: const Text(
          'Friends',
          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 19),
        ),
        bottom: TabBar(
          controller: _tabs,
          indicatorColor: DizzyGlow.red,
          indicatorWeight: 3,
          labelColor: ink,
          unselectedLabelColor: inkSoft,
          tabs: [
            const Tab(icon: Icon(Icons.search_rounded), text: 'Search'),
            Tab(
              icon: ValueListenableBuilder<List<Friendship>>(
                valueListenable: DizzyFriendService.friendships,
                builder: (c, list, _) {
                  final uid = DizzyFriendService.myUid;
                  final n = uid == null
                      ? 0
                      : list
                            .where(
                              (f) =>
                                  f.status == FriendStatus.pending &&
                                  f.addresseeId == uid,
                            )
                            .length;
                  return Badge(
                    isLabelVisible: n > 0,
                    label: Text('$n'),
                    child: const Icon(Icons.person_add_rounded),
                  );
                },
              ),
              text: 'Requests',
            ),
            const Tab(icon: Icon(Icons.people_rounded), text: 'Friends'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabs,
        children: [_searchTab(), _requestsTab(), _friendsTab()],
      ),
    );
  }

  Widget _searchTab() {
    // Repaint the whole tab on any friendship change, so a request the other
    // user accepted stops showing "Sent ✓" without a re-search.
    return ValueListenableBuilder<List<Friendship>>(
      valueListenable: DizzyFriendService.friendships,
      builder: (c, _, __) => _searchTabBody(),
    );
  }

  Widget _searchTabBody() {
    final palette = AppThemeService.currentPalette.value;
    final isLight = palette.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final well = isLight ? PrismLight.raisedBottom : PrismDark.sunken;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(DizzySpace.md),
          child: TextField(
            controller: _search,
            onChanged: _onSearchChanged,
            style: TextStyle(color: ink),
            decoration: InputDecoration(
              hintText: 'Search a name or @username',
              hintStyle: TextStyle(color: inkSoft, fontSize: 13),
              prefixIcon: Icon(Icons.search_rounded, color: inkSoft),
              filled: true,
              fillColor: well,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: hairline),
              ),
            ),
          ),
        ),
        if (_searching)
          const Padding(
            padding: EdgeInsets.all(DizzySpace.md),
            child: CircularProgressIndicator(color: DizzyGlow.red),
          ),
        Expanded(
          child: _searchFailed
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        "Couldn't search right now.",
                        style: TextStyle(color: inkSoft, fontSize: 13),
                      ),
                      const SizedBox(height: 4),
                      TextButton(
                        onPressed: () => _runSearch(_search.text),
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                )
              : !_searching && _results.isEmpty
              ? ListView(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(DizzySpace.md),
                      child: Text(
                        _hasSearched
                            ? 'No users found.'
                            : _normalize(_search.text).isEmpty
                                ? 'Search any @username to add friends.'
                                : 'Type at least 2 letters to search.',
                        style: TextStyle(color: inkSoft, fontSize: 13),
                      ),
                    ),
                    if (_normalize(_search.text).isEmpty && ChatV2.enabled) ...[
                      _discoverySection(
                        'People with your taste',
                        _tasteFuture,
                        (p) =>
                            '${p.sharedGenres} genres · ${p.sharedLangs} languages in common',
                      ),
                      _discoverySection(
                        'Friends of friends',
                        _fofFuture,
                        (p) =>
                            '${p.mutualCount} mutual friend${p.mutualCount == 1 ? '' : 's'}',
                      ),
                    ],
                  ],
                )
              : ListView.builder(
                  itemCount: _results.length,
                  itemBuilder: (c, i) {
                    final m = _results[i];
                    final status = DizzyFriendService.getStatus(m.userId);
                    final busy = _busyIds.contains(m.userId);
                    return _userRow(
                      title: m.displayName.isNotEmpty
                          ? m.displayName
                          : '@${m.username}',
                      uid: m.userId,
                      avatarUrl: m.avatarUrl,
                      sub: m.displayName.isNotEmpty
                          ? '@${m.username}'
                          : null,
                      trailing: busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: DizzyGlow.red,
                              ),
                            )
                          : status == FriendStatus.accepted
                          ? _miniBtn(
                              'Chat',
                              () => _chat(
                                m.userId,
                                m.username,
                                avatarUrl: m.avatarUrl,
                              ),
                            )
                          : status == FriendStatus.pending
                          ? DizzyFriendService.isIncomingPending(m.userId)
                                ? _miniBtn('Accept', () => _accept(m.userId))
                                : Text(
                                    'Sent ✓',
                                    style: TextStyle(
                                      color: inkSoft,
                                      fontSize: 12,
                                    ),
                                  )
                          : _miniBtn('Add', () => _send(m.userId, m.username)),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _requestsTab() {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    return ValueListenableBuilder<List<Friendship>>(
      valueListenable: DizzyFriendService.friendships,
      builder: (c, list, _) {
        final uid = DizzyFriendService.myUid;
        final incoming = uid == null
            ? <Friendship>[]
            : list
                  .where(
                    (f) =>
                        f.status == FriendStatus.pending &&
                        f.addresseeId == uid,
                  )
                  .toList();
        if (incoming.isEmpty) {
          return Center(
            child: Text(
              'No requests right now.',
              style: TextStyle(color: inkSoft, fontSize: 13),
            ),
          );
        }
        return ListView.builder(
          itemCount: incoming.length,
          itemBuilder: (c, i) {
            final f = incoming[i];
            final busy = _busyIds.contains(f.requesterId);
            return _userRow(
              title: _labelFor(f.requesterId),
              uid: f.requesterId,
              sub: 'wants to be your friend',
              trailing: busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: DizzyGlow.red,
                      ),
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _miniBtn('Accept', () => _accept(f.requesterId)),
                        const SizedBox(width: 8),
                        _miniBtn(
                          'Skip',
                          () => _reject(f.requesterId),
                          ghost: true,
                        ),
                      ],
                    ),
            );
          },
        );
      },
    );
  }

  Widget _friendsTab() {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    return ValueListenableBuilder<List<Friendship>>(
      valueListenable: DizzyFriendService.friendships,
      builder: (c, _, __) {
        final ids = DizzyFriendService.getFriends();
        if (ids.isEmpty) {
          return Center(
            child: Text(
              'No friends yet — search above to add some!',
              style: TextStyle(color: inkSoft, fontSize: 13),
            ),
          );
        }
        return ListView.builder(
          itemCount: ids.length,
          itemBuilder: (c, i) {
            final uid = ids[i];
            final handle = DizzySocialService.usernameFor(uid);
            return _userRow(
              title: _labelFor(uid),
              uid: uid,
              sub: handle.isNotEmpty ? '@$handle' : null,
              trailing: _miniBtn('Chat', () => _chat(uid, _labelFor(uid))),
            );
          },
        );
      },
    );
  }

  Widget _discoverySection(
    String title,
    Future<List<DiscoveryPeer>>? future,
    String Function(DiscoveryPeer peer) subFor,
  ) {
    if (future == null) return const SizedBox.shrink();
    return FutureBuilder<List<DiscoveryPeer>>(
      future: future,
      builder: (context, snap) {
        final peers = snap.data ?? const <DiscoveryPeer>[];
        if (peers.isEmpty) return const SizedBox.shrink();
        final isLight = AppThemeService.currentPalette.value.isLight;
        final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                DizzySpace.md,
                DizzySpace.sm,
                DizzySpace.md,
                DizzySpace.xs,
              ),
              child: Text(
                title,
                style: TextStyle(
                  color: inkSoft,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            for (final p in peers)
              _userRow(
                title: p.displayName.isNotEmpty
                    ? p.displayName
                    : '@${p.username}',
                uid: p.userId,
                avatarUrl: p.avatarPath,
                sub: subFor(p),
                trailing: _busyIds.contains(p.userId)
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: DizzyGlow.red,
                        ),
                      )
                    : _miniBtn('Add', () => _send(p.userId, p.username)),
              ),
          ],
        );
      },
    );
  }

  Widget _userRow({
    required String title,
    String? uid,
    String? avatarUrl,
    String? sub,
    Widget? trailing,
  }) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final avatar =
        avatarUrl ?? (uid == null ? null : DizzySocialService.avatarFor(uid));
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DizzySpace.md,
        vertical: DizzySpace.xs,
      ),
      child: Row(
        children: [
          PeerAvatar(
            avatarUrl: avatar,
            fallbackName: title,
            radius: 20,
            backgroundColor: panel,
            textColor: ink,
          ),
          const SizedBox(width: DizzySpace.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: ink,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                if (sub != null)
                  Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: inkSoft, fontSize: 12),
                  ),
              ],
            ),
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }

  Widget _miniBtn(String label, VoidCallback onTap, {bool ghost = false}) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final labelColor = ghost && isLight ? PrismLight.ink : Colors.white;
    return DizzyTactileButton(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      onTap: onTap,
      gradient: ghost ? null : DizzyGradients.emberButton,
      child: Text(
        label,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: labelColor,
          fontWeight: FontWeight.bold,
          fontSize: 12,
          height: 1.2,
        ),
      ),
    );
  }
}
