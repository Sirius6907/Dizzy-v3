import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:dizzy/services/taste/playback_telemetry.dart';

void main() {
  group('P7 playback telemetry', () {
    test('success shape carries source, addon, ok and first frame', () {
      final meta = PlaybackTelemetry.successMeta(
        source: 'RiveStream HLS',
        addon: 'rivestream',
        firstFrameMs: 840,
      );
      expect(meta['source'], 'rivestream hls');
      expect(meta['addon'], 'rivestream');
      expect(meta['ok'], isTrue);
      expect(meta['first_frame_ms'], 840);
      expect(meta.containsKey('ep'), isFalse);
    });

    test('success shape adds ep only for a real episode number', () {
      expect(
        PlaybackTelemetry.successMeta(
          source: 'a',
          addon: 'b',
          firstFrameMs: 1,
          episode: 7,
        )['ep'],
        7,
      );
      expect(
        PlaybackTelemetry.successMeta(
          source: 'a',
          addon: 'b',
          firstFrameMs: 1,
          episode: 0,
        ).containsKey('ep'),
        isFalse,
      );
    });

    test('failure shape uses the closed reason enum and ok:false', () {
      final meta = PlaybackTelemetry.failureMeta(
        source: 'FlaxMovies',
        addon: 'flaxmovies',
        reason: PlaybackFailReason.timeout,
      );
      expect(meta['ok'], isFalse);
      expect(meta['reason'], 'timeout');
      expect(meta['source'], 'flaxmovies');
    });

    test('every enum reason has a snake_case wire value', () {
      final wire = PlaybackFailReason.values.map((r) => r.wire).toList();
      expect(wire, [
        'timeout',
        'probe_fail',
        'gate_reject',
        'load_error',
        'drm',
        'user_cancel',
        'no_source',
      ]);
      expect(wire.toSet(), hasLength(wire.length));
      for (final w in wire) {
        expect(RegExp(r'^[a-z_]+$').hasMatch(w), isTrue, reason: w);
      }
    });

    test('labels never leak a URL, magnet, host path or port', () {
      const hostile = [
        'https://cdn.example.com/movie.m3u8',
        'http://example.com:8080/x',
        'magnet:?xt=urn:btih:abc',
        'www.example.com/file.mp4',
        r'C:\\movies\\file.mkv',
        'example.com/file',
        'player/page',
      ];
      for (final raw in hostile) {
        final meta = PlaybackTelemetry.successMeta(
          source: raw,
          addon: 'rivestream',
          firstFrameMs: 1,
        );
        final json = jsonEncode(meta).toLowerCase();
        expect(meta['source'], 'unknown', reason: raw);
        expect(json.contains('example'), isFalse, reason: raw);
        expect(json.contains('magnet'), isFalse, reason: raw);
        expect(json.contains('http'), isFalse, reason: raw);
        expect(json.contains('btih'), isFalse, reason: raw);
      }
    });

    test('terminal shape is no_source with attempts and source count', () {
      final meta = PlaybackTelemetry.terminalMeta(
        reason: PlaybackFailReason.noSource,
        attempts: 3,
        sourceCount: 4,
      );
      expect(meta['ok'], isFalse);
      expect(meta['reason'], 'no_source');
      expect(meta['attempts'], 3);
      expect(meta['source_count'], 4);
    });

    test('failover reason strings map onto the closed enum', () {
      expect(
        PlaybackTelemetry.reasonFromFailover('startup-timeout'),
        PlaybackFailReason.timeout,
      );
      expect(
        PlaybackTelemetry.reasonFromFailover('torrent-starved'),
        PlaybackFailReason.timeout,
      );
      expect(
        PlaybackTelemetry.reasonFromFailover('error: drm key missing'),
        PlaybackFailReason.drm,
      );
      expect(
        PlaybackTelemetry.reasonFromFailover('gate rejected'),
        PlaybackFailReason.gateReject,
      );
      expect(
        PlaybackTelemetry.reasonFromFailover('embed page failed'),
        PlaybackFailReason.loadError,
      );
      expect(
        PlaybackTelemetry.reasonFromFailover('user-cancel'),
        PlaybackFailReason.userCancel,
      );
    });
  });
}
