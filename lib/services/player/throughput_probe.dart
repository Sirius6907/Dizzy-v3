/// Real throughput measurement for the first bytes of a stream.
///
/// "Auto" quality must not guess from one noisy sample *after* the fact (the
/// old P8 meter needs a 10s stable window, so a 4K source already stuttered
/// for 10s before the ladder reacted). This probe times a small range request
/// against the very host that will serve playback, so the start decision is
/// based on measured bandwidth — not on a preset or on the network type.
///
/// Cost is bounded: at most [maxBytes] and at most [maxDuration]. Data Saver
/// callers pass a smaller cap.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../models/stream/stream_model.dart';
import 'hls_rendition_parser.dart';

/// One HLS link measurement: the speed of the link that will serve playback
/// plus the ladder the source actually offers (empty = single rendition).
class HlsSample {
  final double? mbps;
  final List<Rendition> renditions;

  const HlsSample({this.mbps, this.renditions = const []});

  static const empty = HlsSample();
}

class ThroughputProbe {
  /// Never pull more than this for one measurement.
  static const int defaultMaxBytes = 2 * 1024 * 1024;

  /// Wall-clock ceiling for one measurement.
  static const Duration defaultMaxDuration = Duration(milliseconds: 1500);

  /// Fewer bytes than this cannot separate "slow" from "did not answer".
  static const int _minJudgedBytes = 32 * 1024;

  /// Query parameters that mark an expiring/single-use URL. Probing one
  /// burns the token and adds 1.5-3 s of startup delay for a sample that is
  /// unusable moments later.
  static const Set<String> _signatureParams = {
    'expires',
    'exp',
    'expiry',
    'signature',
    'sig',
    'token',
    'auth_key',
    'policy',
    'key-pair-id',
    'x-amz-signature',
    'x-amz-credential',
    'hdnts',
  };

  /// True when [url] must not be probed: HLS masters answer with a few KB of
  /// playlist text (the sample would mean "slow"), and signed links are
  /// one-shot.
  static bool shouldSkip(String? url) {
    if (url == null || url.isEmpty) return false;
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    if (uri.path.toLowerCase().contains('.m3u8')) return true;
    for (final key in uri.queryParametersAll.keys) {
      if (_signatureParams.contains(key.toLowerCase())) return true;
    }
    return false;
  }

