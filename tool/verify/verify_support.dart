// Verification harness support: network fetch, playlist parsing, ffprobe,
// frame extraction, and small text helpers.
//
// This file is deliberately dependency-light (dart:io + crypto + the app's
// own HLS resolver) so it can run under `flutter test` without a device.
//
// ASCII only: this file is read by humans on Windows terminals.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:dizzy/services/player/hls_rendition_parser.dart';

const String kFfprobe = r'C:\ffmpeg\bin\ffprobe.exe';
const String kFfmpeg = r'C:\ffmpeg\bin\ffmpeg.exe';

/// ffmpeg 8.x refuses HLS segment URLs whose extension is unknown or absent
/// (the pirate CDNs serve `s_0.jpg`, `.html` and extensionless segments).
/// libmpv does not, so the engine has to be told to stop policing extensions
/// or every one of those sources is misreported as dead.
const List<String> kFfRelaxedExtArgs = [
  '-extension_picky',
  '0',
  '-allowed_extensions',
  'ALL',
  '-allowed_segment_extensions',
  'ALL',
];

const String kDesktopUa =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

// ---------------------------------------------------------------------------
// Process helper
// ---------------------------------------------------------------------------

class ToolResult {
  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;
  final int ms;

  const ToolResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.timedOut,
    required this.ms,
  });

  bool get ok => !timedOut && exitCode == 0;
  String get combined => '$stdout\n$stderr';
}

/// Runs a process with a hard timeout. On timeout the process is killed and
/// the partial output is returned with [ToolResult.timedOut] set.
Future<ToolResult> runTool(
  String exe,
  List<String> args, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final sw = Stopwatch()..start();
  Process? proc;
  try {
    proc = await Process.start(exe, args, runInShell: false);
    final out = StringBuffer();
    final err = StringBuffer();
    final outDone = proc.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(out.write)
        .asFuture<void>();
    final errDone = proc.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(err.write)
        .asFuture<void>();
    var timedOut = false;
    final code = await proc.exitCode.timeout(
      timeout,
      onTimeout: () {
        timedOut = true;
        try {
          proc!.kill();
        } catch (_) {}
        return -1;
      },
    );
    try {
      await Future.wait([outDone, errDone]).timeout(
        const Duration(seconds: 2),
      );
    } catch (_) {}
    return ToolResult(
      exitCode: code,
      stdout: out.toString(),
      stderr: err.toString(),
      timedOut: timedOut,
      ms: sw.elapsedMilliseconds,
    );
  } catch (e) {
    return ToolResult(
      exitCode: -1,
      stdout: '',
      stderr: '$e',
      timedOut: false,
      ms: sw.elapsedMilliseconds,
    );
  } finally {
    try {
      proc?.kill();
    } catch (_) {}
  }
}

// ---------------------------------------------------------------------------
// HTTP fetch with redirect chain, TTFB and byte cap
// ---------------------------------------------------------------------------

class FetchResult {
  final String requestUrl;
  final String finalUrl;
  final int status;
  final Map<String, String> headers;
  final Uint8List bytes;
  final List<String> redirects;
  final int ttfbMs;
  final int totalMs;
  final String? error;

  const FetchResult({
    required this.requestUrl,
    required this.finalUrl,
    required this.status,
    required this.headers,
    required this.bytes,
    required this.redirects,
    required this.ttfbMs,
    required this.totalMs,
    this.error,
  });

  bool get ok => error == null && status >= 200 && status < 300;
  bool get reached => error == null && status > 0;
  String get contentType => (headers['content-type'] ?? '').toLowerCase();
  String get text => utf8.decode(bytes, allowMalformed: true);
  bool get isHtml {
    final head = text.trimLeft().toLowerCase();
    return contentType.contains('html') ||
        head.startsWith('<!doctype') ||
        head.startsWith('<html');
  }

  bool get isPlaylist => text.trimLeft().startsWith('#EXTM3U');

  String get kind => magicKind(bytes);

  Map<String, dynamic> toJson() => {
    'requestUrl': redactUrl(requestUrl),
    'finalUrl': redactUrl(finalUrl),
    'status': status,
    'contentType': contentType,
    'bytes': bytes.length,
    'kind': kind,
    'redirects': redirects.map(redactUrl).toList(),
    'ttfbMs': ttfbMs,
    'totalMs': totalMs,
    if (error != null) 'error': error,
  };
}

