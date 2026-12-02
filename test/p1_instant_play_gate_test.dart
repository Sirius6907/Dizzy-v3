import 'package:dizzy/models/stream/stream_model.dart';
import 'package:dizzy/pages/player/embed_webview_player.dart';
import 'package:dizzy/services/stream/instant_play_gate.dart';
import 'package:flutter_test/flutter_test.dart';

/// v1.3.8 P1: the probe race settles its winner exactly once. If the gate
/// then rejects that winner, nothing can ever fire again - the player shows a
/// black screen with no error and no retry. These tests pin the contract that
/// closes that hole.
void main() {
  StreamSource embed() => StreamSource(
    name: 'VidFast',
    addonName: 'vidfast',
    externalUrl: 'https://vidfast.vc/movie/550?autoPlay=true',
    title: 'VidFast',
    behaviorHints: const {'dizzyEmbed': true},
  );

  InstantPlayGate gate({bool autoplay = true}) =>
      InstantPlayGate(autoplayEnabled: () => autoplay, autoFailover: () => true);

  test('an embed is a valid candidate (externalUrl is its address)', () {
    expect(InstantPlayGate.isValidCandidate(embed()), isTrue);
  });

  test('an embed winner is offered playNow, not ignored', () {
    expect(gate().offer(embed()), InstantPlayDecision.playNow);
  });

  test('a verified winner with no address at all is still accepted', () {
    // Belt and braces: the race only verifies a source that passed its probe,
    // so the gate must never re-litigate that decision and settle into a
    // silent no-op.
    final winner = StreamSource(addonName: 'odd', title: 'odd');
    final g = gate();
    expect(g.offer(winner), InstantPlayDecision.ignore);
    expect(g.offerVerified(winner), InstantPlayDecision.playNow);
  });

  test('the first winner wins once; later sources never interrupt', () {
    final g = gate();
    expect(g.offerVerified(embed()), InstantPlayDecision.playNow);
    expect(g.offerVerified(embed()), InstantPlayDecision.ignore);
    expect(g.hasPlayed, isTrue);
  });

  test('autoplay off still suppresses a verified winner', () {
    expect(gate(autoplay: false).offerVerified(embed()),
        InstantPlayDecision.ignore);
  });

  test('the embed give-up latch fires exactly once', () {
    final latch = EmbedGiveUpLatch();
    expect(latch.hasFired, isFalse);
    expect(latch.tryFire(), isTrue);
    expect(latch.tryFire(), isFalse);
    expect(latch.tryFire(), isFalse);
    expect(latch.hasFired, isTrue);
  });
}
