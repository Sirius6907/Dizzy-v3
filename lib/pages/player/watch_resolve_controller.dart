import 'dart:async';

import '../../../models/stream/stream_model.dart';
import '../../../services/errors/app_log.dart';
import '../../../services/player/dub_mode_service.dart';
import '../../../services/stream/dub_filter.dart';
import '../../../services/stream/instant_play_gate.dart';
import '../../../services/stream/last_good_source_store.dart';
import '../../../services/stream/source_ranker.dart';
import '../../../services/stream/stream_health_checker.dart';
import '../../../services/stream/stream_probe_race.dart';
import '../../../services/stream/stream_relevance.dart';
import '../../../services/stream/stream_service.dart';

/// P17 — source-resolve pipeline extracted verbatim from `watch_screen.dart`
/// (god-file split, step 1). Zero behavior change: the screen owns the UI
/// list (`_sources`) + filters; this controller owns the scrape subscription,
/// dub-mode gating, 60ms batching, the autoplay probe race and the
/// English-fallback release. UI effects cross back via callbacks so this
/// file stays widget-free (unit-testable, no BuildContext).
class WatchResolveController {
  WatchResolveController({
    required this.type,
    required this.streamId,
    required this.title,
    this.year,
    this.season,
    this.episode,
    required this.mediaTitle,
    required this.embeddedStreams,
    required this.isMounted,
    required this.shouldAutoOpen,
    required this.hindiCountReader,
    required this.onBatch,
    required this.onLoadingDone,
    required this.onInstantOpen,
    required this.onEnglishFallback,
    this.scrapeOverride,
    this.hindiFirstWindow = const Duration(seconds: 4),
    this.probeFn,
    this.historyKey,
  });

  // ── Resolve inputs (were `widget.*` reads) ──────────────────────────
  final String type;
  final String streamId;
  final String title;
  final int? year;
  final int? season;
  final int? episode;
  final String mediaTitle;
  final List<StreamSource> embeddedStreams;

  // ── Screen bridges ─────────────────────────────────────────────────
  final bool Function() isMounted;
  final bool Function() shouldAutoOpen;
  final void Function(List<StreamSource> batch) onBatch;
  final void Function() onLoadingDone;
  final void Function(StreamSource source) onInstantOpen;
  final void Function() onEnglishFallback;

  /// Test-only seam: replaces the `StreamService.fetchStreams` subscription
  /// so unit tests can drive the pipeline without network. `null` in prod
  /// (identical behavior to the old inline code).
  final Stream<StreamSource>? scrapeOverride;

  /// How long a Hindi candidate gets to prove playable before explicit /
  /// default-English sources are released. Discovery itself may run 20s;
  /// a dead Hindi entry must not starve a working stream that whole time.
  final Duration hindiFirstWindow;

  /// P4 (v1.3.8): title-scoped key for [LastGoodSourceStore], so the first
  /// resolve can consult what actually played last time. Null in unit tests
  /// and anywhere the caller does not know the title id.
  final String? historyKey;

  /// Test seam for the health probe. Null uses the real checker.
  final Future<bool> Function(StreamSource source)? probeFn;

  // ── Moved state (was `_pendingSources` / `_nonHindiPool` /
  // `_sourceBatchTimer` / `_autoplayRace` on the screen) ──────────────
  final List<StreamSource> _pending = [];
  final List<StreamSource> _nonHindiPool = [];
  final List<StreamSource> _torrentCandidates = [];
  Timer? _batchTimer;
  Timer? _fallbackTimer;
  StreamProbeRace? _race;

  /// v1.3.5: an embed source is "alive" the moment it exists (there is nothing
  /// to probe), so offering it to the race immediately would make autoplay
  /// open a webview even when a direct stream answered 200 ms later. Direct
  /// sources get this head start; if none is alive, the embed still opens.
  static const embedRaceHeadStart = Duration(seconds: 3);
  final List<Timer> _embedRaceTimers = [];
  bool _hindiWon = false;

  /// How long the first verified source waits for rivals before the same
  /// ranker that orders failover decides what plays. Short enough that a
  /// slow second provider cannot delay a good stream by much, long enough
  /// for a fast one to beat a heavier file that verified first.
  static const Duration _selectionWindow = Duration(milliseconds: 1200);

  /// P4 (v1.3.8): what played last time for this title, loaded once per
  /// resolve. Empty for tests and for a first-ever play.
  Map<String, String> _history = const {};

