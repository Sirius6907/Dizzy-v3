import 'package:flutter/foundation.dart';
import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../cloud/cloud_client.dart';
import 'chat_v2_service.dart';
import '../errors/app_error_log.dart';
import '../errors/app_log.dart';
import 'media_upload_service.dart';

/// User search match result.
class DizzyUserMatch {
  final String userId;
  final String username;
  final String displayName;
  final String? avatarUrl;

  const DizzyUserMatch({
    required this.userId,
    required this.username,
    required this.displayName,
    this.avatarUrl,
  });

  factory DizzyUserMatch.fromJson(Map<String, dynamic> json) => DizzyUserMatch(
    // `search_users` returns `user_id`; `resolve_usernames` returns `uid`.
    // Reading only `user_id` made every resolved row look uid-less, so the
    // friends list never left its "Dizzy member" fallback (v1.3.7 bug).
    userId: (json['user_id'] ?? json['uid'])?.toString() ?? '',
    username: json['username']?.toString() ?? '',
    displayName: json['display_name']?.toString() ?? '',
    avatarUrl: json['avatar_url']?.toString(),
  );
}

/// In-app DM Message model with Media Card support.
class DizzyDirectMessage {
  final String id;
  final String threadId;
  final String senderId;
  final String clientMsgId;
  final String kind; // 'text' | 'media_card' | 'action'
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

  const DizzyDirectMessage({
    required this.id,
    required this.threadId,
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

  DizzyDirectMessage copyWith({
    String? body,
    DateTime? editedAt,
    DateTime? deletedAt,
    String? replyPreview,
  }) => DizzyDirectMessage(
    id: id,
    threadId: threadId,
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

  factory DizzyDirectMessage.fromJson(Map<String, dynamic> json) =>
      DizzyDirectMessage(
        id: json['id']?.toString() ?? '',
        threadId: json['thread_id']?.toString() ?? '',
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

/// Production Social Hub & In-App Direct Messaging Service.
class DizzySocialService {
  static final ValueNotifier<String?> currentUsername = ValueNotifier<String?>(
    null,
  );

  static const _keyUsername = 'dizzy_username_v1';

  /// v1.3.3-T1.1 boot loader: local cache first (instant), cloud refresh
  /// after (soft). Without this, every restart fell back to user_<code>.
  static Future<void> loadCurrentUsername() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString(_keyUsername);
      if (cached != null && cached.isNotEmpty) {
        currentUsername.value = cached;
      }
    } catch (_) {}
    if (!CloudClient.isReady) return;
    try {
      final uid = CloudClient.db.auth.currentUser?.id;
      if (uid == null) return;
      final row = await CloudClient.db
          .from('usernames')
          .select('username')
          .eq('user_id', uid)
          .maybeSingle();
      final name = (row as Map?)?['username']?.toString();
      if (name != null && name.isNotEmpty) {
        currentUsername.value = name;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_keyUsername, name);
      }
    } catch (e) {
      AppLog.d('loadCurrentUsername: $e');
    }
  }

  /// The name this device used last (local store only). A reinstall wipes
  /// prefs, but a session change (update, sign-out, new anonymous user)
  /// does not — this is what lets the app ask the server for the name back.
  static Future<String?> readLocalUsername() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString(_keyUsername);
      return (cached != null && cached.isNotEmpty) ? cached : null;
    } catch (_) {
      return null;
    }
  }

