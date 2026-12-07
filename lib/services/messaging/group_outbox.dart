import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dm_outbox.dart';

/// Phase 3 completion — group outbox, the DM outbox pattern applied to
/// groups: persisted before the network attempt, retried with backoff,
/// never silently dropped. Carries kind/media so image/voice/GIF sends
/// queue exactly like text.
class GroupOutboxEntry {
  const GroupOutboxEntry({
    required this.id,
    required this.groupId,
    required this.body,
    required this.createdAtMs,
    this.kind = 'text',
    this.mediaPath,
    this.metaJson,
    this.replyToId,
    this.replyPreview,
    this.attempts = 0,
    this.lastAttemptMs = 0,
  });

  final String id;
  final String groupId;
  final String body;
  final int createdAtMs;
  final String kind;
  final String? mediaPath;
  final String? metaJson;
  final String? replyToId;
  final String? replyPreview;
  final int attempts;
  final int lastAttemptMs;

  Map<String, dynamic> toJson() => {
    'id': id,
    'g': groupId,
    'body': body,
    'ts': createdAtMs,
    'kind': kind,
    'media': mediaPath,
    'meta': metaJson,
    'reply': replyToId,
    'replyText': replyPreview,
    'attempts': attempts,
    'last': lastAttemptMs,
  };

  static GroupOutboxEntry fromJson(Map<String, dynamic> j) => GroupOutboxEntry(
    id: j['id'] as String? ?? '',
    groupId: j['g'] as String? ?? '',
    body: j['body'] as String? ?? '',
    createdAtMs: (j['ts'] as num?)?.toInt() ?? 0,
    kind: (j['kind'] as String?)?.trim().isNotEmpty == true
        ? j['kind'] as String
        : 'text',
    mediaPath: (j['media'] as String?)?.trim().isNotEmpty == true
        ? j['media'] as String
        : null,
    metaJson: (j['meta'] as String?)?.trim().isNotEmpty == true
        ? j['meta'] as String
        : null,
    replyToId: j['reply'] as String?,
    replyPreview: j['replyText'] as String?,
    attempts: (j['attempts'] as num?)?.toInt() ?? 0,
    lastAttemptMs: (j['last'] as num?)?.toInt() ?? 0,
  );

  GroupOutboxEntry copyWith({int? attempts, int? lastAttemptMs}) =>
      GroupOutboxEntry(
        id: id,
        groupId: groupId,
        body: body,
        createdAtMs: createdAtMs,
        kind: kind,
        mediaPath: mediaPath,
        metaJson: metaJson,
        replyToId: replyToId,
        replyPreview: replyPreview,
        attempts: attempts ?? this.attempts,
        lastAttemptMs: lastAttemptMs ?? this.lastAttemptMs,
      );
}

class GroupOutbox {
  GroupOutbox._();

  static const String kPrefsKey = 'group_outbox_v1';
  static const int maxBackoffMs = 5 * 60 * 1000;
  static const int maxAttempts = 12;

  static final ValueNotifier<List<GroupOutboxEntry>> entries =
      ValueNotifier<List<GroupOutboxEntry>>(const []);
  static final Random _rng = Random();
  static bool _loaded = false;
  static Timer? _scheduler;

  static int backoffMs(int attempts, {int? jitterSample}) =>
      DmOutbox.backoffMs(attempts, jitterSample: jitterSample);

  static bool isExhausted(GroupOutboxEntry e) => e.attempts >= maxAttempts;

  static bool isDue(GroupOutboxEntry e, int nowMs) {
    if (isExhausted(e)) return false;
    if (e.lastAttemptMs <= 0) return true;
    return nowMs - e.lastAttemptMs >= backoffMs(e.attempts);
  }

  static List<GroupOutboxEntry> forGroup(
    Iterable<GroupOutboxEntry> list,
    String groupId,
  ) {
    final out = list.where((e) => e.groupId == groupId).toList()
      ..sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
    return out;
  }

  static String encode(List<GroupOutboxEntry> list) =>
      jsonEncode(list.map((e) => e.toJson()).toList());

  static List<GroupOutboxEntry> decode(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final v = jsonDecode(raw);
      if (v is! List) return const [];
      return v
          .whereType<Map<String, dynamic>>()
          .map(GroupOutboxEntry.fromJson)
          .where((e) => e.id.isNotEmpty && e.groupId.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  @visibleForTesting
  static void resetMemory() {
    entries.value = const [];
    _loaded = false;
  }

  static Future<void> load() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      entries.value = decode(prefs.getString(kPrefsKey));
      _loaded = true;
    } catch (_) {
      // Fail-soft (e.g. no plugin in tests): stay unloaded so a later
      // call retries once the platform channel exists.
    }
  }

  static Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kPrefsKey, encode(entries.value));
  }

  static String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}-'
      '${_rng.nextInt(0x7fffffff).toString()}';

  static Future<GroupOutboxEntry> enqueue({
    required String groupId,
    required String body,
    String kind = 'text',
    String? mediaPath,
    String? metaJson,
    String? replyToId,
    String? replyPreview,
  }) async {
    await load();
    final entry = GroupOutboxEntry(
      id: _newId(),
      groupId: groupId,
      body: body,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      kind: kind,
      mediaPath: mediaPath,
      metaJson: metaJson,
      replyToId: replyToId,
      replyPreview: replyPreview,
    );
    entries.value = [...entries.value, entry];
    await _persist();
    return entry;
  }

  static Future<void> markSent(String id) async {
    await load();
    if (entries.value.any((e) => e.id == id)) {
      entries.value = entries.value.where((e) => e.id != id).toList();
      await _persist();
    }
  }

  static Future<void> recordFailure(String id, {int? nowMs}) async {
    await load();
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    final next = <GroupOutboxEntry>[];
    for (final e in entries.value) {
      if (e.id == id) {
        next.add(e.copyWith(attempts: e.attempts + 1, lastAttemptMs: now));
        changed = true;
      } else {
        next.add(e);
      }
    }
    if (changed) {
      entries.value = next;
      await _persist();
    }
  }

  static Future<void> remove(String id) async {
    await load();
    if (entries.value.any((e) => e.id == id)) {
      entries.value = entries.value.where((e) => e.id != id).toList();
      await _persist();
    }
  }

  static Future<int> flush({
    required Future<bool> Function(GroupOutboxEntry entry) send,
    int? nowMs,
  }) async {
    await load();
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    var sent = 0;
    for (final e in List.of(entries.value)) {
      if (!isDue(e, now)) continue;
      var ok = false;
      try {
        ok = await send(e);
      } catch (_) {
        ok = false;
      }
      if (ok) {
        await markSent(e.id);
        sent++;
      } else {
        await recordFailure(e.id);
      }
    }
    return sent;
  }

  static void startScheduler(
    Future<bool> Function(GroupOutboxEntry entry) send, {
    Duration every = const Duration(seconds: 45),
  }) {
    _scheduler ??= Timer.periodic(every, (_) {
      unawaited(flush(send: send));
    });
  }

  static void stopScheduler() {
    _scheduler?.cancel();
    _scheduler = null;
  }
}