  RankerContext get _rankerContext => RankerContext(
    preferredLang: DubModeService.isHindi ? 'hindi' : null,
    lastGoodByAddon: _history,
  );
  bool _fallbackReleased = false;

  /// First exposure waits for this window so a fast HTTP source that lands a
  /// few hundred ms later can outrank an early torrent that would stall.
  static const Duration _exposureWindow = Duration(milliseconds: 400);
  bool _exposureWindowOpen = true;

  /// F1: "first valid source wins" lives here, not in the race. The race
  /// answers "which source is alive?"; the gate answers "should this
  /// source open playback right now, or is the race already won?" — so a
  /// second verified source can never interrupt the first.
  late final InstantPlayGate _autoplayGate = InstantPlayGate(
    autoplayEnabled: shouldAutoOpen,
    autoFailover: () => true, // failover is the player's business
  );

  /// Moved verbatim: old `_WatchScreenState._loadStreams`.
  Future<void> start() async {
    // ── Instant autoplay race (Phase 1) ─────────────────────────────
    // Every scraped source is health-probed in parallel; the FIRST one
    // verified alive auto-opens the player (unless the user has already
    // picked a source or autoplay is disabled in settings).
    if (shouldAutoOpen() && historyKey != null) {
      // P4: first play consults history. A prefs read of a few ms is cheap
      // next to starting on a source that already proved it works.
      _history = await LastGoodSourceStore.addonHistoryFor(
        titleKey: historyKey!,
        episodeKey: (season != null && episode != null)
            ? '${historyKey!}:S${season}E$episode'
            : null,
      );
    }
    if (shouldAutoOpen()) {
      final race = StreamProbeRace(
        probeFn: probeFn ?? StreamHealthChecker.isAlive,
        // Promoted providers are already the best tier: they win on arrival
        // instead of sitting out the ranked window.
        isPromoted: SourceRanker.isPromoted,
        // Ranked first play: arrival order no longer decides. Provider
        // priority, container, codec, size and seeders pick the source — the
        // same order failover will walk afterwards.
        selectionWindow: _selectionWindow,
        selectWinner: (verified) {
          final picked = SourceRanker.pickFirst(verified, _rankerContext);
          if (picked != null && verified.length > 1) {
            AppLog.d(
              '[Autoplay] ranked winner: ${picked.addonName} / ${picked.name} '
              'from ${verified.length} verified',
            );
          }
          return picked;
        },
      );
      _race = race;

      // Embedded debrid streams are offered further below (after the
      // dub-mode gate) so Hindi mode only races hindi-tagged links.

      race.winner.then((src) {
        if (!isMounted()) return;
        if (src == null) {
          // Nothing HTTP/embed answered at all - torrents are the only
          // option left, and only the ones the probe did not kill.
          _maybeAutoplayTorrent();
          return;
        }
        if (DubModeService.isHindi && !_fallbackReleased) _hindiWon = true;
        if (!shouldAutoOpen()) return;
        // F1: the gate takes the first valid source; later winners are
        // ignored so a slow-but-alive source can never cut in.
        //
        // v1.3.8 P1: this is the race winner, and the winner future settles
        // once. Asking the gate to re-validate it meant an embed (which
        // carries externalUrl, not url) was rejected here and the settled
        // future could never fire again - a permanent no-op. A verified
        // winner is accepted as-is; autoplay and single-win still apply.
        if (_autoplayGate.offerVerified(src) !=
            InstantPlayDecision.playNow) {
          return;
        }
        onInstantOpen(src);
      });
    }

    // 1. Immediately inject any embedded streams from the video (e.g. Torbox/Debrid direct streams)
    if (embeddedStreams.isNotEmpty) {
      final embedded = embeddedStreams.where(_isRelevant).toList();
      if (embedded.isEmpty) {
        // Everything embedded belongs to another show/episode — fall through
        // to the scraped stream instead of playing the wrong content.
      } else if (DubModeService.isHindi) {
        // Dub-mode gate: Hindi mode pe embedded debrid links bhi hindi-tagged honi
        // chahiye (strict same-language playback). Non-hindi embedded links
        // fallback pool mein jayengi — zero hindi mila to release ho jayengi.
        final embeddedHindi = filterByDubMode(
          embedded,
          hindi: true,
          mediaTitle: mediaTitle,
        );
        final embeddedOther = embedded
            .where((s) => !embeddedHindi.contains(s))
            .toList();
        _pending.addAll(embeddedHindi);
        if (embeddedHindi.isNotEmpty) {
          for (final s in embeddedHindi) {
            _race?.offerEmbedded(s);
          }
        }
        _nonHindiPool.addAll(embeddedOther);
        if (embeddedHindi.isNotEmpty) flush();
        _armFallbackDeadline();
      } else {
        _pending.addAll(embedded);
        for (final s in embedded) {
          _race?.offerEmbedded(s);
        }
        flush();
      }
    }

    try {
      final scrape =
          scrapeOverride ??
          StreamService.fetchStreams(
            type: type,
            id: streamId,
            title: title,
            year: year,
            season: season,
            episode: episode,
          );
      await for (final source in scrape) {
        if (!isMounted()) return;
        // Wrong show / wrong episode / conflicting year → never offer it to
        // autoplay or the picker. A provider answering "Nocturne (2026)" with
        // "Castlevania Nocturne (2023)" must not get a green light.
        if (!_isRelevant(source)) continue;
        if (source.isTorrent) _torrentCandidates.add(source);
        // ── Dub-mode gate ────────────────────────────────────────────
        // Hindi mode ON: sirf hindi-tagged sources UI list aur autoplay
        // race dono ko jaate hain (health probe bhi sirf unhi pe).
        // Baaki sources fallback pool mein rakhe jaate hain — agar scrape
        // complete hone tak ek bhi hindi source nahi mila, to English
        // default play ke liye release kar diye jaate hain.
        if (DubModeService.isHindi &&
            !source.hasAudioLanguage('hindi', mediaTitle: mediaTitle)) {
          _nonHindiPool.add(source);
          _armFallbackDeadline();
          continue;
        }
        _pending.add(source);
        _scheduleBatch();
        // 3+ verified-looking HTTP hits are enough to expose immediately.
        if (_pending.where(_isHttpLike).length >= 3) flush();
        // Parallel health probe for the autoplay race (never blocks UI).
        // Embeds wait for the direct-source head start (see [embedRaceHeadStart]).
        if (source.isEmbedSource) {
          _embedRaceTimers.add(
            Timer(embedRaceHeadStart, () {
              if (isMounted()) _race?.offer(source);
            }),
          );
        } else {
          // Hindi mode: everything reaching the race here is hindi-tagged
          // (the dub gate holds non-hindi in the fallback pool), so a
          // verified live Hindi must win outright — the promoted hold
          // would leave it verified-but-unresolved while the fallback
          // deadline releases English around it.
          _race?.offer(source, winOnVerify: DubModeService.isHindi);
        }
      }
    } catch (_) {}

    flush();

    // ── Dub-mode English fallback ─────────────────────────────────
    // Hindi mode ON thi lekin ek bhi hindi source nahi mila — English
    // default play karo + user ko ek baar notice kar do.
    if (DubModeService.isHindi && _nonHindiPool.isNotEmpty) {
      // NOTE: hindi-count is computed by the screen (it owns `_sources`);
      // the screen reports back through [reportHindiCount].
      if (_screenHindiCount == 0) _releaseEnglishFallback(notify: true);
      _nonHindiPool.clear();
    }

    _fallbackTimer?.cancel();
    _race?.closeDrain();
    if (isMounted()) onLoadingDone();
  }