/// GET with manual redirects. Records every hop, time to first byte, and stops
/// reading after [maxBytes] so a mislabelled 4 GB file cannot hang the run.
Future<FetchResult> httpGet(
  String url, {
  Map<String, String>? headers,
  int maxBytes = 2 * 1024 * 1024,
  Duration timeout = const Duration(seconds: 20),
  int maxRedirects = 8,
}) async {
  final sw = Stopwatch()..start();
  final redirects = <String>[];
  var current = url;
  final cookieByHost = <String, String>{};
  HttpClient? client;
  try {
    client = HttpClient()
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 10)
      ..userAgent = headers?['user-agent'] ?? headers?['User-Agent'] ?? kDesktopUa;

    for (var hop = 0; hop <= maxRedirects; hop++) {
      final uri = Uri.parse(current);
      final req = await client.openUrl('GET', uri).timeout(timeout);
      req.followRedirects = false;
      final h = <String, String>{
        'accept': '*/*',
        'accept-language': 'en-US,en;q=0.9',
        ...?headers,
      };
      h.removeWhere((k, v) => k.toLowerCase() == 'user-agent');
      final host = uri.host;
      final cookie = cookieByHost[host];
      if (cookie != null && cookie.isNotEmpty) h['cookie'] = cookie;
      h.forEach(req.headers.set);

      final resp = await req.close().timeout(timeout);
      final setCookie = resp.headers['set-cookie'];
      if (setCookie != null && setCookie.isNotEmpty) {
        cookieByHost[host] = setCookie
            .map((c) => c.split(';').first.trim())
            .where((c) => c.contains('='))
            .join('; ');
      }

      final location = resp.headers.value('location');
      final isRedirect =
          resp.statusCode >= 300 &&
          resp.statusCode < 400 &&
          location != null &&
          location.isNotEmpty;
      if (isRedirect) {
        await resp.drain<void>().catchError((_) {});
        final next = uri.resolve(location).toString();
        redirects.add(next);
        current = next;
        continue;
      }

      final headerMap = <String, String>{};
      resp.headers.forEach((name, values) {
        headerMap[name.toLowerCase()] = values.join(', ');
      });

      final builder = BytesBuilder(copy: false);
      var ttfb = -1;
      await for (final chunk in resp.timeout(timeout)) {
        if (ttfb < 0) ttfb = sw.elapsedMilliseconds;
        final room = maxBytes - builder.length;
        if (room <= 0) break;
        if (chunk.length <= room) {
          builder.add(chunk);
        } else {
          builder.add(chunk.sublist(0, room));
          break;
        }
      }
      final bytes = builder.takeBytes();
      return FetchResult(
        requestUrl: url,
        finalUrl: current,
        status: resp.statusCode,
        headers: headerMap,
        bytes: bytes,
        redirects: redirects,
        ttfbMs: ttfb < 0 ? sw.elapsedMilliseconds : ttfb,
        totalMs: sw.elapsedMilliseconds,
      );
    }
    return FetchResult(
      requestUrl: url,
      finalUrl: current,
      status: -1,
      headers: const {},
      bytes: Uint8List(0),
      redirects: redirects,
      ttfbMs: sw.elapsedMilliseconds,
      totalMs: sw.elapsedMilliseconds,
      error: 'too many redirects',
    );
  } catch (e) {
    return FetchResult(
      requestUrl: url,
      finalUrl: current,
      status: -1,
      headers: const {},
      bytes: Uint8List(0),
      redirects: redirects,
      ttfbMs: sw.elapsedMilliseconds,
      totalMs: sw.elapsedMilliseconds,
      error: '$e',
    );
  } finally {
    client?.close(force: true);
  }
}

// ---------------------------------------------------------------------------
// Playlist parsing (proxy-aware through HlsRenditionParser.resolveUrl)
// ---------------------------------------------------------------------------

class VariantInfo {
  final String uri;
  final int bandwidth;
  final int averageBandwidth;
  final int width;
  final int height;
  final String codecs;
  final String label;

  const VariantInfo({
    required this.uri,
    required this.bandwidth,
    required this.averageBandwidth,
    required this.width,
    required this.height,
    required this.codecs,
    required this.label,
  });

  Map<String, dynamic> toJson() => {
    'uri': redactUrl(uri),
    'bandwidth': bandwidth,
    'averageBandwidth': averageBandwidth,
    'width': width,
    'height': height,
    'codecs': codecs,
    'label': label,
  };
}

class SegmentInfo {
  final String uri;
  final double duration;
  final double start;
  final int? rangeStart;
  final int? rangeLength;
  final int sequence;

  const SegmentInfo({
    required this.uri,
    required this.duration,
    required this.start,
    required this.sequence,
    this.rangeStart,
    this.rangeLength,
  });

