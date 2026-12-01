/// P9 — HLS master-playlist → renditions (pure string parsing).
///
/// Lets ANY extractor that emits a `.m3u8` master grow a rendition ladder
/// without being rewritten: the player fetches the master in the background,
/// parses it here, and attaches [Rendition]s to the source. Garbage in →
/// empty list out (never throw on network-supplied text).
///
/// Proxy-wrapped masters are first-class. Providers such as xpass hand out
/// `…/proxy?url=<encoded inner master>&sig=…`; the playlist body then carries
/// URIs that are relative to the *inner* URL, not to the proxy. Resolving
/// them against the proxy silently invents 404s, so [resolveUrl] decodes the
/// wrapped target, resolves against it, and re-wraps the result through the
/// same proxy (keeping provider/signature parameters intact).
library;

import '../../models/stream/stream_model.dart';

/// A wrapped upstream URL: which query parameter carried it, and its value.
class _Wrapped {
  const _Wrapped(this.base, this.key, this.inner);

  final Uri base;
  final String key;
  final String inner;
}

class HlsRenditionParser {
  /// Query parameters that stream proxies use to carry the real URL.
  ///
  /// Checked first because they are unambiguous; an unknown proxy is still
  /// handled by [ _wrapped]'s fallback scan for any absolute http(s) value.
  static const List<String> _wrapperKeys = [
    'url',
    'u',
    'uri',
    'src',
    'source',
    'target',
    'dest',
    'destination',
    'redirect',
    'redirect_uri',
    'link',
    'file',
    'q',
  ];

  /// Parse an EXT-X-STREAM-INF master. [masterUrl] resolves relative URIs.
  static List<Rendition> parseMaster(String body, String masterUrl) {
    final lines = body
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    final out = <Rendition>[];
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (!line.toUpperCase().startsWith('#EXT-X-STREAM-INF')) continue;
      // The URI is the next non-comment line.
      String? uri;
      for (var j = i + 1; j < lines.length; j++) {
        if (!lines[j].startsWith('#')) {
          uri = lines[j];
          break;
        }
      }
      if (uri == null || uri.isEmpty) continue;
      final upper = line.toUpperCase();
      final bitrate = _numAfter(upper, 'BANDWIDTH=');
      final height = _resolutionHeight(upper);
      final label = height != null
          ? _labelForHeight(height)
          : _labelForBitrate(bitrate);
      final resolved = resolveUrl(masterUrl, uri);
      if (resolved.isEmpty) continue;
      out.add(Rendition(label: label, url: resolved, bitrate: bitrate));
    }
    // Best-first (unknown-bitrate keeps file order at the end).
    out.sort((a, b) {
      if (a.bitrate <= 0 && b.bitrate <= 0) return 0;
      if (a.bitrate <= 0) return 1;
      if (b.bitrate <= 0) return -1;
      return b.bitrate.compareTo(a.bitrate);
    });
    return out;
  }

  /// Resolve a playlist-relative [uri] against [base], proxy-aware.
  ///
  /// - Unwrapped base: plain RFC 3986 resolution.
  /// - Wrapped base (`…/proxy?url=<encoded>`): relative URIs resolve against
  ///   the *inner* URL and the result is re-wrapped through the same proxy.
  /// - Absolute URIs stay absolute unless they point at the wrapped origin
  ///   host, which is behind the same hotlink wall and must stay proxied.
  ///
  /// Returns '' when the URI cannot be made playable.
  static String resolveUrl(String base, String uri) {
    final raw = uri.trim();
    if (raw.isEmpty) return '';
    final wrapped = _wrapped(base);

    final absolute = _absoluteUrl(raw);
    if (absolute != null) {
      if (wrapped != null && absolute.host == Uri.parse(wrapped.inner).host) {
        return _rewrap(wrapped, absolute.toString());
      }
      return raw;
    }

    if (wrapped != null) {
      try {
        final innerBase = Uri.parse(wrapped.inner);
        return _rewrap(wrapped, innerBase.resolve(raw).toString());
      } catch (_) {
        return '';
      }
    }

    try {
      return Uri.parse(base).resolve(raw).toString();
    } catch (_) {
      return '';
    }
  }

  /// True when [url] hides its real target in a query parameter.
  static bool isWrapped(String url) => _wrapped(url) != null;

  /// The absolute upstream URL hidden in [base]'s query string, if any.
  static _Wrapped? _wrapped(String base) {
    final uri = Uri.tryParse(base);
    if (uri == null || !uri.hasQuery) return null;

    // Preferred parameter names first — no heuristics needed.
    for (final key in _wrapperKeys) {
      final values = uri.queryParametersAll[key];
      if (values == null) continue;
      for (final value in values) {
        final inner = _innerUrl(value);
        if (inner != null) return _Wrapped(uri, key, inner);
      }
    }

    // Unknown proxy: any parameter whose value is an absolute http(s) URL.
    for (final entry in uri.queryParametersAll.entries) {
      for (final value in entry.value) {
        final inner = _innerUrl(value);
        if (inner != null) return _Wrapped(uri, entry.key, inner);
      }
    }
    return null;
  }

  /// Accepts a (possibly still-encoded) query value → absolute http(s) URL.
  static String? _innerUrl(String value) {
    final direct = _absoluteUrl(value);
    if (direct != null) return direct.toString();
    // Double-encoded proxies (`url=https%253A%252F%252F…`) need one more pass.
    try {
      final once = Uri.decodeComponent(value);
      final decoded = _absoluteUrl(once);
      return decoded?.toString();
    } catch (_) {
      return null;
    }
  }

  static Uri? _absoluteUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null || !uri.hasScheme) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    if (uri.host.isEmpty) return null;
    return uri;
  }

  /// Same proxy, same provider/signature parameters, new inner target.
  static String _rewrap(_Wrapped wrapped, String inner) {
    final query = <String, List<String>>{};
    for (final entry in wrapped.base.queryParametersAll.entries) {
      query[entry.key] = List<String>.of(entry.value);
    }
    query[wrapped.key] = [inner];
    return wrapped.base.replace(queryParameters: query).toString();
  }

  static String _labelForHeight(int h) {
    if (h >= 2000) return '2160p';
    if (h >= 1300) return '1440p';
    if (h >= 900) return '1080p';
    if (h >= 600) return '720p';
    return '480p';
  }

  static String _labelForBitrate(int bps) {
    if (bps >= 20000000) return '2160p';
    if (bps >= 8000000) return '1080p';
    if (bps >= 3000000) return '720p';
    return '480p';
  }

  static int _numAfter(String line, String key) {
    final idx = line.indexOf(key);
    if (idx < 0) return 0;
    final rest = line.substring(idx + key.length);
    final m = RegExp(r'^\d+').firstMatch(rest);
    return int.tryParse(m?.group(0) ?? '') ?? 0;
  }

  static int? _resolutionHeight(String upperLine) {
    // NOTE: input is pre-uppercased, so the 'x' separator is 'X' here.
    final m = RegExp(r'RESOLUTION=\d+X(\d+)').firstMatch(upperLine);
    if (m == null) return null;
    return int.tryParse(m.group(1)!);
  }
}