  /// Torrent fallback for titles where NOTHING HTTP answered (the race
  /// resolved to null). Never called while a stream is playing, so a torrent
  /// can no longer pre-empt a working HTTP source.
  ///
  /// Seeders remain a hard gate — a 0-seeder torrent only guarantees a
  /// spinner — and unknown counts come last. Inside each group the same
  /// ranker as failover orders them, so a fast-start MP4 outranks a heavy
  /// MKV/HEVC at equal swarm size.
  void _maybeAutoplayTorrent() {
    if (!shouldAutoOpen() || _autoplayGate.hasPlayed) return;
    final viable = _torrentCandidates.where((s) => !s.probeDead).toList();
    if (viable.isEmpty) {
      if (_torrentCandidates.isNotEmpty) {
        AppLog.d('[Autoplay] every torrent probed dead - showing the picker');
      }
      return;
    }
    final seeded = viable.where((s) => (s.seeders ?? 0) > 0).toList();
    final unknown = viable.where((s) => s.seeders == null).toList();
    final candidates = <StreamSource>[
      ...SourceRanker.order(seeded, _rankerContext),
      ...SourceRanker.order(unknown, _rankerContext),
    ];
    for (final torrent in candidates.take(3)) {
      if (_autoplayGate.offer(torrent) == InstantPlayDecision.playNow) {
        AppLog.d(
          '[Autoplay] torrent fallback: ${torrent.addonName} / '
          '${torrent.name} (${torrent.seeders ?? "?"} seeders)',
        );
        onInstantOpen(torrent);
        return;
      }
    }
  }