  Map<String, dynamic> toJson() => {
    'uri': redactUrl(uri),
    'duration': duration,
    'start': start,
    'sequence': sequence,
    if (rangeStart != null) 'rangeStart': rangeStart,
    if (rangeLength != null) 'rangeLength': rangeLength,
  };
}

class PlaylistInfo {
  final String kind; // master | media | unknown
  final List<VariantInfo> variants;
  final List<SegmentInfo> segments;
  final double totalDuration;
  final bool hasEndlist;
  final int targetDuration;
  final Set<String> keyMethods;
  final List<String> keyUris;
  final String? mapUri;
  final int discontinuityCount;
  final String? playlistType;
  final bool proxyWrapped;

  const PlaylistInfo({
    required this.kind,
    required this.variants,
    required this.segments,
    required this.totalDuration,
    required this.hasEndlist,
    required this.targetDuration,
    required this.keyMethods,
    required this.keyUris,
    required this.mapUri,
    required this.discontinuityCount,
    required this.playlistType,
    required this.proxyWrapped,
  });

  bool get isMaster => kind == 'master';
  bool get isMedia => kind == 'media';

  bool get hasDrm {
    for (final m in keyMethods) {
      final u = m.toUpperCase();
      if (u.isEmpty || u == 'NONE' || u == 'AES-128') continue;
      return true;
    }
    return false;
  }

  bool get encryptedAes128 =>
      keyMethods.any((m) => m.toUpperCase() == 'AES-128');

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'variants': variants.map((v) => v.toJson()).toList(),
    'segments': segments.length,
    'totalDuration': totalDuration,
    'hasEndlist': hasEndlist,
    'targetDuration': targetDuration,
    'keyMethods': keyMethods.toList(),
    'keyUris': keyUris.map(redactUrl).toList(),
    'mapUri': mapUri == null ? null : redactUrl(mapUri!),
    'discontinuityCount': discontinuityCount,
    'playlistType': playlistType,
    'proxyWrapped': proxyWrapped,
  };
}

double _attrNum(String attrs, String key) {
  final m = RegExp('$key=([0-9.]+)').firstMatch(attrs);
  return m == null ? 0 : (double.tryParse(m.group(1)!) ?? 0);
}

String _attrStr(String attrs, String key) {
  final m = RegExp('$key="([^"]*)"').firstMatch(attrs);
  return m?.group(1) ?? '';
}

