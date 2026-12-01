import 'dart:async';
import '../../models/stream/stream_model.dart';
import 'stream_health_checker.dart';
import '../errors/app_log.dart';

/// A queued offer keeps its win-on-verify marker: a Hindi candidate held
/// behind the concurrency cap must still win outright when it launches.
class _QueuedProbe {
  final StreamSource source;
  final bool winOnVerify;
  const _QueuedProbe(this.source, this.winOnVerify);
}

/// Races health probes of many sources **in parallel** (never serialized).
///
/// The FIRST source that passes its health check wins the [winner] future —
/// used to trigger instant autoplay the millisecond a playable source is
/// verified, instead of waiting for an ordered scrape cascade.
///
/// Usage:
///   final race = StreamProbeRace(onVerifiedBatch: (b) => setState(...));
///   scrapeStream.listen((s) => race.offer(s), onDone: race.close);
///   final src = await race.winner; // null if none alive
class StreamProbeRace {
  /// Injectable probe function (tests stub latencies/dead sources).
  final Future<bool> Function(StreamSource source) probeFn;

  /// Marks the providers that must win the race.
  ///
  /// The first source that verifies alive normally wins, but a slower
  /// source from a promoted provider (RiveStream / FlaxMovies - the only
  /// two the owner verified live) must beat an earlier non-promoted one.
  /// The promoted candidate wins as soon as it verifies; if none ever
  /// verifies, the first non-promoted winner still wins.
  final bool Function(StreamSource source)? isPromoted;

  /// Opt-in ranked selection. When set, the first verified source no longer
  /// wins by arrival order: the race waits [selectionWindow] for rivals, then
  /// asks [selectWinner] which one should play. Zero/null keeps the legacy
  /// first-verified-wins behavior for every other caller.
  final StreamSource? Function(List<StreamSource> verified)? selectWinner;
  final Duration selectionWindow;

  /// How long a non-promoted winner waits for a promoted source to verify.
  static const Duration promotedWait = Duration(seconds: 3);

  /// Effective hold for a verified non-promoted winner. Defaults to
  /// [promotedWait]; callers with their own deadline (the hindi-first
  /// resolve controller) shrink it so a verified live source can always
  /// WIN before that deadline releases other sources.
  final Duration promotedWaitOverride;

  /// Emits batches of newly-verified sources for UI list updates.
  final void Function(List<StreamSource> batch)? onVerifiedBatch;

  /// How long to wait before flushing a verified batch to the UI.
  final Duration batchDelay;

  /// Max simultaneous health probes. Bounded to prevent socket floods.
  /// Budget: 8 concurrent (see project resource budgets — uncapped fan-out
  /// is a RAM bomb on low-end phones).
  static const int maxConcurrentProbes = 8;

  /// Probes queued past [maxConcurrentProbes] when the queue already holds
  /// this many are DROPPED.
  static const int maxQueueDepth = 120;

  final Completer<StreamSource?> _winnerCompleter = Completer<StreamSource?>();
  final List<StreamSource> verifiedSources = [];

  bool _closed = false;

  /// True once an alive source has been reported. New probes then stop
  /// competing with the player's first bytes (concurrency drops to 1).
  bool _winnerFound = false;

  /// Hard stop for the post-winner probe tail: whatever is still running
  /// three seconds after the winner is not worth the bandwidth.
  static const Duration _postWinnerProbeWindow = Duration(seconds: 3);
  Timer? _postWinnerTimer;

  /// True after [closeDrain]: no new offers accepted, but in-flight probes
  /// keep running until they finish (bounded by [_drainDeadline]).
  bool _draining = false;

  /// Safety net so a hung probe can never block the winner future forever.
  static const Duration _drainDeadline = Duration(seconds: 4);
  Timer? _drainTimer;
  Timer? _batchTimer;
  final List<StreamSource> _pendingUiBatch = [];
  int _inFlight = 0;
  final List<_QueuedProbe> _probeQueue = [];

  int get _maxConcurrent => _winnerFound ? 1 : maxConcurrentProbes;

