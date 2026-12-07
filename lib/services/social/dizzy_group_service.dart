import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../cloud/cloud_client.dart';
import '../errors/app_error_log.dart';
import '../errors/app_log.dart';
import 'chat_v2_service.dart';
import 'dizzy_social_service.dart';

/// A persistent group (chat + Watch Together cards). v1.3.6 Part G2.
class DizzyGroup {
  final String groupId;
  final String name;
  final String ownerId;
  final int memberCount;
  final String? lastMessage;
  final String? lastKind;
  final DateTime? lastMessageAt;

  const DizzyGroup({
    required this.groupId,
    required this.name,
    required this.ownerId,
    required this.memberCount,
    this.lastMessage,
    this.lastKind,
    this.lastMessageAt,
  });

  factory DizzyGroup.fromJson(Map<String, dynamic> json) => DizzyGroup(
    groupId: json['group_id']?.toString() ?? '',
    name: json['name']?.toString() ?? '',
    ownerId: json['owner_id']?.toString() ?? '',
    memberCount: (json['member_count'] as num?)?.toInt() ?? 0,
    lastMessage: json['last_message']?.toString(),
    lastKind: json['last_kind']?.toString(),
    lastMessageAt:
        DateTime.tryParse(json['last_message_at']?.toString() ?? ''),
  );
}

/// Group membership roster row.
class DizzyGroupMember {
  final String userId;
  final String role; // 'owner' | 'member'
  final DateTime joinedAt;

  const DizzyGroupMember({
    required this.userId,
    required this.role,
    required this.joinedAt,
  });

  factory DizzyGroupMember.fromJson(Map<String, dynamic> json) =>
      DizzyGroupMember(
        userId: json['user_id']?.toString() ?? '',
        role: json['role']?.toString() ?? 'member',
        joinedAt:
            DateTime.tryParse(json['joined_at']?.toString() ?? '') ??
            DateTime.now(),
      );
}

/// Group chat message (text + media_card for Watch Together).
class DizzyGroupMessage {
  final String id;
  final String groupId;
  final String senderId;
  final String clientMsgId;
  final String kind; // 'text' | 'media_card'
  final String body;
  final String? mediaRef;
  final DateTime createdAt;

  /// Phase 2 durable truth (null on the old schema).
  final DateTime? editedAt;
  final DateTime? deletedAt;
  final String? replyToId;
  final String? replyPreview;

  /// Phase 3 media facts (`w/h/bytes/thumb_path`, voice `duration_ms`).
  final Map<String, dynamic>? mediaMeta;

  const DizzyGroupMessage({
    required this.id,
    required this.groupId,
    required this.senderId,
    required this.clientMsgId,
    required this.kind,
    required this.body,
    this.mediaRef,
    required this.createdAt,
    this.editedAt,
    this.deletedAt,
    this.replyToId,
    this.replyPreview,
    this.mediaMeta,
  });

  bool get isDeleted => deletedAt != null;

  DizzyGroupMessage copyWith({
    String? body,
    DateTime? editedAt,
    DateTime? deletedAt,
    String? replyPreview,
  }) => DizzyGroupMessage(
    id: id,
    groupId: groupId,
    senderId: senderId,
    clientMsgId: clientMsgId,
    kind: kind,
    body: body ?? this.body,
    mediaRef: mediaRef,
    createdAt: createdAt,
    editedAt: editedAt ?? this.editedAt,
    deletedAt: deletedAt ?? this.deletedAt,
    replyToId: replyToId,
    replyPreview: replyPreview ?? this.replyPreview,
    mediaMeta: mediaMeta,
  );