PlaylistInfo parsePlaylist(String body, String baseUrl) {
  final lines = body
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  final variants = <VariantInfo>[];
  final segments = <SegmentInfo>[];
  final keyMethods = <String>{};
  final keyUris = <String>[];
  var total = 0.0;
  var hasEndlist = false;
  var targetDuration = 0;
  var discos = 0;
  String? mapUri;
  String? playlistType;
  var pendingDuration = 0.0;
  var pendingRangeStart = 0;
  var pendingRangeLength = 0;
  var sequence = 0;
  var sawStreamInf = false;

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final upper = line.toUpperCase();

    if (upper.startsWith('#EXT-X-STREAM-INF:')) {
      sawStreamInf = true;
      final attrs = line.substring(line.indexOf(':') + 1);
      String? uri;
      for (var j = i + 1; j < lines.length; j++) {
        if (!lines[j].startsWith('#')) {
          uri = lines[j];
          i = j;
          break;
        }
      }
      if (uri == null) continue;
      final bw = _attrNum(attrs, 'BANDWIDTH').toInt();
      final abw = _attrNum(attrs, 'AVERAGE-BANDWIDTH').toInt();
      var w = 0;
      var h = 0;
      final res = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(attrs);
      if (res != null) {
        w = int.tryParse(res.group(1)!) ?? 0;
        h = int.tryParse(res.group(2)!) ?? 0;
      }
      variants.add(
        VariantInfo(
          uri: HlsRenditionParser.resolveUrl(baseUrl, uri),
          bandwidth: bw,
          averageBandwidth: abw,
          width: w,
          height: h,
          codecs: _attrStr(attrs, 'CODECS'),
          label: h > 0 ? '${h}p' : (bw > 0 ? '${(bw / 1000).round()}k' : ''),
        ),
      );
      continue;
    }

    if (upper.startsWith('#EXT-X-TARGETDURATION:')) {
      targetDuration =
          int.tryParse(line.substring(line.indexOf(':') + 1)) ?? targetDuration;
      continue;
    }
    if (upper.startsWith('#EXT-X-PLAYLIST-TYPE:')) {
      playlistType = line.substring(line.indexOf(':') + 1).trim();
      continue;
    }
    if (upper == '#EXT-X-ENDLIST') {
      hasEndlist = true;
      continue;
    }
    if (upper.startsWith('#EXT-X-DISCONTINUITY') && !upper.contains('SEQUENCE')) {
      discos++;
      continue;
    }
    if (upper.startsWith('#EXT-X-KEY:')) {
      final attrs = line.substring(line.indexOf(':') + 1);
      final method = _attrStr(attrs, 'METHOD').toUpperCase();
      if (method.isNotEmpty) keyMethods.add(method);
      final uri = _attrStr(attrs, 'URI');
      if (uri.isNotEmpty) {
        keyUris.add(HlsRenditionParser.resolveUrl(baseUrl, uri));
      }
      continue;
    }
    if (upper.startsWith('#EXT-X-MAP:')) {
      final attrs = line.substring(line.indexOf(':') + 1);
      final uri = _attrStr(attrs, 'URI');
      if (uri.isNotEmpty) mapUri = HlsRenditionParser.resolveUrl(baseUrl, uri);
      continue;
    }
    if (upper.startsWith('#EXT-X-BYTERANGE:')) {
      final v = line.substring(line.indexOf(':') + 1);
      final parts = v.split('@');
      pendingRangeLength = int.tryParse(parts[0]) ?? 0;
      pendingRangeStart =
          parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
      continue;
    }
    if (upper.startsWith('#EXTINF:')) {
      final v = line.substring(line.indexOf(':') + 1);
      pendingDuration = double.tryParse(v.split(',').first.trim()) ?? 0;
      continue;
    }
    if (line.startsWith('#')) continue;

    // A non-comment line with no EXTINF is a segment (or a lone variant URI).
    if (!sawStreamInf || pendingDuration > 0 || segments.isNotEmpty) {
      segments.add(
        SegmentInfo(
          uri: HlsRenditionParser.resolveUrl(baseUrl, line),
          duration: pendingDuration,
          start: total,
          sequence: sequence++,
          rangeStart: pendingRangeLength > 0 ? pendingRangeStart : null,
          rangeLength: pendingRangeLength > 0 ? pendingRangeLength : null,
        ),
      );
      total += pendingDuration;
      pendingDuration = 0;
      pendingRangeStart = 0;
      pendingRangeLength = 0;
    }
  }

  final kind = variants.isNotEmpty
      ? 'master'
      : (segments.isNotEmpty || body.contains('#EXTINF'))
      ? 'media'
      : 'unknown';

  return PlaylistInfo(
    kind: kind,
    variants: variants,
    segments: segments,
    totalDuration: total,
    hasEndlist: hasEndlist,
    targetDuration: targetDuration,
    keyMethods: keyMethods,
    keyUris: keyUris,
    mapUri: mapUri,
    discontinuityCount: discos,
    playlistType: playlistType,
    proxyWrapped: HlsRenditionParser.isWrapped(baseUrl),
  );
}

/// Picks the segment that covers [fraction] of the media timeline.
SegmentInfo? segmentAt(PlaylistInfo playlist, double fraction) {
  if (playlist.segments.isEmpty) return null;
  final target = playlist.totalDuration * fraction;
  for (final s in playlist.segments) {
    if (target >= s.start && target < s.start + s.duration) return s;
  }
  return playlist.segments.last;
}

// ---------------------------------------------------------------------------
// ffprobe
// ---------------------------------------------------------------------------

class ProbeResult {
  final bool ok;
  final double durationSec;
  final int width;
  final int height;
  final int bitrate;
  final String videoCodec;
  final String audioCodec;
  final List<String> audioLangs;
  final int audioStreams;
  final int videoStreams;
  final String formatName;
  final String? error;
  final int ms;

  const ProbeResult({
    required this.ok,
    required this.durationSec,
    required this.width,
    required this.height,
    required this.bitrate,
    required this.videoCodec,
    required this.audioCodec,
    required this.audioLangs,
    required this.audioStreams,
    required this.videoStreams,
    required this.formatName,
    required this.error,
    required this.ms,
  });

  static const empty = ProbeResult(
    ok: false,
    durationSec: 0,
    width: 0,
    height: 0,
    bitrate: 0,
    videoCodec: '',
    audioCodec: '',
    audioLangs: [],
    audioStreams: 0,
    videoStreams: 0,
    formatName: '',
    error: 'not run',
    ms: 0,
  );

  Map<String, dynamic> toJson() => {
    'ok': ok,
    'durationSec': durationSec,
    'width': width,
    'height': height,
    'bitrate': bitrate,
    'videoCodec': videoCodec,
    'audioCodec': audioCodec,
    'audioLangs': audioLangs,
    'audioStreams': audioStreams,
    'videoStreams': videoStreams,
    'formatName': formatName,
    if (error != null) 'error': error,
    'ms': ms,
  };
}

