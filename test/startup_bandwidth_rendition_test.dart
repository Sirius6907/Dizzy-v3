import 'package:dizzy/models/stream/stream_model.dart';
import 'package:dizzy/services/player/startup_bandwidth_policy.dart';
import 'package:flutter_test/flutter_test.dart';

StreamSource _src({
  required String addon,
  String? quality,
  String url = 'https://cdn.example/a.m3u8',
  String? infoHash,
}) => StreamSource(
  name: quality ?? addon,
  title: quality ?? addon,
  url: infoHash == null ? url : null,
  infoHash: infoHash,
  addonName: addon,
);

const _ladder = [
  Rendition(label: '1080p', url: 'https://cdn.example/1080.m3u8', bitrate: 5000000),
  Rendition(label: '720p', url: 'https://cdn.example/720.m3u8', bitrate: 2800000),
  Rendition(label: '480p', url: 'https://cdn.example/480.m3u8', bitrate: 1000000),
];

void main() {
  group('pickRendition', () {
    test('fast link gets the top rung', () {
      expect(StartupBandwidthPolicy.pickRendition(_ladder, 25)?.label, '1080p');
    });

    test('mid link gets the rung it can actually feed', () {
      // 5 Mbps / 1.3 headroom = 3.85 Mbps: 720p fits, 1080p does not.
      expect(StartupBandwidthPolicy.pickRendition(_ladder, 5)?.label, '720p');
    });

    test('slow link falls to the floor, never above it', () {
      expect(StartupBandwidthPolicy.pickRendition(_ladder, 1.5)?.label, '480p');
    });

    test('link below every rung still caps at the lowest', () {
      expect(StartupBandwidthPolicy.pickRendition(_ladder, 0.6)?.label, '480p');
    });

    test('unmeasured link is never guessed', () {
      expect(StartupBandwidthPolicy.pickRendition(_ladder, null), isNull);
    });

    test('cap has headroom over the chosen rung', () {
      final chosen = StartupBandwidthPolicy.pickRendition(_ladder, 25)!;
      expect(
        StartupBandwidthPolicy.renditionCapBps(chosen),
        (5000000 * 1.1).round(),
      );
    });
  });

  group('pickStart step-up', () {
    test('same provider: 480p steps up to an affordable 1080p', () {
      final current = _src(addon: 'rivestream', quality: '480p');
      final hd = _src(addon: 'rivestream', quality: '1080p');
      final picked = StartupBandwidthPolicy.pickStart(
        current: current,
        candidates: [current, hd],
        mbps: 25,
      );
      expect(picked, same(hd));
    });

    test('cross provider only when its own provider has nothing higher', () {
      final current = _src(addon: 'rivestream', quality: '480p');
      final other = _src(addon: 'flaxmovies', quality: '1080p');
      final picked = StartupBandwidthPolicy.pickStart(
        current: current,
        candidates: [current, other],
        mbps: 25,
      );
      expect(picked, same(other));
    });

    test('same provider upgrade beats a cross-provider one', () {
      final current = _src(addon: 'rivestream', quality: '480p');
      final ownHd = _src(addon: 'rivestream', quality: '1080p');
      final otherHd = _src(addon: 'flaxmovies', quality: '1080p');
      final picked = StartupBandwidthPolicy.pickStart(
        current: current,
        candidates: [current, otherHd, ownHd],
        mbps: 25,
      );
      expect(picked, same(ownHd));
    });

    test('a rung the link cannot feed never wins the step-up', () {
      final current = _src(addon: 'rivestream', quality: '480p');
      final hd = _src(addon: 'rivestream', quality: '1080p');
      final picked = StartupBandwidthPolicy.pickStart(
        current: current,
        candidates: [current, hd],
        mbps: 4, // 1080p needs 12 Mbps
      );
      expect(picked, same(current));
    });

    test('a torrent never steps up over a playable HTTP source', () {
      final current = _src(addon: 'rivestream', quality: '480p');
      final torrent = _src(
        addon: 'torrentio',
        quality: '1080p',
        infoHash: 'abc123',
        url: '',
      );
      final picked = StartupBandwidthPolicy.pickStart(
        current: current,
        candidates: [current, torrent],
        mbps: 25,
      );
      expect(picked, same(current));
    });

    test('current source stays when it is already the best affordable', () {
      final current = _src(addon: 'rivestream', quality: '1080p');
      final lower = _src(addon: 'rivestream', quality: '480p');
      final picked = StartupBandwidthPolicy.pickStart(
        current: current,
        candidates: [current, lower],
        mbps: 25,
      );
      expect(picked, same(current));
    });
  });
}