  StreamProbeRace({
    this.probeFn = StreamHealthChecker.isAlive,
    this.isPromoted,
    this.selectWinner,
    this.selectionWindow = Duration.zero,
    this.onVerifiedBatch,
    this.batchDelay = const Duration(milliseconds: 80),
    Duration? promotedWaitOverride,
  }) : promotedWaitOverride = promotedWaitOverride ?? promotedWait;

  /// The first source that passed its health check, or null when [close]
  /// was called with no alive source. Never throws.
  Future<StreamSource?> get winner => _winnerCompleter.future;

  /// Offer a fresh scraped source. Fire-and-forget: probes run in
  /// parallel (bounded by [maxConcurrentProbes]) and never block the
  /// scrape stream. Extra sources wait in a capped queue.
  ///
  /// Probing CONTINUES after the winner so the manual sources list keeps
  /// filling for the user, but at concurrency 1 and only for a 3s tail —
  /// a 120-probe herd must never compete with the player's first bytes.
  ///
  /// [winOnVerify] marks a source that must win OUTRIGHT the moment its
  /// probe verifies — no promoted hold. Dub-mode: in Hindi mode every
  /// scraped candidate is hindi-tagged, and a verified live Hindi must
  /// beat the fallback deadline deterministically instead of sitting
  /// verified-but-held while English is released around it.
  void offer(StreamSource source, {bool winOnVerify = false}) {
    if (_closed || _draining) return;
    if (_inFlight >= _maxConcurrent) {
      if (_probeQueue.length >= maxQueueDepth) return; // shed load
      _probeQueue.add(_QueuedProbe(source, winOnVerify));
      return;
    }
    _launchProbe(source, winOnVerify);
  }

  void _launchProbe(StreamSource source, [bool winOnVerify = false]) {
    _inFlight++;
    unawaited(_probeAndMaybeWin(source, winOnVerify));
  }

  void _onProbeDone() {
    _inFlight--;
    if (_closed) {
      _probeQueue.clear();
      return;
    }
    if (_draining) {
      // Scrape finished: queued sources are stale — drop them, and settle
      // the winner as soon as the last in-flight probe lands.
      _probeQueue.clear();
      if (_inFlight <= 0) close();
      return;
    }
    while (_inFlight < _maxConcurrent && _probeQueue.isNotEmpty) {
      final queued = _probeQueue.removeAt(0);
      _launchProbe(queued.source, queued.winOnVerify);
    }
  }

  /// Offer a trusted direct source (e.g. embedded debrid links) that
  /// bypasses the health probe — the winner can fire in ~0ms.
  void offerEmbedded(StreamSource source) {
    if (_closed) return;
    unawaited(_winImmediately(source));
  }

  Future<void> _winImmediately(StreamSource source) async {
    if (_closed) return;
    verifiedSources.add(source);
    if (!_winnerCompleter.isCompleted) {
      _winnerCompleter.complete(source);
      _onWinnerReported();
    }
    _pendingUiBatch.add(source);
    _batchTimer ??= Timer(batchDelay, _flushUiBatch);
  }

  Future<void> _probeAndMaybeWin(StreamSource source, bool winOnVerify) async {
    bool alive;
    try {
      alive = await probeFn(source);
    } catch (_) {
      alive = false;
    }
    // Record the result BEFORE the drain countdown — _onProbeDone may
    // settle the winner via close() when the last probe lands, and a
    // verified source must never be dropped by that settle.
    if (alive) {
      if (_closed) {
        _onProbeDone();
        return;
      }
      verifiedSources.add(source);
      if (!_winnerCompleter.isCompleted) {
        final best = winOnVerify || (isPromoted?.call(source) ?? false);
        if (selectWinner == null) {
          // Legacy: promoted wins outright, everyone else waits out the hold.
          if (best) {
            _cancelPromotedWait();
            _completeWinner(source);
          } else if (_promotedWaitTimer == null) {
            _promotedWinner = source;
            _promotedWaitTimer = Timer(promotedWaitOverride, () {
              _promotedWaitTimer = null;
              final pending = _promotedWinner;
              _promotedWinner = null;
              if (pending != null) _completeWinner(pending);
            });
          }
        } else if (best) {
          // Already the best tier (promoted / verified Hindi): no reason to
          // make playback wait for the ranked window.
          _completeWinner(source);
        } else {
          _selectionTimer ??= Timer(selectionWindow, _finishSelection);
        }
      }
      // Batch UI updates so rapid-fire verified sources don't spam setState.
      _pendingUiBatch.add(source);
      _batchTimer ??= Timer(batchDelay, _flushUiBatch);
    } else {
      AppLog.d(
        '[StreamProbeRace] dead source dropped: '
        '${source.name ?? "?"} (${source.addonName})',
      );
    }
    _onProbeDone();
  }