List<String> _probeArgs(String input, Map<String, String>? headers) {
  final args = <String>[
    '-v',
    'error',
    '-print_format',
    'json',
    '-show_format',
    '-show_streams',
    '-protocol_whitelist',
    'file,http,https,tcp,tls,crypto',
    // Pirate CDNs serve HLS whose segment URLs have no extension, a `.jpg`
    // or a `.html` suffix (hscow ships `s_0.jpg` segments, the flaxmovies
    // proxy ships `.html` ones). ffmpeg 8.x blocks those twice: once in the
    // hls demuxer (`allowed_segment_extensions`) and once in the generic
    // format probe (`extension_picky`). Both gates must be opened or every
    // such source looks dead even though libmpv/the browser plays it.
    ...kFfRelaxedExtArgs,
    '-rw_timeout',
    '20000000',
  ];
  final ua = headers?['user-agent'] ?? headers?['User-Agent'];
  final ref = headers?['referer'] ?? headers?['Referer'];
  if (ua != null && ua.isNotEmpty) args.addAll(['-user_agent', ua]);
  if (ref != null && ref.isNotEmpty) args.addAll(['-referer', ref]);
  args.add(input);
  return args;
}

ProbeResult _parseProbe(ToolResult r) {
  if (r.timedOut) {
    return ProbeResult(
      ok: false,
      durationSec: 0,
      width: 0,
      height: 0,
      bitrate: 0,
      videoCodec: '',
      audioCodec: '',
      audioLangs: const [],
      audioStreams: 0,
      videoStreams: 0,
      formatName: '',
      error: 'ffprobe timeout',
      ms: r.ms,
    );
  }
  try {
    final start = r.stdout.indexOf('{');
    final end = r.stdout.lastIndexOf('}');
    if (start < 0 || end <= start) throw const FormatException('no json');
    final json =
        jsonDecode(r.stdout.substring(start, end + 1)) as Map<String, dynamic>;
    final streams = (json['streams'] as List?) ?? const [];
    final format = (json['format'] as Map?) ?? const {};
    var width = 0;
    var height = 0;
    var vcodec = '';
    var acodec = '';
    final langs = <String>[];
    var vcount = 0;
    var acount = 0;
    for (final raw in streams) {
      final s = (raw as Map).cast<String, dynamic>();
      final type = s['codec_type']?.toString() ?? '';
      if (type == 'video' && (s['disposition'] is Map
          ? ((s['disposition'] as Map)['attached_pic'] != 1)
          : true)) {
        vcount++;
        width = int.tryParse('${s['width'] ?? 0}') ?? width;
        height = int.tryParse('${s['height'] ?? 0}') ?? height;
        vcodec = s['codec_name']?.toString() ?? vcodec;
      } else if (type == 'audio') {
        acount++;
        acodec = s['codec_name']?.toString() ?? acodec;
        final tags = (s['tags'] as Map?) ?? const {};
        final lang = tags['language']?.toString();
        if (lang != null && lang.isNotEmpty) langs.add(lang);
      }
    }
    final duration = double.tryParse('${format['duration'] ?? 0}') ?? 0;
    final bitrate = int.tryParse('${format['bit_rate'] ?? 0}') ?? 0;
    return ProbeResult(
      ok: vcount > 0 && duration > 0,
      durationSec: duration,
      width: width,
      height: height,
      bitrate: bitrate,
      videoCodec: vcodec,
      audioCodec: acodec,
      audioLangs: langs,
      audioStreams: acount,
      videoStreams: vcount,
      formatName: format['format_name']?.toString() ?? '',
      error: vcount > 0 && duration > 0 ? null : 'no video/duration',
      ms: r.ms,
    );
  } catch (e) {
    return ProbeResult(
      ok: false,
      durationSec: 0,
      width: 0,
      height: 0,
      bitrate: 0,
      videoCodec: '',
      audioCodec: '',
      audioLangs: const [],
      audioStreams: 0,
      videoStreams: 0,
      formatName: '',
      error: '${e.toString().split('\n').first} ${r.stderr.trim()}'.trim(),
      ms: r.ms,
    );
  }
}