  factory DizzyGroupMessage.fromJson(Map<String, dynamic> json) =>
      DizzyGroupMessage(
        id: json['id']?.toString() ?? '',
        groupId: json['group_id']?.toString() ?? '',
        senderId: json['sender_id']?.toString() ?? '',
        clientMsgId: json['client_msg_id']?.toString() ?? '',
        kind: json['kind']?.toString() ?? 'text',
        body: json['body']?.toString() ?? '',
        mediaRef: json['media_ref']?.toString(),
        createdAt:
            DateTime.tryParse(json['created_at']?.toString() ?? '') ??
            DateTime.now(),
        editedAt: DateTime.tryParse(json['edited_at']?.toString() ?? ''),
        deletedAt: DateTime.tryParse(json['deleted_at']?.toString() ?? ''),
        replyToId: json['reply_to_id']?.toString(),
        replyPreview: json['reply_preview']?.toString(),
        mediaMeta: json['media_meta'] is Map
            ? Map<String, dynamic>.from(json['media_meta'] as Map)
            : null,
      );
}

/// Production Groups service: create/join/leave, roster, history,
/// idempotent sends, and Supabase Realtime subscriptions.
class DizzyGroupService {
  /// Cache of my groups, surfaced to listening UIs (roster screens).
  static final ValueNotifier<List<DizzyGroup>> myGroups =
      ValueNotifier<List<DizzyGroup>>(const []);

  /// uid -> 'owner' | 'member' for the groups in [myGroups].
  static final ValueNotifier<Map<String, String>> myRoles =
      ValueNotifier<Map<String, String>>(const {});

  static Future<String?> _myUid() async => CloudClient.db.auth.currentUser?.id;

  // ── Lifecycle ────────────────────────────────────────────────────

  /// Creates a group and puts me in as owner. Returns the group id
  /// (join code) on success, null on failure.
  static Future<String?> createGroup(String name) async {
    if (!CloudClient.isReady) return null;
    try {
      final res = await CloudClient.db.rpc(
        'create_group',
        params: {'p_name': name},
      );
      if (res is Map && res['success'] == true) {
        await refreshMyGroups();
        return res['group_id']?.toString();
      }
      AppLog.d('createGroup: ${(res as Map?)?['error']}');
      return null;
    } catch (e) {
      AppLog.d('createGroup: $e');
      return null;
    }
  }

  /// Joins by the group code shared from the owner. Returns the group
  /// name on success, null on failure (not found, offline).
  static Future<String?> joinGroup(String groupId) async {
    if (!CloudClient.isReady) return null;
    try {
      final res = await CloudClient.db.rpc(
        'join_group',
        params: {'p_group_id': groupId.trim()},
      );
      if (res is Map && res['success'] == true) {
        await refreshMyGroups();
        return res['name']?.toString();
      }
      AppLog.d('joinGroup: ${(res as Map?)?['error']}');
      return null;
    } catch (e) {
      AppLog.d('joinGroup: $e');
      return null;
    }
  }

  /// Leaves a group (or deletes it if I am the owner — server decides).
  static Future<bool> leaveGroup(String groupId) async {
    if (!CloudClient.isReady) return false;
    try {
      final res = await CloudClient.db.rpc(
        'leave_group',
        params: {'p_group_id': groupId},
      );
      final ok = res is Map && res['success'] == true;
      if (ok) await refreshMyGroups();
      return ok;
    } catch (e) {
      AppLog.d('leaveGroup: $e');
      return false;
    }
  }

  // ── Group admin (Phase 4) ─────────────────────────────────────────
  // Rename/kick ride the existing RLS policies ("Owners update their
  // groups", "Members leave or owners remove"); transfer needs the
  // 20261212 RPC because the update policy pins owner_id to the caller.

  /// Renames a group I own. The group name check is 1..60 chars server-side.
  static Future<bool> renameGroup(String groupId, String name) async {
    final clean = name.trim();
    if (!CloudClient.isReady || groupId.isEmpty || clean.isEmpty) {
      return false;
    }
    if (clean.length > 60) return false;
    try {
      await CloudClient.db
          .from('group_threads')
          .update({'name': clean})
          .eq('group_id', groupId);
      await refreshMyGroups();
      return true;
    } catch (e) {
      AppLog.d('renameGroup: $e');
      return false;
    }
  }

