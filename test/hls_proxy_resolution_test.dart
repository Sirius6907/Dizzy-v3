import 'package:dizzy/services/player/hls_rendition_parser.dart';
import 'package:flutter_test/flutter_test.dart';

/// Regression cover for the live flaxmovies defect: the resolver saw
/// `…/proxy?url=<inner master>` as the base, so relative variant URIs turned
/// into `…/proxy/720/index.m3u8` (404) and the start gate measured nothing.
const _proxy =
    'https://api.freaky.thatis3word.dev/proxy'
    '?url=https%3A%2F%2Fvip.1x2.space%2Fplaylist%2Ftok%2Fmaster.m3u8'
    '&provider=xpass&sig=deadbeef';

Uri _u(String s) => Uri.parse(s);

void main() {
  group('plain (unwrapped) playlists', () {
    test('relative variant resolves against the master path', () {
      expect(
        HlsRenditionParser.resolveUrl(
          'https://cdn.example/hls/master.m3u8',
          '720/index.m3u8',
        ),
        'https://cdn.example/hls/720/index.m3u8',
      );
    });

    test('absolute variant is left untouched', () {
      const abs = 'https://other.cdn/720/index.m3u8';
      expect(
        HlsRenditionParser.resolveUrl(
          'https://cdn.example/hls/master.m3u8',
          abs,
        ),
        abs,
      );
    });

    test('empty URI is not playable', () {
      expect(HlsRenditionParser.resolveUrl(_proxy, '   '), '');
    });

    test('wrapped detection', () {
      expect(HlsRenditionParser.isWrapped(_proxy), isTrue);
      expect(
        HlsRenditionParser.isWrapped('https://cdn.example/hls/master.m3u8'),
        isFalse,
      );
    });
  });

  group('proxy-wrapped playlists', () {
    test('relative variant resolves against the inner URL and re-wraps', () {
      final out = _u(HlsRenditionParser.resolveUrl(_proxy, '720/index.m3u8'));
      // Same proxy endpoint…
      expect(out.host, 'api.freaky.thatis3word.dev');
      expect(out.path, '/proxy');
      // …inner target moved under the real origin…
      expect(
        out.queryParameters['url'],
        'https://vip.1x2.space/playlist/tok/720/index.m3u8',
      );
      // …and the routing/signature parameters survived.
      expect(out.queryParameters['provider'], 'xpass');
      expect(out.queryParameters['sig'], 'deadbeef');
    });

    test('absolute variant on the inner host is re-wrapped', () {
      final out = _u(
        HlsRenditionParser.resolveUrl(
          _proxy,
          'https://vip.1x2.space/playlist/tok/1080/index.m3u8',
        ),
      );
      expect(out.path, '/proxy');
      expect(
        out.queryParameters['url'],
        'https://vip.1x2.space/playlist/tok/1080/index.m3u8',
      );
    });

    test('absolute variant on a foreign host is left alone', () {
      const foreign = 'https://backup.cdn/x/480/index.m3u8';
      expect(
        HlsRenditionParser.resolveUrl(_proxy, foreign),
        foreign,
      );
    });

    test('segment inside a wrapped variant resolves against the inner path', () {
      final variant = HlsRenditionParser.resolveUrl(
        _proxy,
        '720/index.m3u8',
      );
      final segment = _u(
        HlsRenditionParser.resolveUrl(variant, 'seg-0001.ts'),
      );
      expect(segment.path, '/proxy');
      expect(
        segment.queryParameters['url'],
        'https://vip.1x2.space/playlist/tok/720/seg-0001.ts',
      );
      expect(segment.queryParameters['sig'], 'deadbeef');
    });

    test('query-only relative URI keeps the inner path', () {
      final out = _u(
        HlsRenditionParser.resolveUrl(
          _proxy,
          '?token=abc',
        ),
      );
      expect(
        out.queryParameters['url'],
        'https://vip.1x2.space/playlist/tok/master.m3u8?token=abc',
      );
    });

    test('double-encoded inner URL is decoded once more', () {
      const doubleEncoded =
          'https://api.freaky.thatis3word.dev/proxy'
          '?url=https%253A%252F%252Fvip.1x2.space%252Fplaylist%252Ftok'
          '%252Fmaster.m3u8&provider=xpass&sig=deadbeef';
      final out = _u(
        HlsRenditionParser.resolveUrl(doubleEncoded, '480/index.m3u8'),
      );
      expect(
        out.queryParameters['url'],
        'https://vip.1x2.space/playlist/tok/480/index.m3u8',
      );
    });

    test('unknown proxy parameter name is still detected', () {
      const unknown =
          'https://edge.example/fetch'
          '?target=https%3A%2F%2Forigin.example%2Fa%2Fmaster.m3u8&k=1';
      final out = _u(HlsRenditionParser.resolveUrl(unknown, 'b/index.m3u8'));
      expect(out.path, '/fetch');
      expect(
        out.queryParameters['target'],
        'https://origin.example/a/b/index.m3u8',
      );
      expect(out.queryParameters['k'], '1');
    });
  });

  group('parseMaster', () {
    const body = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=5000000,RESOLUTION=1920x1080
1080/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2800000,RESOLUTION=1280x720
720/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=1000000,RESOLUTION=854x480
480/index.m3u8
''';

    test('keeps all three rungs, best first', () {
      final rungs = HlsRenditionParser.parseMaster(body, _proxy);
      expect(rungs.map((r) => r.label), ['1080p', '720p', '480p']);
      expect(rungs.map((r) => r.bitrate), [5000000, 2800000, 1000000]);
    });

    test('every rung stays behind the proxy with the right inner target', () {
      final rungs = HlsRenditionParser.parseMaster(body, _proxy);
      for (final rung in rungs) {
        final uri = _u(rung.url);
        expect(uri.path, '/proxy');
        expect(uri.queryParameters['sig'], 'deadbeef');
        expect(
          uri.queryParameters['url'],
          startsWith('https://vip.1x2.space/playlist/tok/'),
        );
      }
      expect(
        _u(rungs.first.url).queryParameters['url'],
        'https://vip.1x2.space/playlist/tok/1080/index.m3u8',
      );
    });

    test('garbage in → empty out, never throws', () {
      expect(HlsRenditionParser.parseMaster('<html>403</html>', _proxy), isEmpty);
      expect(
        HlsRenditionParser.parseMaster(
          '#EXT-X-STREAM-INF:BANDWIDTH=1\n\n',
          _proxy,
        ),
        isEmpty,
      );
    });
  });
}
