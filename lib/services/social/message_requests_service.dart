import '../cloud/cloud_client.dart';
import '../errors/app_log.dart';
import 'dizzy_friend_service.dart';

/// One pending DM request (`dm_requests` row).
class MessageRequest {
  const MessageRequest({
    required this.threadId,
    required this.requesterId,
    required this.recipientId,
    required this.state,
    required this.createdAt,
  });

  final String threadId;
  final String requesterId;
  final String recipientId;
  final String state;
  final DateTime createdAt;

  factory MessageRequest.fromJson(Map<String, dynamic> json) => MessageRequest(
    threadId: json['thread_id']?.toString() ?? '',
    requesterId: json['requester_id']?.toString() ?? '',
    recipientId: json['recipient_id']?.toString() ?? '',
    state: json['state']?.toString() ?? 'pending',
    createdAt:
        DateTime.tryParse(json['created_at']?.toString() ?? '') ??
        DateTime.now(),
  );

  /// The other person from my side of the row.
  String peerFor(String myUid) =>
      requesterId == myUid ? recipientId : requesterId;
}

/// Phase 4 (100x P6) — the queue the Phase 2 `dm_request_guard` fills.
///
/// The client never inserts here: a non-friend DM creates the row in the
/// database. This service only reads my requests and lets the recipient
/// accept / delete them (the only UPDATE policy that exists).
abstract final class MessageRequestsService {
  static String? get _uid => CloudClient.isReady
      ? CloudClient.db.auth.currentUser?.id
      : null;

  /// Pending requests addressed to me, newest first. `[]` on old schema.
  static Future<List<MessageRequest>> loadIncoming() async {
    final uid = _uid;
    if (uid == null) return const [];
    try {
      final rows = await CloudClient.db
          .from('dm_requests')
          .select()
          .eq('recipient_id', uid)
          .eq('state', 'pending')
          .order('created_at', ascending: false)
          .limit(50);
      return (rows as List)
          .map(
            (e) => MessageRequest.fromJson(Map<String, dynamic>.from(e as Map)),
          )
          .toList();
    } catch (e) {
      AppLog.d('MessageRequestsService.loadIncoming: $e');
      return const [];
    }
  }

  /// Block the requester: mark the request blocked, then apply the real
  /// friendship block so DMs stop at the Phase 2 trigger too.
  static Future<bool> blockRequest(String threadId, String requesterId) async {
    final ok = await setState(threadId, 'blocked');
    if (!ok) return false;
    return DizzyFriendService.blockUser(requesterId);
  }

  /// Accept / delete. The RLS policy only allows the recipient to update.
  static Future<bool> setState(String threadId, String state) async {
    if (!CloudClient.isReady || threadId.isEmpty) return false;
    try {
      await CloudClient.db
          .from('dm_requests')
          .update({'state': state})
          .eq('thread_id', threadId);
      return true;
    } catch (e) {
      AppLog.d('MessageRequestsService.setState: $e');
      return false;
    }
  }
}
