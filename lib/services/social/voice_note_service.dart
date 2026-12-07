import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../errors/app_log.dart';

/// `0:07` / `1:05` for voice-note durations.
String formatVoiceDuration(int ms) {
  final totalSeconds = (ms / 1000).round();
  final minutes = totalSeconds ~/ 60;
  final seconds = totalSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// Phase 3 (100x P4) — voice notes via the `record` plugin.
///
/// One recorder at a time, mono AAC (.m4a) at 64kbps: a 60-second note is
/// ~0.5MB, far under the chat media cap. Amplitude is exposed for the
/// waveform in the recording bar. Everything fail-soft: a missing mic
/// permission or a platform without recording returns null/false and the
/// composer simply carries on.
abstract final class VoiceNoteService {
  static const int maxDurationMs = 60 * 1000;

  static AudioRecorder? _recorder;
  static DateTime? _startedAt;
  static String? _currentPath;

  static AudioRecorder _ensureRecorder() => _recorder ??= AudioRecorder();

  static Future<bool> hasPermission() async {
    try {
      return await _ensureRecorder().hasPermission();
    } catch (e) {
      AppLog.d('VoiceNoteService.hasPermission: $e');
      return false;
    }
  }

  /// Starts recording into a temp .m4a file. Null when not permitted or
  /// the platform refuses.
  static Future<String?> startRecording() async {
    try {
      final recorder = _ensureRecorder();
      if (!await recorder.hasPermission()) return null;
      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: 64000,
          sampleRate: 44100,
          numChannels: 1,
        ),
        path: path,
      );
      _startedAt = DateTime.now();
      _currentPath = path;
      return path;
    } catch (e) {
      AppLog.d('VoiceNoteService.startRecording: $e');
      return null;
    }
  }

  /// Normalized 0..1 amplitude stream for the recording waveform.
  static Stream<double> amplitudeStream() {
    final recorder = _recorder;
    if (recorder == null) return const Stream<double>.empty();
    return recorder
        .onAmplitudeChanged(const Duration(milliseconds: 200))
        .map((a) => ((a.current + 60) / 60).clamp(0.0, 1.0));
  }

  /// Stops and returns the file path + measured duration.
  static Future<({String path, int durationMs})?> stopRecording() async {
    final recorder = _recorder;
    if (recorder == null) return null;
    try {
      final path = await recorder.stop();
      final durationMs =
          _startedAt == null
              ? 0
              : DateTime.now().difference(_startedAt!).inMilliseconds;
      await _release();
      final resolved = path ?? _currentPath;
      if (resolved == null) return null;
      return (path: resolved, durationMs: durationMs);
    } catch (e) {
      AppLog.d('VoiceNoteService.stopRecording: $e');
      await _release();
      return null;
    }
  }

  static Future<void> cancelRecording() async {
    final recorder = _recorder;
    if (recorder != null) {
      try {
        await recorder.cancel();
      } catch (_) {}
    }
    await _release();
  }

  static Future<void> _release() async {
    final recorder = _recorder;
    _recorder = null;
    _startedAt = null;
    _currentPath = null;
    if (recorder != null) {
      try {
        await recorder.dispose();
      } catch (_) {}
    }
  }

  static int clampDurationMs(int ms) =>
      ms.clamp(0, maxDurationMs).toInt();

  /// Reads a finished recording's bytes (null when the file vanished).
  static Future<Uint8List?> readBytes(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return await file.readAsBytes();
    } catch (e) {
      AppLog.d('VoiceNoteService.readBytes: $e');
      return null;
    }
  }
}