  /// Removes a member (owner-led kick, or my own leave via [leaveGroup]).
  static Future<bool> kickMember(String groupId, String userId) async {
    if (!CloudClient.isReady || groupId.isEmpty || userId.isEmpty) {
      return false;
    }
    try {
      await CloudClient.db
          .from('group_members')
          .delete()
          .eq('group_id', groupId)
          .eq('user_id', userId);
      return true;
    } catch (e) {
      AppLog.d('kickMember: $e');
      return false;
    }
  }

  /// Hands ownership to another member (20261212 RPC, atomic role swap).
  static Future<bool> transferOwnership(
    String groupId,
    String newOwnerUid,
  ) async {
    if (!CloudClient.isReady || groupId.isEmpty || newOwnerUid.isEmpty) {
      return false;
    }
    try {
      await CloudClient.db.rpc(
        'group_transfer_ownership',
        params: {'p_group_id': groupId, 'p_new_owner': newOwnerUid},
      );
      await refreshMyGroups();
      return true;
    } catch (e) {
      AppLog.d('transferOwnership: $e');
      return false;
    }
  }

  // ── Listing & roster ─────────────────────────────────────────────

  /// Reloads [myGroups] (and my role per group) from the server.
  static Future<void> refreshMyGroups() async {
    if (!CloudClient.isReady) return;
    try {
      final uid = await _myUid();
      final res = await CloudClient.db.rpc('my_groups');
      if (res is List) {
        final groups = res
            .map(
              (e) => DizzyGroup.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList();
        myGroups.value = groups;
        // Owner flag comes straight from the rows.
        final roles = <String, String>{};
        for (final g in groups) {
          roles[g.groupId] = g.ownerId == uid ? 'owner' : 'member';
        }
        myRoles.value = roles;
      }
    } catch (e) {
      AppLog.d('refreshMyGroups: $e');
    }
  }

  /// Roster for one group (fail-soft, empty list offline).
  static Future<List<DizzyGroupMember>> loadRoster(String groupId) async {
    if (!CloudClient.isReady || groupId.isEmpty) return const [];
    try {
      final res = await CloudClient.db
          .from('group_members')
          .select()
          .eq('group_id', groupId)
          .order('joined_at', ascending: true);
      return res
          .map((e) => DizzyGroupMember.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (e) {
      AppLog.d('loadRoster: $e');
      return const [];
    }
  }

  /// Best-effort display name for a member (resolves via the DM resolver).
  static String memberNameFor(String uid) =>
      DizzySocialService.displayNameFor(uid);

  /// Warms the display-name cache for a roster.
  static Future<void> resolveNames(Iterable<String> uids) =>
      DizzySocialService.resolveUsernames(uids);

  // ── Chat ─────────────────────────────────────────────────────────

  /// Latest messages of a group, oldest first.
  /// [before] is the keyset cursor for older-history pages (100x D8).
  static Future<List<DizzyGroupMessage>> loadMessages(
    String groupId, {
    int limit = 50,
    DateTime? before,
  }) async {
    if (!CloudClient.isReady || groupId.isEmpty) return const [];
    try {
      var query = CloudClient.db
          .from('group_messages')
          .select()
          .eq('group_id', groupId);
      if (before != null) {
        query = query.lt('created_at', before.toUtc().toIso8601String());
      }
      final res = await query
          .order('created_at', ascending: false)
          .limit(limit);
      final rows = res
          .map((e) => DizzyGroupMessage.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      return rows.reversed.toList();
    } catch (e) {
      AppLog.d('loadMessages: $e');
      return const [];
    }
  }

  /// Sends a message with idempotency UUID (DM pattern).
  static Future<bool> sendMessage({
    required String groupId,
    required String body,
    String kind = 'text',
    String? mediaRef,
    String? replyToId,
    String? replyPreview,
    Map<String, dynamic>? mediaMeta,
  }) async {
    if (!CloudClient.isReady || groupId.isEmpty) return false;
    final myUid = await _myUid();
    if (myUid == null) return false;

    try {
      final clientMsgId = const Uuid().v4();

      // Phase 4: throttled send RPC (20261212) behind the chat flag. Hard
      // refusals return false with no direct-insert fallback (that would
      // bypass the throttle); null = RPC missing, fall through below.
      if (ChatV2.enabled) {
        final rpcResult = await ChatV2.trySendGroupRpc(
          groupId: groupId,
          clientMsgId: clientMsgId.toString(),
          kind: kind,
          body: body,
          mediaRef: mediaRef,
          replyToId: replyToId,
          replyPreview: replyPreview,
          mediaMeta: mediaMeta,
        );
        if (rpcResult != null) return rpcResult;
      }

      final payload = <String, dynamic>{
        'group_id': groupId,
        'sender_id': myUid,
        'client_msg_id': clientMsgId,
        'kind': kind,
        'body': body,
        'media_ref': mediaRef,
      };
      if (replyToId != null && replyToId.isNotEmpty) {
        payload['reply_to_id'] = replyToId;
        payload['reply_preview'] = replyPreview;
      }
      if (mediaMeta != null) payload['media_meta'] = mediaMeta;
      try {
        await CloudClient.db.from('group_messages').insert(payload);
      } catch (e) {
        // New client, old schema: send without reply/meta headers rather
        // than failing the whole send (100x §9.1).
        final hasReply = replyToId != null && replyToId.isNotEmpty;
        if (!hasReply && mediaMeta == null) rethrow;
        payload.remove('reply_to_id');
        payload.remove('reply_preview');
        payload.remove('media_meta');
        await CloudClient.db.from('group_messages').insert(payload);
      }
      return true;
    } catch (e) {
      AppLog.d('sendMessage: $e');
      unawaited(
        AppErrorLog.log(
          code: 'group_send',
          screen: 'groups',
          detail: 'insert_failed',
        ),
      );
      return false;
    }
  }

  /// Realtime inserts for one group's messages.
  ///
  /// Fail-soft: returns null when the cloud is not ready, so a group screen
  /// opened offline degrades to history-only instead of throwing.
  static RealtimeChannel? subscribeToMessages(
    String groupId, {
    required void Function(DizzyGroupMessage message) onMessage,
    void Function(DizzyGroupMessage message)? onUpdate,
    void Function(String messageId)? onDelete,
  }) {
    if (!CloudClient.isReady || groupId.isEmpty) return null;
    var channel = CloudClient.db
        .channel('public:group_messages:group_$groupId')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'group_messages',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'group_id',
            value: groupId,
          ),
          callback: (payload) {
            final row = payload.newRecord;
            if (row.isNotEmpty) {
              onMessage(DizzyGroupMessage.fromJson(row));
            }
          },
        );
    if (onUpdate != null) {
      channel = channel.onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'group_messages',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'group_id',
          value: groupId,
        ),
        callback: (payload) {
          final row = payload.newRecord;
          if (row.isNotEmpty) {
            onUpdate(DizzyGroupMessage.fromJson(row));
          }
        },
      );
    }
    if (onDelete != null) {
      channel = channel.onPostgresChanges(
        event: PostgresChangeEvent.delete,
        schema: 'public',
        table: 'group_messages',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'group_id',
          value: groupId,
        ),
        callback: (payload) {
          final id = payload.oldRecord['id']?.toString() ?? '';
          if (id.isNotEmpty) onDelete(id);
        },
      );
    }
    return channel.subscribe();
  }

  /// Realtime inserts for a member join (roster refresh).
  static RealtimeChannel? subscribeToRoster(
    String groupId, {
    required VoidCallback onChanged,
  }) {
    if (!CloudClient.isReady || groupId.isEmpty) return null;
    return CloudClient.db
        .channel('public:group_members:group_$groupId')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'group_members',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'group_id',
            value: groupId,
          ),
          callback: (_) => onChanged(),
        )
        .subscribe();
  }
}
