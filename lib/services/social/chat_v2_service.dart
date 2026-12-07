import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../cloud/cloud_client.dart';
import '../cloud/remote_config_service.dart';
import '../errors/app_log.dart';

/// Phase 2 (100x P2) client layer for the durable chat schema.
///
/// Everything here is gated behind
/// `featureEnabled('social_chat_v2', fallback: false)` at the call sites —
/// the flag's signature default is `true`, so a bare call would turn the
/// new surfaces ON for every install. [enabled] always passes the explicit
/// `fallback: false`.
///
/// Compatibility: a new client opening against an old schema must degrade,
/// never throw in a loop. Every RPC/table probe below catches the failure,
/// caches the negative for the session, and returns the old-client shape
/// (`null` / `[]`). No retry until the app restarts.
class ChatV2 {
  ChatV2._();

  static bool get enabled =>
      RemoteConfigService.featureEnabled('social_chat_v2', fallback: false);

  /// 15-minute edit window (100x §5.4, Phase 0 decision).
  static const Duration editWindow = Duration(minutes: 15);

  /// Reactions offered in the picker. Small on purpose.
  static const List<String> pickerEmojis = ['❤️', '😂', '😮', '😢', '👍', '🔥'];

  /// Double-tap default.
  static const String defaultEmoji = '❤️';

  // ── session negative caches (old schema / old server) ───────────────
  static bool _summaryUnavailable = false;
  static bool _receiptsUnavailable = false;
  static bool _stateUnavailable = false;
  static bool _dmReactionsUnavailable = false;
  static bool _groupReactionsUnavailable = false;
  static bool _sendUnavailable = false;
  static bool _lastSeenUnavailable = false;
  static bool _discoveryUnavailable = false;

  /// Test seam: makes an RPC answer without a live client, so the old-schema
  /// fallback can be exercised for real. Null = use the live client.
  static Future<dynamic> Function(String name, Map<String, dynamic> params)?
  debugRpc;

  /// Test seam for the hub badge: when set, [unreadSummary] answers from it
  /// instead of the network. Null = live server.
  static Map<String, ChatUnread>? testUnreadSummary;

  @visibleForTesting
  static void resetAvailabilityForTest() {
    _summaryUnavailable = false;
    _receiptsUnavailable = false;
    _stateUnavailable = false;
    _dmReactionsUnavailable = false;
    _groupReactionsUnavailable = false;
    _sendUnavailable = false;
    _lastSeenUnavailable = false;
    _discoveryUnavailable = false;
    debugRpc = null;
    testUnreadSummary = null;
  }

  static Future<dynamic> _rpc(String name, [Map<String, dynamic>? params]) {
    final override = debugRpc;
    if (override != null) return override(name, params ?? const {});
    return CloudClient.db.rpc(name, params: params);
  }

  // ── pure helpers (unit-tested) ──────────────────────────────────────

  /// The server refuses edits after 15 minutes; the UI must not offer what
  /// the server will reject.
  static bool canEdit(DateTime createdAt, {DateTime? now, Duration? window}) {
    final w = window ?? editWindow;
    return (now ?? DateTime.now()).difference(createdAt) <= w;
  }

  /// Denormalized reply preview: sender + first 80 characters (100x D5).
  static String replyPreviewFor(String senderName, String body) {
    final name = senderName.trim().isEmpty ? 'Dizzy member' : senderName.trim();
    final clean = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    final text = clean.length > 80 ? '${clean.substring(0, 80)}…' : clean;
    return '$name: $text';
  }

  /// True when [peerReadAt] proves the peer has seen a message sent at
  /// [createdAt]. Null means "unknown" — never render Seen on a guess.
  static bool isSeen(DateTime? peerReadAt, DateTime createdAt) =>
      peerReadAt != null && !peerReadAt.isBefore(createdAt);

  /// Muted threads keep their messages but stop counting toward badges.
  static bool isMuted(DateTime? mutedUntil, {DateTime? now}) =>
      mutedUntil != null && mutedUntil.isAfter(now ?? DateTime.now());

