import '../errors/app_error_log.dart';

/// P7 (v1.3.8): the closed set of playback-failure reasons written to a
/// `play` event's `meta`. Snake_case so the admin dashboard can group them
/// without parsing free text.
enum PlaybackFailReason {
  timeout('timeout'),
  probeFail('probe_fail'),
  gateReject('gate_reject'),
  loadError('load_error'),
  drm('drm'),
  userCancel('user_cancel'),
  noSource('no_source');

  const PlaybackFailReason(this.wire);

  final String wire;
}

/// Builders for the three playback event shapes in v1.3.8 P7.
///
/// Pure functions: every map is JSON-safe and privacy-safe by construction.
/// Contract: `meta` never carries a URL, magnet, infohash, hostname or path.
/// Source and addon labels are reduced to `[a-z0-9 _-]`; anything URL-shaped
/// becomes `unknown` instead of being partially stripped.
class PlaybackTelemetry {
  const PlaybackTelemetry._();

  static const maxLabel = 40;

  /// Anything that looks like it could carry a location. A label that matches
  /// this is discarded whole - partial stripping can still leak a hostname.
  static final RegExp _urlish = RegExp(
    r'(https?:|www\.|magnet:|/|\\|:)',
    caseSensitive: false,
  );
  static final RegExp _notLabel = RegExp(r'[^a-z0-9 _-]');
  static final RegExp _runsOfSpace = RegExp(r' {2,}');

  /// Short, lowercase, location-free label for `source` / `addon`.
  static String label(String raw) {
    final v = raw.trim().toLowerCase();
    if (v.isEmpty || _urlish.hasMatch(v)) return 'unknown';
    final cleaned = v
        .replaceAll(_notLabel, ' ')
        .replaceAll(_runsOfSpace, ' ')
        .trim();
    if (cleaned.isEmpty) return 'unknown';
    return cleaned.length > maxLabel
        ? cleaned.substring(0, maxLabel).trim()
        : cleaned;
  }

  /// Shape 1: playback reached a real first frame.
  static Map<String, dynamic> successMeta({
    required String source,
    required String addon,
    required int firstFrameMs,
    int? episode,
  }) {
    return <String, dynamic>{
      'source': label(source),
      'addon': label(addon),
      'ok': true,
      'first_frame_ms': firstFrameMs < 0 ? 0 : firstFrameMs,
      if (episode != null && episode > 0) 'ep': episode,
    };
  }

  /// Shape 2: one source failed and playback is moving on.
  static Map<String, dynamic> failureMeta({
    required String source,
    required String addon,
    required PlaybackFailReason reason,
  }) {
    return <String, dynamic>{
      'source': label(source),
      'addon': label(addon),
      'ok': false,
      'reason': reason.wire,
    };
  }

  /// Shape 3: no source is left. `reason` is `no_source` or one of the closed
  /// failure reasons when a specific cause ended the chain.
  static Map<String, dynamic> terminalMeta({
    required PlaybackFailReason reason,
    required int attempts,
    required int sourceCount,
  }) {
    return <String, dynamic>{
      'ok': false,
      'reason': reason.wire,
      'attempts': attempts < 0 ? 0 : attempts,
      'source_count': sourceCount < 0 ? 0 : sourceCount,
    };
  }

  /// Maps the player's internal failover reason strings onto the closed enum.
  static PlaybackFailReason reasonFromFailover(String reason) {
    final r = reason.toLowerCase();
    if (r.contains('drm')) return PlaybackFailReason.drm;
    if (r.contains('gate')) return PlaybackFailReason.gateReject;
    if (r.contains('cancel')) return PlaybackFailReason.userCancel;
    if (r.contains('probe')) return PlaybackFailReason.probeFail;
    if (r.contains('timeout') ||
        r.contains('stall') ||
        r.contains('starved')) {
      return PlaybackFailReason.timeout;
    }
    return PlaybackFailReason.loadError;
  }

  /// Reports the terminal failure through the existing error path. The
  /// `detail` is the reason enum, never free text.
  static Future<void> reportTerminalFailure(PlaybackFailReason reason) {
    return AppErrorLog.log(
      code: 'playback_failed',
      screen: 'player',
      detail: reason.wire,
    );
  }
}