  /// Takes back a name the server reports as left behind on this device.
  /// The server decides whether the name is really reclaimable (the old
  /// owner must be an anonymous guest with no live device of its own).
  static Future<Map<String, dynamic>> reclaimUsername(String username) async {
    if (!CloudClient.isReady) {
      return {'success': false, 'error': 'Network connection required'};
    }

    try {
      final res = await CloudClient.db.rpc(
        'reclaim_username',
        params: {'p_username': username},
      );

      if (res is Map && res['success'] == true) {
        final claimed = res['username']?.toString();
        currentUsername.value = (claimed != null && claimed.isNotEmpty)
            ? claimed
            : username;
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_keyUsername, currentUsername.value!);
        } catch (_) {}
        return {'success': true, 'username': currentUsername.value};
      }
      return {
        'success': false,
        'code': res is Map ? res['code'] : null,
        'error': res is Map ? res['error'] : 'Could not reclaim username',
      };
    } catch (e) {
      AppLog.d('reclaimUsername: $e');
      return {
        'success': false,
        'error': 'Could not reclaim username right now',
      };
    }
  }

  /// Claims or updates an @username with atomic uniqueness check.
  static Future<Map<String, dynamic>> claimUsername(String username) async {
    if (!CloudClient.isReady) {
      return {'success': false, 'error': 'Network connection required'};
    }

    try {
      final res = await CloudClient.db.rpc(
        'claim_username',
        params: {'p_username': username},
      );

      if (res is Map && res['success'] == true) {
        currentUsername.value = res['username']?.toString();
        try {
          final prefs = await SharedPreferences.getInstance();
          final v = currentUsername.value;
          if (v != null && v.isNotEmpty) {
            await prefs.setString(_keyUsername, v);
          }
        } catch (_) {}
        return {'success': true, 'username': currentUsername.value};
      }
      return {
        'success': false,
        'code': res is Map ? res['code'] : null,
        'error': res is Map ? res['error'] : 'Could not claim username',
      };
    } catch (e) {
      AppLog.d('claimUsername: $e');
      return {'success': false, 'error': 'Could not update username right now'};
    }
  }

  /// The Phase 2 RPCs return `social_profiles.avatar_path` (a private storage
  /// path) coalesced ahead of the legacy monogram. Peers can only render an
  /// http(s) URL, so a path is minted into a 1-hour signed URL here — once,
  /// before it enters any cache. Device-local paths are never uploaded.
  static Future<String?> _networkAvatar(String? raw) async {
    final value = raw?.trim() ?? '';
    if (value.isEmpty) return null;
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return value;
    }
    // Local filesystem paths (or preset monogram tokens) are not ours to
    // upload and must never become network images.
    if (value.startsWith('/') ||
        value.startsWith('file:') ||
        !value.contains('/')) {
      return null;
    }
    return MediaUploadService.signedUrl('avatars', value);
  }

  /// Instant GIN Trigram Search for @usernames and friends.
  /// Throws on unavailable cloud or lookup failure; [] means no matches.
  static Future<List<DizzyUserMatch>> searchUsers(String query) async {
    final normalizedQuery = query.trim().replaceFirst(RegExp(r'^@'), '').trim();
    if (normalizedQuery.length < 2) return [];
    if (!CloudClient.isReady) {
      throw StateError('User search is unavailable');
    }

    try {
      final res = await CloudClient.db.rpc(
        'search_users',
        params: {'p_query': normalizedQuery, 'p_limit': 15},
      );

      if (res is List) {
        final matches = <DizzyUserMatch>[];
        for (final item in res) {
          final json = Map<String, dynamic>.from(item as Map);
          final match = DizzyUserMatch.fromJson(json);
          matches.add(
            DizzyUserMatch(
              userId: match.userId,
              username: match.username,
              displayName: match.displayName,
              avatarUrl: await _networkAvatar(match.avatarUrl),
            ),
          );
        }
        return matches;
      }
      throw const FormatException('Invalid user search response');
    } catch (e) {
      AppLog.d('searchUsers: $e');
      rethrow;
    }
  }

  // ── Friend name resolution (gibberish-name fix) ────────────────

  /// uid → @username for friends/requests, resolved server-side via the
  /// `resolve_usernames` RPC (profiles are owner-only RLS, so a client
  /// cannot read them directly). The cache fills once and is reused for
  /// every screen; [resolvedNames] lets listening UIs repaint.
  static final ValueNotifier<Map<String, String>> resolvedNames =
      ValueNotifier<Map<String, String>>(const {});

  /// uid → profile display name (the free-text name on the profile page).
  /// Separate from [resolvedNames] because a user can set a display name
  /// without ever claiming a handle.
  static final ValueNotifier<Map<String, String>> resolvedDisplayNames =
      ValueNotifier<Map<String, String>>(const {});

  /// uid → avatar URL. Without this the peer's picture could never render:
  /// `resolve_usernames` already returns it, but it used to be discarded.
  static final ValueNotifier<Map<String, String>> resolvedAvatars =
      ValueNotifier<Map<String, String>>(const {});

  static final Set<String> _resolveInFlight = <String>{};

  /// uids the server has already answered for, even when the answer was
  /// "no username". Keeps [resolveUsernames] from refetching them forever.
  static final Set<String> _resolvedUids = <String>{};

  /// Resolve display names for [uids]. Fail-soft: unknown uids simply stay
  /// absent from [resolvedNames] and callers keep their short-id fallback.
  static Future<void> resolveUsernames(Iterable<String> uids) async {
    if (!CloudClient.isReady) return;
    final wanted = uids
        .where((u) => u.isNotEmpty)
        .where((u) => !_resolvedUids.contains(u))
        .toSet();
    if (wanted.isEmpty) return;
    // Two calls can race on the same batch; only the first fetches.
    final fresh = wanted.difference(_resolveInFlight);
    if (fresh.isEmpty) return;
    _resolveInFlight.addAll(fresh);
    try {
      final res = await CloudClient.db.rpc(
        'resolve_usernames',
        params: {'p_uids': fresh.toList()},
      );
      if (res is List) {
        final nextNames = Map<String, String>.from(resolvedNames.value);
        final nextDisplay = Map<String, String>.from(
          resolvedDisplayNames.value,
        );
        final nextAvatars = Map<String, String>.from(resolvedAvatars.value);
        for (final row in res) {
          final m = DizzyUserMatch.fromJson(Map<String, dynamic>.from(row));
          if (m.userId.isEmpty) continue;
          _resolvedUids.add(m.userId);
          if (m.username.isNotEmpty) nextNames[m.userId] = m.username;
          if (m.displayName.isNotEmpty) {
            nextDisplay[m.userId] = m.displayName;
          }
          final avatar = await _networkAvatar(m.avatarUrl);
          if (avatar != null && avatar.isNotEmpty) {
            nextAvatars[m.userId] = avatar;
          }
        }
        // Mark every uid the server answered for, including rows it left out
        // (deleted/banned accounts), so we do not retry them every screen.
        for (final uid in fresh) {
          _resolvedUids.add(uid);
        }
        // Publish display name + avatar first, then names last: listeners
        // subscribe to [resolvedNames], and ValueNotifier fires synchronously,
        // so it must be the final write for a repaint to see all three maps.
        resolvedDisplayNames.value = nextDisplay;
        resolvedAvatars.value = nextAvatars;
        resolvedNames.value = nextNames;
      }
    } catch (e) {
      AppLog.d('resolveUsernames: $e');
    } finally {
      _resolveInFlight.removeAll(fresh);
    }
  }

  /// Seeds the resolver caches from already-fetched search matches, so a
  /// search row's name and picture render immediately instead of waiting
  /// for a separate `resolve_usernames` round-trip (which the search page
  /// never triggered — its rows fell back to initial-only avatars).
  /// Publish order mirrors [resolveUsernames]: names notifier last.
  static void seedResolvedMatches(Iterable<DizzyUserMatch> matches) {
    final nextNames = Map<String, String>.from(resolvedNames.value);
    final nextDisplay = Map<String, String>.from(resolvedDisplayNames.value);
    final nextAvatars = Map<String, String>.from(resolvedAvatars.value);
    var changed = false;
    for (final m in matches) {
      if (m.userId.isEmpty) continue;
      if (m.username.isNotEmpty && nextNames[m.userId] != m.username) {
        nextNames[m.userId] = m.username;
        changed = true;
      }
      if (m.displayName.isNotEmpty &&
          nextDisplay[m.userId] != m.displayName) {
        nextDisplay[m.userId] = m.displayName;
        changed = true;
      }
      final avatar = m.avatarUrl?.trim() ?? '';
      if (avatar.isNotEmpty && nextAvatars[m.userId] != avatar) {
        nextAvatars[m.userId] = avatar;
        changed = true;
      }
    }
    if (!changed) return;
    resolvedDisplayNames.value = nextDisplay;
    resolvedAvatars.value = nextAvatars;
    resolvedNames.value = nextNames;
  }

  /// Best-effort display name for a uid — profile display name, then the
  /// resolved @username, then a neutral human label while the resolver has
  /// no answer.
  ///
  /// Never returns a raw id or a `friend_<uid>` placeholder: those read as
  /// machine noise to a non-technical user, and the uid is not ours to
  /// surface. The resolver fills the real name in on the next repaint.
  static String displayNameFor(String uid) {
    if (uid.isEmpty) return 'Dizzy member';
    final display = resolvedDisplayNames.value[uid];
    if (display != null && display.isNotEmpty) return display;
    final name = resolvedNames.value[uid];
    if (name != null && name.isNotEmpty) return name;
    if (CloudClient.isReady && CloudClient.db.auth.currentUser?.id == uid) {
      return 'You';
    }
    return 'Dizzy member';
  }

  /// Storage-path → signed-URL cache for cross-device avatars
  /// (`social_profiles.avatar_path` in the private `avatars` bucket).
  /// Keyed by path: a new upload is a new path, so entries never go stale.
  static final ValueNotifier<Map<String, String>> signedAvatars =
      ValueNotifier<Map<String, String>>(const {});

  /// Test seam: replaces the real signer in widget/unit tests.
  static Future<String?> Function(String path)? avatarSignerForTest;

  static bool isAvatarStoragePath(String? raw) {
    final v = raw?.trim() ?? '';
    return v.isNotEmpty &&
        !v.startsWith('http://') &&
        !v.startsWith('https://') &&
        v.contains('/');
  }

  /// Resolves a resolver-cache avatar value to something renderable:
  /// http(s) passes through, a storage path is signed (1 h) and cached,
  /// preset tokens return null (callers render them as monograms).
  static Future<String?> signedAvatarUrl(String? raw) async {
    final v = raw?.trim() ?? '';
    if (v.isEmpty) return null;
    if (v.startsWith('http://') || v.startsWith('https://')) return v;
    if (!isAvatarStoragePath(v)) return null;
    final cached = signedAvatars.value[v];
    if (cached != null) return cached;
    final signer =
        avatarSignerForTest ??
        (path) => MediaUploadService.signedUrl('avatars', path);
    final url = await signer(v);
    if (url == null || url.isEmpty) return null;
    signedAvatars.value = {...signedAvatars.value, v: url};
    return url;
  }

  /// Synchronous cache peek for widgets that already resolved this path.
  static String? cachedSignedAvatar(String? raw) {
    final v = raw?.trim() ?? '';
    if (v.startsWith('http://') || v.startsWith('https://')) return v;
    return signedAvatars.value[v];
  }

  /// Resolved avatar URL for a uid, or null while it is unknown. Callers
  /// fall back to an initial-letter circle.
  static String? avatarFor(String uid) {
    if (uid.isEmpty) return null;
    final url = resolvedAvatars.value[uid]?.trim() ?? '';
    return url.isEmpty ? null : url;
  }

  /// Resolved @handle for a uid, or '' while unknown. Rows that render the
  /// handle with an '@' prefix use this so a free-text display name never
  /// turns into "@Chandan Kumar".
  static String usernameFor(String uid) {
    if (uid.isEmpty) return '';
    return resolvedNames.value[uid] ?? '';
  }

  // ── Thread history (DM real-data wiring) ───────────────────────

  /// Loads the latest messages of a thread, oldest first. The DM page
  /// previously showed only a hardcoded sample; this is the real read.
  /// [before] is a keyset cursor: pass the oldest loaded message's
  /// `createdAt` to fetch the previous page (100x D8, 50 per page).
  static Future<List<DizzyDirectMessage>> loadThreadMessages(
    String threadId, {
    int limit = 50,
    DateTime? before,
  }) async {
    if (!CloudClient.isReady || threadId.isEmpty) return const [];
    try {
      var query = CloudClient.db
          .from('dm_messages')
          .select()
          .eq('thread_id', threadId);
      if (before != null) {
        query = query.lt('created_at', before.toUtc().toIso8601String());
      }
      final res = await query
          .order('created_at', ascending: false)
          .limit(limit);
      final rows = res
          .map((e) => DizzyDirectMessage.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      return rows.reversed.toList();
    } catch (e) {
      AppLog.d('loadThreadMessages: $e');
      return const [];
    }
  }

  /// Generates a deterministic thread ID between two user IDs.
  static String getThreadId(String u1, String u2) {
    final sorted = [u1, u2]..sort();
    return 'dm:${sorted[0]}_${sorted[1]}';
  }

  /// Sends a direct message with idempotency UUID and rate-limit guard.
  static Future<bool> sendDirectMessage({
    required String recipientUid,
    required String body,
    String kind = 'text',
    String? mediaRef,
    String? replyToId,
    String? replyPreview,
    Map<String, dynamic>? mediaMeta,
  }) async {
    if (!CloudClient.isReady) return false;
    final myUid = CloudClient.db.auth.currentUser?.id;
    if (myUid == null) return false;

    final threadId = getThreadId(myUid, recipientUid);
    final clientMsgId = const Uuid().v4();

    try {
      // Ensure thread exists. Never rewrite an existing row: the upsert used
      // to flip the user1/user2 orientation to whoever sent last.
      await CloudClient.db.from('dm_threads').upsert({
        'thread_id': threadId,
        'user1_id': myUid,
        'user2_id': recipientUid,
      }, onConflict: 'thread_id', ignoreDuplicates: true);

      // Phase 4: throttled send RPC (20261212) when the flag is on. A hard
      // refusal (rate_limited / blocked) returns false with NO direct-insert
      // fallback — falling back would bypass the throttle. Null (RPC
      // missing on an old schema) falls through to the direct insert below.
      if (ChatV2.enabled) {
        final rpcResult = await ChatV2.trySendDmRpc(
          threadId: threadId,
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

      // Insert message with client_msg_id idempotency. Reply columns only
      // exist after the Phase 2 migration: if they do not, retry without
      // them so a new client on an old schema still sends (100x §9.1).
      final payload = <String, dynamic>{
        'thread_id': threadId,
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
        await CloudClient.db.from('dm_messages').insert(payload);
      } catch (e) {
        final hasReply = replyToId != null && replyToId.isNotEmpty;
        if (!hasReply && mediaMeta == null) rethrow;
        payload.remove('reply_to_id');
        payload.remove('reply_preview');
        payload.remove('media_meta');
        await CloudClient.db.from('dm_messages').insert(payload);
      }

      return true;
    } catch (e) {
      AppLog.d('sendDirectMessage: $e');
      unawaited(
        AppErrorLog.log(
          code: 'dm_send',
          screen: 'social',
          detail: 'insert_failed',
        ),
      );
      return false;
    }
  }

  /// Subscribes to real-time messages for a conversation thread.
  ///
  /// INSERT was the only event Phase 1 handled. Phase 2 adds UPDATE (edit and
  /// tombstone) and DELETE, so a peer's edit/delete lands without a reload.
  static RealtimeChannel subscribeToThread(
    String threadId, {
    required void Function(DizzyDirectMessage message) onMessage,
    void Function(DizzyDirectMessage message)? onUpdate,
    void Function(String messageId)? onDelete,
  }) {
    var channel = CloudClient.db
        .channel('public:dm_messages:thread_$threadId')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'dm_messages',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'thread_id',
            value: threadId,
          ),
          callback: (payload) {
            final row = payload.newRecord;
            if (row.isNotEmpty) {
              onMessage(DizzyDirectMessage.fromJson(row));
            }
          },
        );
    if (onUpdate != null) {
      channel = channel.onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'dm_messages',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'thread_id',
          value: threadId,
        ),
        callback: (payload) {
          final row = payload.newRecord;
          if (row.isNotEmpty) {
            onUpdate(DizzyDirectMessage.fromJson(row));
          }
        },
      );
    }
    if (onDelete != null) {
      channel = channel.onPostgresChanges(
        event: PostgresChangeEvent.delete,
        schema: 'public',
        table: 'dm_messages',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'thread_id',
          value: threadId,
        ),
        callback: (payload) {
          final id = payload.oldRecord['id']?.toString() ?? '';
          if (id.isNotEmpty) onDelete(id);
        },
      );
    }
    return channel.subscribe();
  }
}
