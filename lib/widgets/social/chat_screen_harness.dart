import 'package:flutter/foundation.dart';

import 'package:dizzy/services/social/chat_v2_service.dart';
import 'package:dizzy/services/social/dizzy_group_service.dart';
import 'package:dizzy/services/social/dizzy_social_service.dart';

/// Test seams for the chat screens. The real screens talk to Supabase static
/// services; a widget test has no backend, no session and no realtime socket.
/// These objects let a test inject the exact state a live server would have
/// pushed, without weakening any production branch (all defaults are null and
/// the screen falls back to the real service).
class DmScreenHarness {
  const DmScreenHarness({
    this.myUid = 'me',
    this.messages = const [],
    this.peerReadAt,
    this.mutedUntil,
    this.reactions = const {},
    this.peerSeen,
    this.realtimeEvents,
    this.sendReply,
    this.edit,
    this.remove,
    this.toggleReaction,
    this.setMuted,
  });

  /// The signed-in user's id. `DizzyFriendService.myUid` is null offline.
  final String myUid;

  /// Thread history, oldest first.
  final List<DizzyDirectMessage> messages;

  /// Cold-start `dm_thread_receipts` result for the peer.
  final DateTime? peerReadAt;

  /// `dm_thread_state.muted_until` for this user.
  final DateTime? mutedUntil;

  /// `message_id -> dm_message_reactions rows`.
  final Map<String, List<ChatReaction>> reactions;

  /// The Broadcast `seen` overlay (the live path).
  final ValueListenable<DateTime?>? peerSeen;

  /// Realtime INSERT / UPDATE / DELETE events.
  final Stream<DmRealtimeEvent>? realtimeEvents;

  final Future<bool> Function({
    required String body,
    String? replyToId,
    String? replyPreview,
  })? sendReply;
  final Future<bool> Function(String messageId, String body)? edit;
  final Future<bool> Function(String messageId)? remove;
  final Future<bool?> Function({
    required String messageId,
    required String emoji,
    required bool mine,
  })? toggleReaction;
  final Future<bool> Function(DateTime? until)? setMuted;
}

class DmRealtimeEvent {
  const DmRealtimeEvent.insert(DizzyDirectMessage message)
    : inserted = message,
      updated = null,
      deletedId = null;
  const DmRealtimeEvent.update(DizzyDirectMessage message)
    : inserted = null,
      updated = message,
      deletedId = null;
  const DmRealtimeEvent.delete(String id)
    : inserted = null,
      updated = null,
      deletedId = id;

  final DizzyDirectMessage? inserted;
  final DizzyDirectMessage? updated;
  final String? deletedId;
}

class GroupScreenHarness {
  const GroupScreenHarness({
    this.myUid = 'me',
    this.messages = const [],
    this.mutedUntil,
    this.reactions = const {},
    this.realtimeEvents,
    this.sendReply,
    this.edit,
    this.remove,
    this.toggleReaction,
    this.setMuted,
  });

  final String myUid;
  final List<DizzyGroupMessage> messages;
  final DateTime? mutedUntil;
  final Map<String, List<ChatReaction>> reactions;
  final Stream<GroupRealtimeEvent>? realtimeEvents;

  final Future<bool> Function({
    required String body,
    String? replyToId,
    String? replyPreview,
  })? sendReply;
  final Future<bool> Function(String messageId, String body)? edit;
  final Future<bool> Function(String messageId)? remove;
  final Future<bool?> Function({
    required String messageId,
    required String emoji,
    required bool mine,
  })? toggleReaction;
  final Future<bool> Function(DateTime? until)? setMuted;
}

class GroupRealtimeEvent {
  const GroupRealtimeEvent.insert(DizzyGroupMessage message)
    : inserted = message,
      updated = null,
      deletedId = null;
  const GroupRealtimeEvent.update(DizzyGroupMessage message)
    : inserted = null,
      updated = message,
      deletedId = null;
  const GroupRealtimeEvent.delete(String id)
    : inserted = null,
      updated = null,
      deletedId = id;

  final DizzyGroupMessage? inserted;
  final DizzyGroupMessage? updated;
  final String? deletedId;
}