  /// "Active 12m ago" style label for a peer heartbeat instant. Null when
  /// unknown — callers fall back to the handle, never to a fake "Online".
  static String? formatRelativeSeen(DateTime? at, {DateTime? now}) {
    if (at == null) return null;
    final diff = (now ?? DateTime.now()).difference(at);
    if (diff.isNegative || diff < const Duration(seconds: 45)) {
      return 'Active now';
    }
    if (diff.inMinutes < 1) return 'Active just now';
    if (diff.inMinutes < 60) return 'Active ${diff.inMinutes}m ago';
    if (diff.inHours < 24) return 'Active ${diff.inHours}h ago';
    return 'Active ${diff.inDays}d ago';
  }

  /// Parses `social_unread_summary()` (dm + group arrays) into one map keyed
  /// by thread/group id. Malformed payloads yield an empty map.
  static Map<String, ChatUnread> parseUnreadSummary(dynamic raw) {
    final out = <String, ChatUnread>{};
    if (raw is! Map) return out;
    void read(dynamic list, String idKey, String kind) {
      if (list is! List) return;
      for (final item in list) {
        if (item is! Map) continue;
        final id = (item[idKey] ?? '').toString();
        if (id.isEmpty) continue;
        out[id] = ChatUnread(
          id: id,
          kind: kind,
          unread: (item['unread'] as num?)?.toInt() ?? 0,
          lastReadAt: DateTime.tryParse(
            (item['last_read_at'] ?? '').toString(),
          ),
          mutedUntil: DateTime.tryParse((item['muted_until'] ?? '').toString()),
        );
      }
    }

    read(raw['dm'], 'thread_id', 'dm');
    read(raw['group'], 'group_id', 'group');
    return out;
  }

  /// Reactions grouped as `emoji -> count + mine`, biggest first.
  static List<ReactionSummary> aggregateReactions(
    Iterable<ChatReaction> rows,
    String myUid,
  ) {
    final counts = <String, int>{};
    final mine = <String>{};
    for (final r in rows) {
      if (r.emoji.isEmpty) continue;
      counts[r.emoji] = (counts[r.emoji] ?? 0) + 1;
      if (myUid.isNotEmpty && r.userId == myUid) mine.add(r.emoji);
    }
    final list = counts.entries
        .map(
          (e) => ReactionSummary(
            emoji: e.key,
            count: e.value,
            mine: mine.contains(e.key),
          ),
        )
        .toList();
    list.sort((a, b) {
      final byCount = b.count.compareTo(a.count);
      if (byCount != 0) return byCount;
      return pickerEmojis
          .indexOf(a.emoji)
          .compareTo(pickerEmojis.indexOf(b.emoji));
    });
    return list;
  }

  // ── server unread (social_unread_summary) ───────────────────────────

  /// One RPC for every thread the caller participates in. `null` means the
  /// schema predates the migration: callers fall back to the local cursor.
  static Future<Map<String, ChatUnread>?> unreadSummary() async {
    final testSummary = testUnreadSummary;
    if (testSummary != null) return testSummary;
    if (_summaryUnavailable || (!CloudClient.isReady && debugRpc == null)) {
      return null;
    }
    try {
      final res = await _rpc('social_unread_summary');
      return parseUnreadSummary(res);
    } catch (e) {
      _summaryUnavailable = true;
      AppLog.d('ChatV2.unreadSummary unavailable (old schema?): $e');
      return null;
    }
  }

  /// Server truth for this device's cursor. Monotonic server-side too.
  static Future<void> markDmRead(String threadId, {DateTime? at}) async {
    if (threadId.isEmpty || (!CloudClient.isReady && debugRpc == null)) return;
    try {
      await _rpc('dm_mark_read', {'p_thread_id': threadId});
    } catch (e) {
      _summaryUnavailable = true;
      AppLog.d('ChatV2.markDmRead failed (soft): $e');
    }
  }

  static Future<void> markGroupRead(String groupId) async {
    if (groupId.isEmpty || (!CloudClient.isReady && debugRpc == null)) return;
    try {
      await _rpc('group_mark_read', {'p_group_id': groupId});
    } catch (e) {
      _summaryUnavailable = true;
      AppLog.d('ChatV2.markGroupRead failed (soft): $e');
    }
  }

