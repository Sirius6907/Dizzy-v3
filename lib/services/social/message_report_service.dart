import '../cloud/cloud_client.dart';
import '../errors/app_log.dart';

/// Phase 4 (100x P6) — report a message/user into the existing ledger.
///
/// `user_reports` already exists with RLS (`reporter_id = auth.uid()`), a
/// 3–500 character reason and a JSON `context` that deliberately carries
/// references only — never message bodies.
abstract final class MessageReportService {
  static const List<String> reasons = [
    'Harassment or bullying',
    'Spam or scam',
    'Inappropriate content',
    'Something else',
  ];

  static Future<bool> reportUser({
    required String targetUid,
    required String reason,
    String source = 'chat',
    String? threadId,
  }) async {
    if (!CloudClient.isReady) return false;
    final uid = CloudClient.db.auth.currentUser?.id;
    if (uid == null || targetUid.isEmpty || targetUid == uid) return false;
    final clean = reason.trim();
    if (clean.length < 3) return false;
    try {
      await CloudClient.db.from('user_reports').insert({
        'reporter_id': uid,
        'target_id': targetUid,
        'reason': clean.length > 500 ? clean.substring(0, 500) : clean,
        'context': {
          'source': source,
          if (threadId != null && threadId.isNotEmpty) 'thread_id': threadId,
        },
      });
      return true;
    } catch (e) {
      AppLog.d('MessageReportService.reportUser: $e');
      return false;
    }
  }
}