  /// Measures download throughput (Mbps) for [url] by reading a bounded
  /// range of its bytes. Returns null when no trustworthy sample exists
  /// (non-http URL, instant completion of a tiny file, network error).
  static Future<double?> measureMbps(
    String? url, {
    Map<String, String>? headers,
    int maxBytes = defaultMaxBytes,
    Duration maxDuration = defaultMaxDuration,
  }) async {
    if (url == null || url.isEmpty) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || !_isMeasurable(uri)) return null;
    // HLS playlists and one-shot signed URLs cannot be measured meaningfully.
    if (shouldSkip(url)) return null;
    return _measureUri(uri, headers: headers, maxBytes: maxBytes, maxDuration: maxDuration);
  }

  /// Measures an HLS source *and* reads its ladder.
  ///
  /// A playlist is a few KB of text, so downloading it says nothing about
  /// the link (that is why [shouldSkip] refuses it). Instead this walks the
  /// real path: master → its lowest variant (smallest segments, same CDN) →
  /// first segment bytes. Sample cost stays bounded by [maxBytes].
  /// Returns [HlsSample.empty] when nothing usable came back.
  static Future<HlsSample> sampleHls(
    String? url, {
    Map<String, String>? headers,
    int maxBytes = 768 * 1024,
    Duration maxDuration = defaultMaxDuration,
  }) async {
    if (url == null || url.isEmpty) return HlsSample.empty;
    final uri = Uri.tryParse(url);
    if (uri == null || !_isMeasurable(uri)) return HlsSample.empty;
    // Proxied masters carry the playlist inside the query string
    // (`…/proxy?url=…%2Fmaster.m3u8`), so the extension is matched anywhere.
    if (!url.toLowerCase().contains('.m3u8')) return HlsSample.empty;

    // Bounded: a hanging playlist must not delay the first open.
    final master = await _fetchText(uri, headers).timeout(
      const Duration(seconds: 4),
      onTimeout: () => null,
    );
    if (master == null) return HlsSample.empty;

    var renditions = const <Rendition>[];
    var mediaUri = uri;
    var mediaText = master;
    if (master.toUpperCase().contains('#EXT-X-STREAM-INF')) {
      renditions = HlsRenditionParser.parseMaster(master, url);
      if (renditions.isEmpty) return HlsSample.empty;
      // Lowest rung: smallest segments and the same CDN, so the sample is
      // fast and still representative of the link.
      final probeRung = renditions.last;
      mediaUri = Uri.tryParse(probeRung.url) ?? uri;
      final variant = await _fetchText(mediaUri, headers).timeout(
        const Duration(seconds: 4),
        onTimeout: () => null,
      );
      // The ladder is the expensive, high-value part of the sample. A variant
      // fetch that fails (hotlink wall, expiring signature) must not throw it
      // away — attach it with an unknown speed instead.
      if (variant == null) return HlsSample(renditions: renditions);
      mediaText = variant;
    }

    final segment = _firstSegment(mediaText, mediaUri);
    if (segment == null) return HlsSample(renditions: renditions);
    final mbps = await _measureUri(
      segment,
      headers: headers,
      maxBytes: maxBytes,
      maxDuration: maxDuration,
    );
    return HlsSample(mbps: mbps, renditions: renditions);
  }

  static bool _isMeasurable(Uri uri) {
    if (!uri.hasScheme) return false;
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    // TorrServer's loopback endpoint reads from local cache/disk — it says
    // nothing about the internet link.
    return uri.host != '127.0.0.1' && uri.host != 'localhost';
  }

  /// First non-comment line of a media playlist, resolved against it.
  ///
  /// Uses the same proxy-aware resolver as the master parser: a segment URI
  /// inside a proxied variant is relative to the *inner* playlist, not to the
  /// proxy endpoint.
  static Uri? _firstSegment(String playlist, Uri base) {
    for (final raw in const LineSplitter().convert(playlist)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final resolved = HlsRenditionParser.resolveUrl(base.toString(), line);
      if (resolved.isEmpty) continue;
      final uri = Uri.tryParse(resolved);
      if (uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https')) {
        return uri;
      }
    }
    return null;
  }

  /// Small text fetch for playlists. Null on any failure.
  static Future<String?> _fetchText(
    Uri uri,
    Map<String, String>? headers,
  ) async {
    HttpClient? client;
    try {
      client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 5);
      final req = await client
          .openUrl('GET', uri)
          .timeout(const Duration(seconds: 4));
      _applyHeaders(req, headers);
      final resp = await req.close().timeout(const Duration(seconds: 5));
      if (resp.statusCode >= 400) {
        await resp.drain<void>();
        return null;
      }
      final body = await resp
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .timeout(const Duration(seconds: 8));
      // Playlists are tiny; anything huge is an HTML error page.
      if (body.length > 256 * 1024) return null;
      return body;
    } catch (_) {
      return null;
    } finally {
      try {
        client?.close(force: true);
      } catch (_) {}
    }
  }

  static void _applyHeaders(HttpClientRequest req, Map<String, String>? headers) {
    req.headers.set('Accept', '*/*');
    req.headers.set(
      'User-Agent',
      headers?['User-Agent'] ??
          'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
    );
    for (final k in headers?.keys ?? const <String>[]) {
      final v = headers![k];
      if (v == null || v.isEmpty) continue;
      final lower = k.toLowerCase();
      if (lower == 'range' || lower == 'user-agent') continue;
      try {
        req.headers.set(k, v);
      } catch (_) {}
    }
  }

  /// Bounded range read of [uri]'s first bytes → Mbps. Null when no
  /// trustworthy sample exists.
  static Future<double?> _measureUri(
    Uri uri, {
    Map<String, String>? headers,
    required int maxBytes,
    required Duration maxDuration,
  }) async {
    HttpClient? client;
    StreamSubscription<List<int>>? sub;
    final clock = Stopwatch()..start();
    var bytes = 0;
    final done = Completer<void>();

    void finish() {
      if (!done.isCompleted) done.complete();
    }

    try {
      client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 3)
        ..autoUncompress = false;

      final req = await client
          .openUrl('GET', uri)
          .timeout(const Duration(seconds: 3));
      req.headers.set('Range', 'bytes=0-${maxBytes - 1}');
      _applyHeaders(req, headers);

      final resp = await req.close().timeout(const Duration(seconds: 3));
      if (resp.statusCode >= 400) {
        await resp.drain<void>();
        return null;
      }

      final timer = Timer(maxDuration, () {
        finish();
      });
      sub = resp.listen(
        (chunk) {
          bytes += chunk.length;
          if (bytes >= maxBytes || clock.elapsed >= maxDuration) finish();
        },
        onError: (_) => finish(),
        onDone: finish,
        cancelOnError: true,
      );

      await done.future;
      timer.cancel();
      await sub.cancel();

      final seconds = clock.elapsedMicroseconds / 1000000.0;
      if (bytes < _minJudgedBytes || seconds <= 0) return null;
      final mbps = (bytes * 8) / seconds / 1000000.0;
      // A sample that filled the cap instantly means "faster than we can
      // measure"; report the observed rate (already high) honestly.
      return mbps;
    } catch (_) {
      return null;
    } finally {
      try {
        client?.close(force: true);
      } catch (_) {}
    }
  }
}