  /// Cold-start "Seen": the peer's `last_read_at`, or null when unknown.
  static Future<DateTime?> dmPeerReadAt(
    String threadId,
    String peerUid,
  ) async {
    if (threadId.isEmpty ||
        peerUid.isEmpty ||
        _receiptsUnavailable ||
        (!CloudClient.isReady && debugRpc == null)) {
      return null;
    }
    try {
      final res = await _rpc('dm_thread_receipts', {'p_thread_id': threadId});
      if (res is! List) return null;
      for (final row in res) {
        if (row is! Map) continue;
        if (row['user_id']?.toString() != peerUid) continue;
        return DateTime.tryParse((row['last_read_at'] ?? '').toString());
      }
      return null;
    } catch (e) {
      _receiptsUnavailable = true;
      AppLog.d('ChatV2.dmPeerReadAt unavailable (old schema?): $e');
      return null;
    }
  }

  // ── mute (dm_thread_state / group_thread_state) ─────────────────────

  static Future<DateTime?> dmMutedUntil(String threadId) async {
    if (!CloudClient.isReady || threadId.isEmpty || _stateUnavailable) {
      return null;
    }
    try {
      final row = await CloudClient.db
          .from('dm_thread_state')
          .select('muted_until')
          .eq('thread_id', threadId)
          .eq('user_id', CloudClient.db.auth.currentUser?.id ?? '')
          .maybeSingle();
      return DateTime.tryParse(
        ((row as Map?)?['muted_until'] ?? '').toString(),
      );
    } catch (e) {
      _stateUnavailable = true;
      AppLog.d('ChatV2.dmMutedUntil unavailable: $e');
      return null;
    }
  }

  static Future<bool> setDmMuted(String threadId, DateTime? until) async {
    final uid = CloudClient.db.auth.currentUser?.id;
    if (!CloudClient.isReady || threadId.isEmpty || uid == null) return false;
    try {
      await CloudClient.db.from('dm_thread_state').upsert({
        'thread_id': threadId,
        'user_id': uid,
        'muted_until': until?.toIso8601String(),
      }, onConflict: 'thread_id,user_id');
      return true;
    } catch (e) {
      AppLog.d('ChatV2.setDmMuted failed: $e');
      return false;
    }
  }

  static Future<DateTime?> groupMutedUntil(String groupId) async {
    if (!CloudClient.isReady || groupId.isEmpty || _stateUnavailable) {
      return null;
    }
    try {
      final row = await CloudClient.db
          .from('group_thread_state')
          .select('muted_until')
          .eq('group_id', groupId)
          .eq('user_id', CloudClient.db.auth.currentUser?.id ?? '')
          .maybeSingle();
      return DateTime.tryParse(
        ((row as Map?)?['muted_until'] ?? '').toString(),
      );
    } catch (e) {
      _stateUnavailable = true;
      AppLog.d('ChatV2.groupMutedUntil unavailable: $e');
      return null;
    }
  }

  static Future<bool> setGroupMuted(String groupId, DateTime? until) async {
    final uid = CloudClient.db.auth.currentUser?.id;
    if (!CloudClient.isReady || groupId.isEmpty || uid == null) return false;
    try {
      await CloudClient.db.from('group_thread_state').upsert({
        'group_id': groupId,
        'user_id': uid,
        'muted_until': until?.toIso8601String(),
      }, onConflict: 'group_id,user_id');
      return true;
    } catch (e) {
      AppLog.d('ChatV2.setGroupMuted failed: $e');
      return false;
    }
  }

  // ── reactions ───────────────────────────────────────────────────────