/// Detects "the host refused *this* client" failures, which the browser or the
/// phone may pass even though the harness cannot. A pirate proxy gates on TLS
/// fingerprint, Referer, hotlink rules, per-IP rate limits and captcha
/// sessions; treating those as "source is dead" was the bug that made working
/// providers look unplayable.
String? upstreamGateReason({int status = 0, String? body, String? error}) {
  final e = (error ?? '').toLowerCase();
  if (e.isNotEmpty) {
    if (e.contains('handshakeexception') ||
        e.contains('-10054') ||
        e.contains('certificate_verify_failed') ||
        e.contains('ssl')) {
      return 'TLS fingerprint/handshake refused';
    }
    if (e.contains('connection reset') ||
        e.contains('connection closed before full header') ||
        e.contains('connection attempt failed')) {
      return 'connection dropped by the host';
    }
    // ffprobe surfaces the upstream status inside its stderr, e.g.
    // "Server returned 429 Too Many Requests" or "Server returned 403
    // Forbidden". Those are gates, not proof the source is dead.
    final m = RegExp(
      r'server returned (4\d\d|5\d\d)',
      caseSensitive: false,
    ).firstMatch(e);
    if (m != null) {
      final code = int.tryParse(m.group(1)!) ?? 0;
      if (code == 429) return 'per-IP rate limit (HTTP 429)';
      if (code == 401 || code == 403 || code == 451) {
        return 'host rejected the harness client (HTTP $code)';
      }
      if (code == 1027) return 'challenge/rate gate in the response body';
    }
    if (e.contains('error code: 1027') ||
        e.contains('id busy') ||
        e.contains('concurrency limit') ||
        e.contains('retry after') ||
        e.contains('just a moment') ||
        e.contains('captcha')) {
      return 'challenge/rate gate in the response body';
    }
  }
  if (status == 429) return 'per-IP rate limit (HTTP 429)';
  if (status == 403 || status == 401) {
    return 'host rejected the harness client (HTTP $status)';
  }
  final b = (body ?? '').toLowerCase();
  if (b.isNotEmpty) {
    if (b.contains('error code: 1027') ||
        b.contains('id busy') ||
        b.contains('concurrency limit') ||
        b.contains('retry after') ||
        b.contains('just a moment') ||
        b.contains('cf-chl') ||
        b.contains('captcha') ||
        b.contains('attention required')) {
      return 'challenge/rate gate in the response body';
    }
  }
  return null;
}

Future<ProbeResult> ffprobeUrl(
  String url, {
  Map<String, String>? headers,
  Duration timeout = const Duration(seconds: 35),
}) async {
  final r = await runTool(kFfprobe, _probeArgs(url, headers), timeout: timeout);
  return _parseProbe(r);
}

Future<ProbeResult> ffprobeFile(
  String path, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final r = await runTool(kFfprobe, _probeArgs(path, null), timeout: timeout);
  return _parseProbe(r);
}

// ---------------------------------------------------------------------------
// Frames and image statistics
// ---------------------------------------------------------------------------

Future<bool> grabFrame(
  String source,
  double atSec,
  String outPath, {
  Map<String, String>? headers,
  int width = 480,
  Duration timeout = const Duration(seconds: 40),
  bool remote = false,
}) async {
  final args = <String>['-v', 'error', '-y'];
  if (remote) {
    final ua = headers?['user-agent'] ?? headers?['User-Agent'];
    final ref = headers?['referer'] ?? headers?['Referer'];
    args.addAll([
      '-protocol_whitelist',
      'file,http,https,tcp,tls,crypto',
      ...kFfRelaxedExtArgs,
      '-rw_timeout',
      '20000000',
    ]);
    if (ua != null && ua.isNotEmpty) args.addAll(['-user_agent', ua]);
    if (ref != null && ref.isNotEmpty) args.addAll(['-referer', ref]);
    args.addAll(['-ss', atSec.toStringAsFixed(3)]);
  } else {
    args.addAll(['-ss', atSec.toStringAsFixed(3)]);
  }
  args.addAll([
    '-i',
    source,
    '-frames:v',
    '1',
    '-vf',
    'scale=$width:-2',
    '-q:v',
    '3',
    outPath,
  ]);
  final r = await runTool(kFfmpeg, args, timeout: timeout);
  return r.ok && File(outPath).existsSync() && File(outPath).lengthSync() > 500;
}

class FrameStats {
  final double yavg;
  final double satavg;
  final double ymin;
  final double ymax;
  final bool ok;

  const FrameStats({
    required this.yavg,
    required this.satavg,
    required this.ymin,
    required this.ymax,
    required this.ok,
  });

  static const empty = FrameStats(
    yavg: 0,
    satavg: 0,
    ymin: 0,
    ymax: 0,
    ok: false,
  );

  Map<String, dynamic> toJson() => {
    'ok': ok,
    'yavg': yavg,
    'satavg': satavg,
    'ymin': ymin,
    'ymax': ymax,
  };
}

