import 'package:flutter_test/flutter_test.dart';

import 'package:dizzy/models/stream/stream_model.dart';
import 'package:dizzy/services/stream/source_ranker.dart';

/// WS-D (v1.3.8 P4/P5/P6):
/// - one order authority shared by the sheet and the failover chain;
/// - first play consults what actually played last time;
/// - the promoted pair is an explicit temporary seed, not a scoring result.
void main() {
  StreamSource http(
    String addon, {
    String? url,
    String? name,
    List<Rendition> renditions = const [],
  }) {
    return StreamSource(
      url: url ?? 'https://cdn.example/$addon.mp4',
      addonName: addon,
      name: name,
      renditions: renditions,
    );
  }

  test('sheet order and failover order are the same list', () {
    const ctx = RankerContext();
    final input = <StreamSource>[
      http('fastaddon', name: '1080p 20 GB'),
      http('aaa', name: '480p'),
      http('rivestream', name: '1080p HLS'),
      StreamSource(
        addonName: 'vidfast',
        externalUrl: 'https://vidfast.vc/movie/1',
        behaviorHints: const {'dizzyEmbed': true},
      ),
      StreamSource(
        addonName: 'torrentio',
        infoHash: 'abc123',
        name: '2160p',
      ),
    ];

    final sheet = SourceRanker.orderForPlayback(input, ctx);
    final chain = SourceRanker.buildFailoverChain(input, ctx);

    expect(
      sheet.map(SourceRanker.fingerprint),
      chain.map(SourceRanker.fingerprint),
    );
  });

  test('a probe-dead source is dropped from failover but not from order', () {
    const ctx = RankerContext();
    final dead = http('aaa', name: '1080p')..probeDead = true;
    final alive = http('bbb', name: '480p');

    expect(SourceRanker.orderForPlayback([dead, alive], ctx), hasLength(2));
    final chain = SourceRanker.buildFailoverChain([dead, alive], ctx);
    expect(chain.map((s) => s.addonName), ['bbb']);
  });

  test('addon install order no longer overrides quality', () {
    const ctx = RankerContext();
    final earlyLow = http('aaa-addon', name: '480p');
    final lateHigh = http('zzz-addon', name: '1080p');

    final ordered = SourceRanker.orderForPlayback([earlyLow, lateHigh], ctx);
    expect(ordered.first.addonName, 'zzz-addon');
  });

  test('first play prefers the exact stream that played last time', () {
    final known = http('flaxmovies', url: 'https://cdn.example/known.m3u8');
    final sameAddonOther = http(
      'flaxmovies',
      url: 'https://cdn.example/other.m3u8',
      name: '1080p',
    );
    final ctx = RankerContext(
      lastGoodByAddon: {
        'flaxmovies': SourceRanker.fingerprint(known),
      },
    );

    expect(SourceRanker.explain(known, ctx)['lastGoodExact'], 20);
    expect(SourceRanker.explain(sameAddonOther, ctx)['lastGoodExact'], 0);
    expect(
      SourceRanker.pickFirst([sameAddonOther, known], ctx),
      same(known),
    );
  });

  test('an unknown history map changes nothing', () {
    const ctx = RankerContext();
    final source = http('flaxmovies');
    expect(SourceRanker.explain(source, ctx)['lastGoodExact'], 0);
    expect(SourceRanker.explain(source, ctx)['addonHistory'], 0);
  });

  test('the promoted pair still leads every other HTTP source', () {
    const ctx = RankerContext();
    final best = http('superaddon', name: '2160p 10 GB');
    final promoted = http('flaxmovies', name: '480p');

    final ordered = SourceRanker.orderForPlayback([best, promoted], ctx);
    expect(ordered.first.addonName, 'flaxmovies');
  });
}