  static Future<List<ChatReaction>> loadDmReactions(
    Iterable<String> messageIds,
  ) async {
    final ids = messageIds.where((e) => e.isNotEmpty).toSet().toList();
    if (!CloudClient.isReady || ids.isEmpty || _dmReactionsUnavailable) {
      return const [];
    }
    try {
      final res = await CloudClient.db
          .from('dm_message_reactions')
          .select('message_id,user_id,emoji,created_at')
          .inFilter('message_id', ids);
      return (res as List)
          .map((e) => ChatReaction.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      _dmReactionsUnavailable = true;
      AppLog.d('ChatV2.loadDmReactions unavailable: $e');
      return const [];
    }
  }

  static Future<List<ChatReaction>> loadGroupReactions(
    Iterable<String> messageIds,
  ) async {
    final ids = messageIds.where((e) => e.isNotEmpty).toSet().toList();
    if (!CloudClient.isReady || ids.isEmpty || _groupReactionsUnavailable) {
      return const [];
    }
    try {
      final res = await CloudClient.db
          .from('group_message_reactions')
          .select('message_id,user_id,emoji,created_at')
          .inFilter('message_id', ids);
      return (res as List)
          .map((e) => ChatReaction.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (e) {
      _groupReactionsUnavailable = true;
      AppLog.d('ChatV2.loadGroupReactions unavailable: $e');
      return const [];
    }
  }

  /// Adds my reaction, or removes it when [mine] is true. Returns the new
  /// state (true = added), or null when the write failed.
  static Future<bool?> toggleDmReaction({
    required String messageId,
    required String emoji,
    required bool mine,
  }) async {
    final uid = CloudClient.db.auth.currentUser?.id;
    if (!CloudClient.isReady || messageId.isEmpty || uid == null) return null;
    try {
      if (mine) {
        await CloudClient.db
            .from('dm_message_reactions')
            .delete()
            .eq('message_id', messageId)
            .eq('user_id', uid)
            .eq('emoji', emoji);
        return false;
      }
      await CloudClient.db.from('dm_message_reactions').insert({
        'message_id': messageId,
        'user_id': uid,
        'emoji': emoji,
      });
      return true;
    } catch (e) {
      AppLog.d('ChatV2.toggleDmReaction failed: $e');
      return null;
    }
  }

  static Future<bool?> toggleGroupReaction({
    required String messageId,
    required String emoji,
    required bool mine,
  }) async {
    final uid = CloudClient.db.auth.currentUser?.id;
    if (!CloudClient.isReady || messageId.isEmpty || uid == null) return null;
    try {
      if (mine) {
        await CloudClient.db
            .from('group_message_reactions')
            .delete()
            .eq('message_id', messageId)
            .eq('user_id', uid)
            .eq('emoji', emoji);
        return false;
      }
      await CloudClient.db.from('group_message_reactions').insert({
        'message_id': messageId,
        'user_id': uid,
        'emoji': emoji,
      });
      return true;
    } catch (e) {
      AppLog.d('ChatV2.toggleGroupReaction failed: $e');
      return null;
    }
  }

  /// Live reaction changes for the loaded thread. Rows arrive RLS-filtered;
  /// the page drops ids it has not rendered. Returns null offline/old schema.
  static RealtimeChannel? subscribeDmReactions({
    required void Function(ChatReaction row) onUpsert,
    required void Function(ChatReaction row) onDelete,
  }) {
    if (!CloudClient.isReady) return null;
    try {
      return CloudClient.db
          .channel('public:dm_message_reactions:live')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'dm_message_reactions',
            callback: (payload) {
              if (payload.eventType == PostgresChangeEvent.delete) {
                onDelete(ChatReaction.fromJson(payload.oldRecord));
              } else {
                onUpsert(ChatReaction.fromJson(payload.newRecord));
              }
            },
          )
          .subscribe();
    } catch (e) {
      AppLog.d('ChatV2.subscribeDmReactions failed: $e');
      return null;
    }
  }

  static RealtimeChannel? subscribeGroupReactions({
    required void Function(ChatReaction row) onUpsert,
    required void Function(ChatReaction row) onDelete,
  }) {
    if (!CloudClient.isReady) return null;
    try {
      return CloudClient.db
          .channel('public:group_message_reactions:live')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'group_message_reactions',
            callback: (payload) {
              if (payload.eventType == PostgresChangeEvent.delete) {
                onDelete(ChatReaction.fromJson(payload.oldRecord));
              } else {
                onUpsert(ChatReaction.fromJson(payload.newRecord));
              }
            },
          )
          .subscribe();
    } catch (e) {
      AppLog.d('ChatV2.subscribeGroupReactions failed: $e');
      return null;
    }
  }

  // ── edit / tombstone (the trigger is the guarantee) ─────────────────

  static Future<bool> editDmMessage(String id, String body) async {
    if (!CloudClient.isReady || id.isEmpty) return false;
    try {
      await CloudClient.db
          .from('dm_messages')
          .update({'body': body})
          .eq('id', id);
      return true;
    } catch (e) {
      AppLog.d('ChatV2.editDmMessage refused: $e');
      return false;
    }
  }

  static Future<bool> deleteDmMessage(String id) async {
    if (!CloudClient.isReady || id.isEmpty) return false;
    try {
      await CloudClient.db
          .from('dm_messages')
          .update({'deleted_at': DateTime.now().toUtc().toIso8601String()})
          .eq('id', id);
      return true;
    } catch (e) {
      AppLog.d('ChatV2.deleteDmMessage failed: $e');
      return false;
    }
  }

  static Future<bool> editGroupMessage(String id, String body) async {
    if (!CloudClient.isReady || id.isEmpty) return false;
    try {
      await CloudClient.db
          .from('group_messages')
          .update({'body': body})
          .eq('id', id);
      return true;
    } catch (e) {
      AppLog.d('ChatV2.editGroupMessage refused: $e');
      return false;
    }
  }

  static Future<bool> deleteGroupMessage(String id) async {
    if (!CloudClient.isReady || id.isEmpty) return false;
    try {
      await CloudClient.db
          .from('group_messages')
          .update({'deleted_at': DateTime.now().toUtc().toIso8601String()})
          .eq('id', id);
      return true;
    } catch (e) {
      AppLog.d('ChatV2.deleteGroupMessage failed: $e');
      return false;
    }
  }

  // ── Phase 4: throttled send RPCs ────────────────────────────────────
  // take_token is revoked from `authenticated`, so throttling lives inside
  // send_dm_message / send_group_message (20261212). Result contract:
  //   true  — sent through the RPC
  //   false — hard failure (rate_limited, blocked pair, not a participant):
  //           do NOT fall back to a direct insert, that would bypass the
  //           throttle/guard the server just enforced
  //   null  — RPC missing (old schema): caller falls back to direct insert

  static bool _isMissingFunctionError(Object e) {
    final text = e.toString();
    return text.contains('PGRST202') ||
        text.contains('Could not find the function') ||
        text.contains('does not exist');
  }

  static Future<bool?> trySendDmRpc({
    required String threadId,
    required String clientMsgId,
    required String kind,
    required String body,
    String? mediaRef,
    String? replyToId,
    String? replyPreview,
    Map<String, dynamic>? mediaMeta,
  }) async {
    if (_sendUnavailable || (!CloudClient.isReady && debugRpc == null)) {
      return null;
    }
    try {
      await _rpc('send_dm_message', {
        'p_thread_id': threadId,
        'p_client_msg_id': clientMsgId,
        'p_kind': kind,
        'p_body': body,
        'p_media_ref': mediaRef,
        'p_reply_to_id': replyToId,
        'p_reply_preview': replyPreview,
        'p_media_meta': mediaMeta,
      });
      return true;
    } catch (e) {
      if (_isMissingFunctionError(e)) {
        _sendUnavailable = true;
        AppLog.d('ChatV2.sendDmRpc unavailable (old schema?): $e');
        return null;
      }
      AppLog.d('ChatV2.sendDmRpc refused: $e');
      return false;
    }
  }

  static Future<bool?> trySendGroupRpc({
    required String groupId,
    required String clientMsgId,
    required String kind,
    required String body,
    String? mediaRef,
    String? replyToId,
    String? replyPreview,
    Map<String, dynamic>? mediaMeta,
  }) async {
    if (_sendUnavailable || (!CloudClient.isReady && debugRpc == null)) {
      return null;
    }
    try {
      await _rpc('send_group_message', {
        'p_group_id': groupId,
        'p_client_msg_id': clientMsgId,
        'p_kind': kind,
        'p_body': body,
        'p_media_ref': mediaRef,
        'p_reply_to_id': replyToId,
        'p_reply_preview': replyPreview,
        'p_media_meta': mediaMeta,
      });
      return true;
    } catch (e) {
      if (_isMissingFunctionError(e)) {
        _sendUnavailable = true;
        AppLog.d('ChatV2.sendGroupRpc unavailable (old schema?): $e');
        return null;
      }
      AppLog.d('ChatV2.sendGroupRpc refused: $e');
      return false;
    }
  }

  // ── peer last-seen (Phase 1 deferral, closed in 20261212) ───────────

  static Future<DateTime?> peerLastSeen(String uid) async {
    if (uid.isEmpty ||
        _lastSeenUnavailable ||
        (!CloudClient.isReady && debugRpc == null)) {
      return null;
    }
    try {
      final res = await _rpc('peer_last_seen', {'p_uid': uid});
      if (res == null) return null;
      return DateTime.tryParse(res.toString());
    } catch (e) {
      if (_isMissingFunctionError(e)) {
        _lastSeenUnavailable = true;
      }
      AppLog.d('ChatV2.peerLastSeen unavailable: $e');
      return null;
    }
  }

  // ── discovery (20261212) ────────────────────────────────────────────

  static Future<List<DiscoveryPeer>> discoverTastePeers() async {
    if (_discoveryUnavailable || (!CloudClient.isReady && debugRpc == null)) {
      return const [];
    }
    try {
      final res = await _rpc('discover_taste_peers', {'p_limit': 10});
      if (res is! List) return const [];
      return res
          .whereType<Map>()
          .map((r) => DiscoveryPeer.fromJson(Map<String, dynamic>.from(r)))
          .toList();
    } catch (e) {
      if (_isMissingFunctionError(e)) _discoveryUnavailable = true;
      AppLog.d('ChatV2.discoverTastePeers unavailable: $e');
      return const [];
    }
  }

  static Future<List<DiscoveryPeer>> discoverFriendsOfFriends() async {
    if (_discoveryUnavailable || (!CloudClient.isReady && debugRpc == null)) {
      return const [];
    }
    try {
      final res = await _rpc('discover_friends_of_friends', {'p_limit': 10});
      if (res is! List) return const [];
      return res
          .whereType<Map>()
          .map((r) => DiscoveryPeer.fromJson(Map<String, dynamic>.from(r)))
          .toList();
    } catch (e) {
      if (_isMissingFunctionError(e)) _discoveryUnavailable = true;
      AppLog.d('ChatV2.discoverFriendsOfFriends unavailable: $e');
      return const [];
    }
  }
}

/// One discovery result row (taste peer or friend-of-friend).
class DiscoveryPeer {
  const DiscoveryPeer({
    required this.userId,
    required this.username,
    this.displayName = '',
    this.avatarPath,
    this.sharedGenres = 0,
    this.sharedLangs = 0,
    this.mutualCount = 0,
  });