double _statValue(String text, String key) {
  final m = RegExp('lavfi\\.signalstats\\.$key=([0-9.]+)').firstMatch(text);
  return m == null ? 0 : (double.tryParse(m.group(1)!) ?? 0);
}

Future<FrameStats> frameStats(
  String path, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final r = await runTool(
    kFfmpeg,
    [
      '-v',
      'error',
      '-i',
      path,
      '-vf',
      'signalstats,metadata=print:file=-',
      '-frames:v',
      '1',
      '-f',
      'null',
      '-',
    ],
    timeout: timeout,
  );
  final text = '${r.stdout}\n${r.stderr}';
  final yavg = _statValue(text, 'YAVG');
  if (yavg <= 0 && !text.contains('YAVG')) return FrameStats.empty;
  return FrameStats(
    yavg: yavg,
    satavg: _statValue(text, 'SATAVG'),
    ymin: _statValue(text, 'YMIN'),
    ymax: _statValue(text, 'YMAX'),
    ok: true,
  );
}

/// PSNR between two images. Higher means more similar; identical is `inf`.
/// Returns null when the comparison could not run.
Future<double?> psnrBetween(
  String a,
  String b, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final r = await runTool(
    kFfmpeg,
    [
      '-v',
      'error',
      '-i',
      a,
      '-i',
      b,
      '-lavfi',
      '[1:v]scale=iw:ih[ref];[0:v][ref]psnr',
      '-f',
      'null',
      '-',
    ],
    timeout: timeout,
  );
  final text = '${r.stdout}\n${r.stderr}';
  final m = RegExp(r'average:([0-9.]+|inf)').firstMatch(text);
  if (m == null) return null;
  if (m.group(1) == 'inf') return 99.0;
  return double.tryParse(m.group(1)!);
}

// ---------------------------------------------------------------------------
// Bytes and text helpers
// ---------------------------------------------------------------------------

String sha256File(String path) {
  final f = File(path);
  if (!f.existsSync()) return '';
  return sha256.convert(f.readAsBytesSync()).toString();
}

String sha256Bytes(List<int> bytes) => sha256.convert(bytes).toString();

String magicKind(List<int> b) {
  if (b.isEmpty) return 'empty';
  final head = utf8.decode(
    b.sublist(0, math.min(b.length, 64)),
    allowMalformed: true,
  ).trimLeft().toLowerCase();
  if (head.startsWith('#extm3u')) return 'hls';
  if (head.startsWith('<!doctype') || head.startsWith('<html') ||
      head.startsWith('<')) {
    return 'html';
  }
  if (b.length > 8 &&
      b[4] == 0x66 &&
      b[5] == 0x74 &&
      b[6] == 0x79 &&
      b[7] == 0x70) {
    return 'mp4';
  }
  if (b.length > 4 &&
      b[0] == 0x1A &&
      b[1] == 0x45 &&
      b[2] == 0xDF &&
      b[3] == 0xA3) {
    return 'mkv';
  }
  if (b.length > 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46) {
    return 'riff';
  }
  if (b.length > 4 && b[0] == 0xFF && b[1] == 0xD8) return 'jpeg';
  if (b.length > 4 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47) {
    return 'png';
  }
  // MPEG-TS: 0x47 at 0 and at 188.
  if (b.length > 376 && b[0] == 0x47 && b[188] == 0x47) return 'ts';
  if (b.length > 376 && b[0] == 0x47) return 'ts?';
  return 'binary';
}

bool isMediaKind(String kind) =>
    kind == 'hls' || kind == 'mp4' || kind == 'mkv' || kind == 'ts' ||
    kind == 'ts?' || kind == 'riff';

final Set<String> _sensitiveParams = {
  'sig',
  'signature',
  'token',
  'access_token',
  'auth',
  'authorization',
  'exp',
  'expires',
  'expiry',
  'key',
  'h',
  'jwt',
  'policy',
  'x-amz-signature',
  'x-amz-credential',
  'x-amz-security-token',
};

/// Removes signatures and tokens so the report can be shared. Long path
/// segments that look like opaque tokens are shortened too.
String redactUrl(String url) {
  if (url.isEmpty) return url;
  try {
    final uri = Uri.parse(url);
    final params = <String, List<String>>{};
    uri.queryParametersAll.forEach((k, v) {
      params[k] = _sensitiveParams.contains(k.toLowerCase())
          ? ['<redacted>']
          : v;
    });
    final path = uri.pathSegments
        .map((s) => s.length > 48 && !s.contains('.') ? '<token>' : s)
        .toList();
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      pathSegments: path,
      queryParameters: params.isEmpty
          ? null
          : {
              for (final e in params.entries)
                e.key: e.value.length == 1 ? e.value.first : e.value,
            },
    ).toString();
  } catch (_) {
    return url.length > 180 ? '${url.substring(0, 180)}...' : url;
  }
}