  bool _isRelevant(StreamSource source) => StreamRelevance.isRelevant(
    source: source,
    title: title,
    year: year,
    season: season,
    episode: episode,
  );

  /// Starts the one-shot playable-Hindi deadline. Armed only when autoplay
  /// is racing: without a race there is no "winner" to wait for, and the
  /// discovery-end check stays the only fallback trigger.
  void _armFallbackDeadline() {
    if (_fallbackTimer != null || _fallbackReleased || _race == null) return;
    _fallbackTimer = Timer(hindiFirstWindow, () {
      if (!isMounted() || _fallbackReleased || _hindiWon) return;
      _releaseEnglishFallback(notify: true);
    });
  }

  /// Releases held non-Hindi sources to the list and the race. Explicit
  /// English is offered first; untagged/default-audio and other languages
  /// follow so a mislabelled pool still has something playable.
  void _releaseEnglishFallback({required bool notify}) {
    if (_fallbackReleased) return;
    _fallbackReleased = true;
    _fallbackTimer?.cancel();
    _fallbackTimer = null;
    if (_nonHindiPool.isEmpty) return;

    final ranked = List<StreamSource>.of(_nonHindiPool);
    _sortForExposure(ranked);
    final explicitEnglish = ranked
        .where((s) => s.hasAudioLanguage('english', mediaTitle: mediaTitle))
        .toList();
    final rest = ranked.where((s) => !explicitEnglish.contains(s));
    for (final s in [...explicitEnglish, ...rest]) {
      _pending.add(s);
      _race?.offer(s);
    }
    _nonHindiPool.clear();
    flush();
    if (notify && isMounted()) onEnglishFallback();
  }

  /// Last reader-seen hindi count in the screen's visible list
  /// (was an inline `_sources.where(...)` on the screen).
  int _screenHindiCount = 0;

  /// Reader the screen installs so the English-fallback check sees the
  /// visible hindi count (was an inline `_sources.where(...)` on the screen).
  int Function()? hindiCountReader;

  /// Moved verbatim: old `_WatchScreenState._flushPendingSources`
  /// (minus `setState` — the screen applies the batch in `onBatch`).
  void flush() {
    _batchTimer?.cancel();
    _batchTimer = null;
    _exposureWindowOpen = false;
    // Refresh the screen-visible hindi count on EVERY flush (even empty
    // ones) so the English-fallback check reads a live value.
    final reader = hindiCountReader;
    if (reader != null) _screenHindiCount = reader();
    if (!isMounted() || _pending.isEmpty) return;

    final batch = List<StreamSource>.of(_pending);
    _pending.clear();
    _sortForExposure(batch);
    onBatch(batch);
  }

  void _scheduleBatch() {
    if (_batchTimer != null) return;
    _batchTimer = Timer(
      _exposureWindowOpen ? _exposureWindow : const Duration(milliseconds: 60),
      flush,
    );
  }

  static bool _isHttpLike(StreamSource source) => _protocolTier(source) >= 2;

  /// https/HLS > plain HTTP > torrent. Everything else is treated as direct.
  static int _protocolTier(StreamSource source) {
    if (source.infoHash != null &&
        source.infoHash!.isNotEmpty &&
        !source.isDebrid) {
      return 0;
    }
    final url = (source.url ?? source.externalUrl ?? '').toLowerCase();
    if (url.contains('.m3u8') ||
        url.contains('/hls/') ||
        url.startsWith('https://')) {
      return 2;
    }
    if (url.startsWith('http://')) return 1;
    return 1;
  }

  /// P5/P6 (v1.3.8): the sheet uses the same order function as failover.
  /// Re-sorts in place so callers keep their list identity.
  void _sortForExposure(List<StreamSource> batch) {
    final sorted = SourceRanker.orderForPlayback(batch, _rankerContext);
    batch
      ..clear()
      ..addAll(sorted);
  }

  /// User tapped a source manually — stop the autoplay race (was inline
  /// `_autoplayRace?.dispose()` in `onUserPicked`).
  void cancelAutoplay() => _race?.dispose();

  void dispose() {
    _batchTimer?.cancel();
    _fallbackTimer?.cancel();
    for (final timer in _embedRaceTimers) {
      timer.cancel();
    }
    _embedRaceTimers.clear();
    _race?.dispose();
  }
}