  StreamSource? _promotedWinner;
  Timer? _promotedWaitTimer;
  Timer? _selectionTimer;

  void _completeWinner(StreamSource? source) {
    if (_winnerCompleter.isCompleted) return;
    _selectionTimer?.cancel();
    _selectionTimer = null;
    _winnerCompleter.complete(source);
    _onWinnerReported();
  }

  /// Ranked mode: hand every verified source to the ranker and play its pick.
  void _finishSelection() {
    _selectionTimer?.cancel();
    _selectionTimer = null;
    if (_winnerCompleter.isCompleted) return;
    if (verifiedSources.isEmpty) {
      _completeWinner(null);
      return;
    }
    final picked = selectWinner?.call(List.unmodifiable(verifiedSources));
    _completeWinner(picked ?? verifiedSources.first);
  }

  void _cancelPromotedWait() {
    _promotedWaitTimer?.cancel();
    _promotedWaitTimer = null;
    _promotedWinner = null;
  }

  void _flushUiBatch() {
    _batchTimer?.cancel();
    _batchTimer = null;
    if (_pendingUiBatch.isEmpty) return;
    final batch = List<StreamSource>.of(_pendingUiBatch);
    _pendingUiBatch.clear();
    onVerifiedBatch?.call(batch);
  }

  /// Winner is live: throttle everything still queued to concurrency 1 and
  /// arm the hard stop so the probe tail can't starve the actual playback.
  void _onWinnerReported() {
    if (_winnerFound || _closed) return;
    _winnerFound = true;
    _postWinnerTimer?.cancel();
    _postWinnerTimer = Timer(_postWinnerProbeWindow, () {
      if (!_closed) close();
    });
  }

  /// Scraping finished (onDone). Flush pending UI batch and settle the
  /// winner future if nothing passed.
  void close() {
    if (_closed) return;
    _closed = true;
    _draining = false;
    _drainTimer?.cancel();
    _drainTimer = null;
    _postWinnerTimer?.cancel();
    _postWinnerTimer = null;
    _promotedWaitTimer?.cancel();
    _promotedWaitTimer = null;
    _probeQueue.clear();
    _flushUiBatch();
    if (!_winnerCompleter.isCompleted) {
      if (selectWinner != null) {
        // Rank what verified before discovery ended instead of picking the
        // earliest arrival.
        _finishSelection();
      } else {
        // A verified non-promoted source must not be lost when the scrape
        // ends before the promoted wait expires.
        final pending = _promotedWinner;
        _promotedWinner = null;
        _winnerCompleter.complete(pending);
      }
    }
  }

  /// Scrape-done path (use this on `onDone`, NOT [close]).
  ///
  /// Stops accepting NEW offers but lets already-running probes finish, so
  /// a source verified a millisecond after the last scrape event still wins
  /// instead of being dropped (the old close-drop bug). Settles via [close]
  /// once in-flight probes land, or after [_drainDeadline] — whichever first.
  void closeDrain() {
    if (_closed || _draining) return;
    _draining = true;
    if (_inFlight <= 0) {
      close();
      return;
    }
    _drainTimer?.cancel();
    _drainTimer = Timer(_drainDeadline, () {
      if (!_closed) close(); // hung probe safety net
    });
  }

  /// Stop everything immediately (route disposed). Pending probes are
  /// ignored on completion via the `_closed` flag.
  void dispose() {
    close();
  }
}