/// Lowercase, strip punctuation, drop years and common catalogue noise.
String normTitle(String input) {
  var s = input.toLowerCase();
  s = s.replaceAll(RegExp(r'\(\d{4}\)'), ' ');
  s = s.replaceAll(RegExp(r'\b(19|20)\d{2}\b'), ' ');
  s = s.replaceAll(
    RegExp(
      r'\b(full|movie|watch|online|free|download|hd|hindi|dubbed|dual|audio|'
      r'1080p|720p|480p|2160p|4k|webrip|web-dl|bluray|hdrip|cam|season|'
      r'episode|series|s\d{1,2}e\d{1,3})\b',
    ),
    ' ',
  );
  s = s.replaceAll(RegExp(r'[^a-z0-9]+'), ' ');
  return s.trim().replaceAll(RegExp(r'\s+'), ' ');
}

Set<String> titleTokens(String input) => normTitle(input)
    .split(' ')
    .where((t) => t.length >= 3)
    .toSet();

/// Jaccard overlap of meaningful title tokens.
double tokenOverlap(String a, String b) {
  final ta = titleTokens(a);
  final tb = titleTokens(b);
  if (ta.isEmpty || tb.isEmpty) return 0;
  final inter = ta.intersection(tb).length;
  final union = ta.union(tb).length;
  return union == 0 ? 0 : inter / union;
}

double median(List<double> values) {
  if (values.isEmpty) return 0;
  final v = [...values]..sort();
  final mid = v.length ~/ 2;
  return v.length.isOdd ? v[mid] : (v[mid - 1] + v[mid]) / 2;
}

/// Fetches an HTML page and pulls `<title>` and `og:title` out of it.
class PageTitle {
  final String title;
  final String ogTitle;
  const PageTitle({required this.title, required this.ogTitle});

  String get best => ogTitle.isNotEmpty ? ogTitle : title;
  Map<String, dynamic> toJson() => {'title': title, 'ogTitle': ogTitle};
}

PageTitle extractPageTitle(String html) {
  String clean(String s) => s
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&#39;', "'")
      .trim();

  final titleM = RegExp(
    r'<title[^>]*>(.*?)</title>',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(html);
  final title = titleM == null ? '' : clean(titleM.group(1)!);

  var og = '';
  final lower = html.toLowerCase();
  final ogIdx = lower.indexOf('og:title');
  if (ogIdx >= 0) {
    final tail = html.substring(ogIdx, math.min(html.length, ogIdx + 500));
    final m = RegExp(
      "content\\s*=\\s*(\"([^\"]*)\"|'([^']*)')",
      caseSensitive: false,
    ).firstMatch(tail);
    if (m != null) og = clean(m.group(2) ?? m.group(3) ?? '');
  }
  return PageTitle(title: title, ogTitle: og);
}

/// Extracts the `<video src>` / `source src` fallback when the app resolver
/// finds nothing (some pages use a plain tag).
String? videoTagSrc(String html) {
  final m = RegExp(
    "<(?:video|source)[^>]+src=[\"']([^\"']+)",
    caseSensitive: false,
  ).firstMatch(html);
  return m?.group(1);
}

bool hasParkedMarker(String body) {
  final b = body.toLowerCase();
  const markers = [
    'domain is for sale',
    'domain for sale',
    'buy this domain',
    'this domain is parked',
    'domain parked',
    'account suspended',
    'this site is suspended',
    'website is expired',
    'renew your domain',
  ];
  return markers.any(b.contains);
}

bool hasChallengeMarker(String body) {
  final b = body.toLowerCase();
  const markers = [
    'cf-browser-verification',
    'just a moment',
    'checking your browser',
    'enable javascript and cookies',
    'ddos-guard',
    'challenge-platform',
    'captcha',
  ];
  return markers.any(b.contains);
}

String slugify(String input) {
  final s = normTitle(input).replaceAll(' ', '-');
  return s.isEmpty ? 'target' : s;
}

String fmtDuration(double seconds) {
  if (seconds <= 0) return 'n/a';
  final total = seconds.round();
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  return h > 0
      ? '${h}h ${m.toString().padLeft(2, '0')}m'
      : '${m}m ${s.toString().padLeft(2, '0')}s';
}

String fmtBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}