  final String userId;
  final String username;
  final String displayName;
  final String? avatarPath;
  final int sharedGenres;
  final int sharedLangs;
  final int mutualCount;

  factory DiscoveryPeer.fromJson(Map<String, dynamic> json) => DiscoveryPeer(
    userId: (json['user_id'] ?? json['uid'] ?? '').toString(),
    username: (json['username'] ?? '').toString(),
    displayName: (json['display_name'] ?? '').toString(),
    avatarPath: json['avatar_path']?.toString(),
    sharedGenres: (json['shared_genres'] as num?)?.toInt() ?? 0,
    sharedLangs: (json['shared_langs'] as num?)?.toInt() ?? 0,
    mutualCount: (json['mutual_count'] as num?)?.toInt() ?? 0,
  );
}

/// One read/unread row from `social_unread_summary()`.
class ChatUnread {
  const ChatUnread({
    required this.id,
    required this.unread,
    this.kind = 'dm',
    this.lastReadAt,
    this.mutedUntil,
  });

  final String id;

  /// 'dm' | 'group'.
  final String kind;
  final int unread;
  final DateTime? lastReadAt;
  final DateTime? mutedUntil;

  bool get muted => ChatV2.isMuted(mutedUntil);
}

/// One reaction row (`message_id, user_id, emoji`).
class ChatReaction {
  const ChatReaction({
    required this.messageId,
    required this.userId,
    required this.emoji,
    this.createdAt,
  });

  final String messageId;
  final String userId;
  final String emoji;
  final DateTime? createdAt;

  factory ChatReaction.fromJson(Map<String, dynamic> json) => ChatReaction(
    messageId: (json['message_id'] ?? '').toString(),
    userId: (json['user_id'] ?? '').toString(),
    emoji: (json['emoji'] ?? '').toString(),
    createdAt: DateTime.tryParse((json['created_at'] ?? '').toString()),
  );

  @override
  bool operator ==(Object other) =>
      other is ChatReaction &&
      other.messageId == messageId &&
      other.userId == userId &&
      other.emoji == emoji;

  @override
  int get hashCode => Object.hash(messageId, userId, emoji);
}

/// Aggregated view of one emoji on one message.
class ReactionSummary {
  const ReactionSummary({
    required this.emoji,
    required this.count,
    required this.mine,
  });

  final String emoji;
  final int count;
  final bool mine;
}
