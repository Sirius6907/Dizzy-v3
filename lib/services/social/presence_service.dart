import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../cloud/cloud_client.dart';
import '../heartbeat/heartbeat_service.dart';
import '../errors/app_log.dart';

/// Phase 1 (100x plan P3) — ephemeral chat presence + typing.
///
/// Everything here is Realtime **Broadcast** on one channel per
/// conversation: zero rows, zero IOPS, nothing survives the page. The
/// durable background truth (`devices.last_seen_at` from HeartbeatService)
/// is intentionally NOT read here — that table is owner-only RLS, so a
/// peer's last-seen cannot be read client-side without a security-definer
/// RPC, which belongs to the migration phase (100x P2). Until then the
/// header tells the foreground truth only: typing, or "active now" while
/// the peer is in this very conversation. Silence reads as Offline, never
/// as a fake Online.
///
/// Privacy follows the heartbeat consent flag: consent OFF means this
/// device broadcasts nothing (no typing, no pings), exactly like beats.
///
/// Typing self-expires after 3 s of silence on the receiving side, so a
/// killed app can never leave a stuck "typing..." behind.
class ChatEphemeralPresence {
  ChatEphemeralPresence({required this.channelName, required this.myUid});

  final String channelName;
  final String myUid;

  /// Someone (in a DM, the peer) is typing right now.
  final ValueNotifier<bool> peerTyping = ValueNotifier<bool>(false);

  /// Last foreground ping from anyone else on this channel (DM: the peer).
  final ValueNotifier<DateTime?> peerLastPing = ValueNotifier<DateTime?>(null);

  /// Durable "Seen" echoed over Broadcast (100x D3 instant path). The cold
  /// start value comes from `dm_thread_receipts`; this is the live overlay.
  final ValueNotifier<DateTime?> peerSeen = ValueNotifier<DateTime?>(null);

  /// Uids currently typing (group conversations; DM mirrors into
  /// [peerTyping] as well).
  final ValueNotifier<Set<String>> typingUids =
      ValueNotifier<Set<String>>(const {});

  static const Duration typingWindow = Duration(seconds: 3);
  static const Duration pingInterval = Duration(seconds: 20);

  RealtimeChannel? _channel;
  Timer? _pingTimer;
  Timer? _expiryTimer;
  final Map<String, DateTime> _typingExpiry = <String, DateTime>{};
  int _lastTypingSentMs = 0;
  bool _typingSent = false;
  bool _disposed = false;
  int _lastSeenSentMs = 0;

  bool get _allowed => HeartbeatService.instance.consent;

  void start() {
    if (_channel != null || _disposed || myUid.isEmpty) return;
    if (!CloudClient.isReady) return;
    _channel = CloudClient.db
        .channel(channelName)
        .onBroadcast(event: 'typing', callback: _onTyping)
        .onBroadcast(event: 'ping', callback: _onPing)
        .onBroadcast(event: 'seen', callback: _onSeen)
        .subscribe();
    _pingTimer = Timer.periodic(pingInterval, (_) => _sendPing());
    // First ping shortly after subscribe so the peer's header can light up
    // without waiting a full interval; the periodic timer covers the rest.
    Timer(const Duration(milliseconds: 900), _sendPing);
    _expiryTimer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => _pruneTyping(),
    );
  }

  void _onPing(Map<String, dynamic> payload) {
    final uid = payload['uid']?.toString() ?? '';
    if (uid.isEmpty || uid == myUid) return;
    peerLastPing.value = DateTime.now();
  }

  void _onSeen(Map<String, dynamic> payload) {
    final uid = payload['uid']?.toString() ?? '';
    if (uid.isEmpty || uid == myUid) return;
    final at = DateTime.tryParse(payload['at']?.toString() ?? '');
    if (at == null) return;
    final current = peerSeen.value;
    if (current == null || at.isAfter(current)) peerSeen.value = at;
  }

  /// Tells the peer this conversation was read. Throttled to one event per
  /// second; never throws and never blocks the UI.
  void sendSeen(DateTime at) {
    if (_disposed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastSeenSentMs < 1000) return;
    _lastSeenSentMs = now;
    _send('seen', <String, dynamic>{
      'uid': myUid,
      'at': at.toUtc().toIso8601String(),
    });
  }

  void _onTyping(Map<String, dynamic> payload) {
    final uid = payload['uid']?.toString() ?? '';
    if (uid.isEmpty || uid == myUid) return;
    final typing = payload['typing'] == true;
    if (typing) {
      _typingExpiry[uid] = DateTime.now().add(typingWindow);
    } else {
      _typingExpiry.remove(uid);
    }
    _publishTyping();
  }

  void _pruneTyping() {
    if (_typingExpiry.isEmpty) return;
    final now = DateTime.now();
    _typingExpiry.removeWhere((_, at) => !at.isAfter(now));
    _publishTyping();
  }

  void _publishTyping() {
    final next = Set<String>.unmodifiable(_typingExpiry.keys);
    if (next.length == typingUids.value.length &&
        next.containsAll(typingUids.value)) {
      return;
    }
    typingUids.value = next;
    peerTyping.value = next.isNotEmpty;
  }

  /// Throttled to one typing event per 2 s while composing; stopping is
  /// always immediate (send/blur) so the peer never waits out the window.
  void setTyping(bool on) {
    if (_disposed) return;
    if (on && !_allowed) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (on && _typingSent && now - _lastTypingSentMs < 2000) return;
    if (!on && !_typingSent) return;
    _typingSent = on;
    _lastTypingSentMs = now;
    _send('typing', <String, dynamic>{'uid': myUid, 'typing': on});
  }

  void stopTyping() => setTyping(false);

  void _sendPing() {
    if (_disposed || !_allowed) return;
    _send('ping', <String, dynamic>{'uid': myUid});
  }

  void _send(String event, Map<String, dynamic> payload) {
    final channel = _channel;
    if (channel == null || !CloudClient.isReady) return;
    unawaited(() async {
      try {
        await channel.sendBroadcastMessage(event: event, payload: payload);
      } catch (e) {
        AppLog.d('[ChatPresence] $event failed (soft): $e');
      }
    }());
  }

  Future<void> dispose() async {
    _disposed = true;
    _pingTimer?.cancel();
    _expiryTimer?.cancel();
    if (_typingSent) {
      _typingSent = false;
      _send('typing', <String, dynamic>{'uid': myUid, 'typing': false});
    }
    final channel = _channel;
    _channel = null;
    if (channel != null && CloudClient.isReady) {
      try {
        await CloudClient.db.removeChannel(channel);
      } catch (_) {
        // Channel teardown is best-effort; the socket owns the corpse.
      }
    }
    peerTyping.dispose();
    peerLastPing.dispose();
    peerSeen.dispose();
    typingUids.dispose();
  }
}
