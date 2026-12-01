import 'dart:async';
import '../../models/stream/stream_model.dart';
import '../cloud/remote_config_service.dart';
import '../p2p/p2p_settings_service.dart';
import 'scraper_quarantine_service.dart';
import 'scraper_reporter.dart';
import '../errors/app_log.dart';

abstract class StreamScraper {
  String get name;

  /// True for torrent/P2P scrapers (Knaben, TorrentGalaxy). Used instead of
  /// string-matching `name == 'Dizzy'` — every HTTP scraper now has a unique
  /// name, so identity comparison on names is unreliable for type checks.
  bool get isTorrentScraper => false;

  /// True when this source reliably indexes releases from the current year.
  /// New-release titles are tried against these FIRST (the resolve budget is
  /// 20s, so ordering — not raw count — decides whether a 2026 movie gets a
  /// stream at all). Only set this where live probing proved it.
  bool get indexesNewReleases => false;

  /// Tie-breaker inside each ordering group (higher = earlier). Default 50;
  /// a proven-fast, high-yield source may raise it, a slow/partial one lower.
  int get priority => 50;

  /// Yields sources progressively one-by-one as they are resolved.
  Stream<StreamSource> scrapeStream({
    required String type,
    required String title,
    int? year,
    int? season,
    int? episode,
    String? imdbId,
  }) async* {
    final list = await scrape(
      type: type,
      title: title,
      year: year,
      season: season,
      episode: episode,
      imdbId: imdbId,
    );
    for (final s in list) {
      yield s;
    }
  }

  /// Bulk scrape fallback.
  Future<List<StreamSource>> scrape({
    required String type,
    required String title,
    int? year,
    int? season,
    int? episode,
    String? imdbId,
  }) async {
    return [];
  }
}

class ScraperManager {
  ScraperManager._internal();
  static final ScraperManager instance = ScraperManager._internal();

  final List<StreamScraper> _scrapers = [];
  bool get hasScrapers => _scrapers.isNotEmpty;

  /// v1.2.0-P2 (T2.1): read-only snapshot for the Sources health dashboard.
  List<StreamScraper> get scrapers => List.unmodifiable(_scrapers);

  void registerScraper(StreamScraper scraper) {
    if (!_scrapers.any((s) => s.runtimeType == scraper.runtimeType)) {
      _scrapers.add(scraper);
    }
  }

  void unregisterTorrentScrapers() {
    _scrapers.removeWhere((s) => s.isTorrentScraper);
  }

  /// True when a scraper with this (case-insensitive) unique name is registered.
  bool hasScraper(String name) {
    final key = name.trim().toLowerCase();
    if (key.isEmpty) return false;
    return _scrapers.any((s) => s.name.toLowerCase() == key);
  }

  /// True when [addonName] belongs to a registered built-in HTTP scraper
  /// (i.e. NOT a torrent scraper and NOT an external Stremio addon).
  /// Used by UI filters (e.g. "DizzyHTTP addon disabled" toggle).
  bool isBuiltinHttpSource(String addonName) {
    final key = addonName.trim().toLowerCase();
    if (key.isEmpty) return false;
    return _scrapers.any(
      (s) => !s.isTorrentScraper && s.name.toLowerCase() == key,
    );
  }

  Stream<StreamSource> scrapeAll({
    required String type,
    required String title,
    int? year,
    int? season,
    int? episode,
    String? imdbId,
  }) {
    final controller = StreamController<StreamSource>();
    var cancelled = false;
    final subs = <StreamSubscription<StreamSource>>[];

    // Downstream cancelled (user left the sheet): stop pulling from running
    // scrapers and launch nothing further.
    controller.onCancel = () {
      cancelled = true;
      final pending = List<StreamSubscription<StreamSource>>.from(subs);
      subs.clear();
      for (final sub in pending) {
        sub.cancel();
      }
    };

    // v1.1.9 (Task 19): snapshot per scrape — mid-scrape P2P toggles apply
    // on the NEXT scrape by design (consistent source set per run).
    final p2pAllowed = P2pSettingsService.isP2pEnabled.value;
    var activeScrapers = _scrapers.where((s) {
      if (!p2pAllowed && s.isTorrentScraper) {
        return false;
      }
      // F0 (v1.1.9): dead scraper quarantine — skip dead endpoints, retry after 7d
      if (ScraperQuarantineService.isQuarantined(s.name)) {
        return false;
      }
      // v1.2.0-ADMIN: remote kill map from dashboard — admin-killed scrapers
      // are skipped app-wide within ~1h (remote config cache TTL).
      if (RemoteConfigService.isKilled(s.name)) {
        return false;
      }
      return true;
    }).toList();

    // New-release ordering (2026-11-09): only the first ~10 scrapers run in
    // the initial window, so a 2026 title must hit the sources that actually
    // index this year before the pool fills with slow/archival sites.
    _sortForReleaseRecency(activeScrapers, year);

    // P2P off → the promoted pair is the first-priority streaming source
    // for every title. They are moved to the head of the pool so their
    // answers reach the autoplay race before any other scraper.
    // Promoted pair leads the pool with P2P ON as well (this used to run only
    // when P2P was off, so 13 scrapers plus torrent addons outran the two
    // providers that actually answer). Their order is the priority order.
    if (activeScrapers.isNotEmpty) {
      final promoted = <StreamScraper>[];
      final rest = <StreamScraper>[];
      for (final s in activeScrapers) {
        (promotedScrapers.contains(s.name.trim().toLowerCase())
                ? promoted
                : rest)
            .add(s);
      }
      // Strict priority order (RiveStream, then FlaxMovies) survives the
      // release-recency sort above.
      promoted.sort(
        (a, b) => promotedScrapers
            .indexOf(a.name.trim().toLowerCase())
            .compareTo(promotedScrapers.indexOf(b.name.trim().toLowerCase())),
      );
      activeScrapers = [...promoted, ...rest];
    }

    if (activeScrapers.isEmpty) {
      controller.close();
      return controller.stream;
    }

    AppLog.d(
      '[ScraperManager] Scraping across ${activeScrapers.length} active scrapers (${activeScrapers.map((s) => s.runtimeType).join(", ")}) for "$title" (P2P enabled: $p2pAllowed)...',
    );

    // P4 (improved): bounded scraper pool. 40+ scrapers firing at once =
    // 40+ parallel HTTP sessions + parse isolates on a phone radio — the
    // pre-play RAM/net spike. Max 10 run together; the rest queue in order
    // and start as slots free. Overflow past the queue sheds silently
    // (slowest scrapers would lose the probe race anyway).
    const maxParallelScrapers = 10;
    const maxQueuedScrapers = 20;
    int pendingScrapers = activeScrapers.length;
    final seenHashes = <String>{};
    final seenUrls = <String>{};
    final queue = <StreamScraper>[];
    int running = 0;
    var shed = 0;

    void checkClose() {
      if (cancelled) return;
      if (pendingScrapers == 0 && !controller.isClosed) {
        controller.close();
      }
    }

    void pump() {
      while (running < maxParallelScrapers && queue.isNotEmpty) {
        if (cancelled || controller.isClosed) return;
        final scraper = queue.removeAt(0);
        running++;
        _runScraper(
          scraper,
          type: type,
          title: title,
          year: year,
          season: season,
          episode: episode,
          imdbId: imdbId,
          p2pAllowed: p2pAllowed,
          controller: controller,
          seenHashes: seenHashes,
          seenUrls: seenUrls,
          subs: subs,
          isCancelled: () => cancelled,
          onDone: () {
            running--;
            pendingScrapers--;
            checkClose();
            pump();
          },
        );
      }
      // Queue is drained below the parallel window but stragglers remain:
      // if everything running finished and queue is empty, close check runs
      // via onDone. Nothing else to do here.
    }

    for (final scraper in activeScrapers) {
      if (queue.length >= maxParallelScrapers + maxQueuedScrapers) {
        // Shed load: slowest/lowest-priority scrapers lose the race anyway.
        shed++;
        pendingScrapers--;
        continue;
      }
      queue.add(scraper);
    }
    if (shed > 0) {
      AppLog.d('[ScraperManager] shed $shed queued scrapers (pool full)');
    }
    checkClose();
    pump();

    return controller.stream;
  }

  /// Orders scrapers in place: new-release indexes first for a recent title,
  /// then by [StreamScraper.priority], preserving registration order on ties
  /// (Dart's sort is not stable, so the original index is the final key).
  ///
  /// [year] is the title's release year. "Recent" means this year or last;
  /// older titles keep the plain priority order, where archival sources win.
  static void _sortForReleaseRecency(List<StreamScraper> scrapers, int? year) {
    if (scrapers.length < 2) return;
    final nowYear = DateTime.now().year;
    final wantsNewReleases = year != null && year >= nowYear - 1;
    final order = List<int>.generate(scrapers.length, (i) => i);
    order.sort((a, b) {
      final sa = scrapers[a];
      final sb = scrapers[b];
      if (wantsNewReleases) {
        final na = sa.indexesNewReleases ? 0 : 1;
        final nb = sb.indexesNewReleases ? 0 : 1;
        if (na != nb) return na.compareTo(nb);
      }
      final byPriority = sb.priority.compareTo(sa.priority);
      if (byPriority != 0) return byPriority;
      return a.compareTo(b);
    });
    final sorted = [for (final i in order) scrapers[i]];
    for (var i = 0; i < scrapers.length; i++) {
      scrapers[i] = sorted[i];
    }
  }

  /// The providers the owner verified live against the real upstream
  /// (2026-11-16): RiveStream and FlaxMovies answer with playable HLS.
  /// When in-app P2P is OFF, they are the first-priority streaming sources
  /// for every title, so they must be scraped before the rest.
  /// Promoted providers in playback priority order: RiveStream first, then
  /// FlaxMovies. These two are the ones verified end-to-end against the real
  /// upstream; every other built-in scraper is queried after them.
  static const List<String> promotedScrapers = ['rivestream', 'flaxmovies'];

  /// Runs ONE scraper's stream into [controller] with dedup + quarantine
  /// votes. Extracted verbatim from the old inline loop so bounded pooling
  /// changes concurrency only — never scrape semantics.
  void _runScraper(
    StreamScraper scraper, {
    required String type,
    required String title,
    int? year,
    int? season,
    int? episode,
    String? imdbId,
    required bool p2pAllowed,
    required StreamController<StreamSource> controller,
    required Set<String> seenHashes,
    required Set<String> seenUrls,
    required List<StreamSubscription<StreamSource>> subs,
    required bool Function() isCancelled,
    required void Function() onDone,
  }) {
    if (isCancelled()) return;
    var yielded = 0;
    late final StreamSubscription<StreamSource> sub;
    sub = scraper
        .scrapeStream(
          type: type,
          title: title,
          year: year,
          season: season,
          episode: episode,
          imdbId: imdbId,
        )
        .listen(
          (source) {
            if (isCancelled() || controller.isClosed) return;
            yielded++;

            // v1.2.0-ADMIN: first success auto-heals local quarantine.
            if (yielded == 1) {
              ScraperQuarantineService.markSuccess(scraper.name);
            }

            // If P2P is disabled, strictly discard any torrent source
            if (!p2pAllowed &&
                (source.addonName == 'Dizzy' ||
                    (source.infoHash != null && source.infoHash!.isNotEmpty))) {
              return;
            }

            // Torrent sources pass directly with deduplication
            if (source.infoHash != null && source.infoHash!.isNotEmpty) {
              final hashLower = source.infoHash!.toLowerCase();
              if (seenHashes.contains(hashLower)) return;
              seenHashes.add(hashLower);
              controller.add(source);
              return;
            }

            final rawUrl = source.url ?? source.externalUrl;
            if (rawUrl != null && rawUrl.startsWith('http')) {
              if (seenUrls.contains(rawUrl)) return;
              seenUrls.add(rawUrl);
              controller.add(source);
            } else {
              controller.add(source);
            }
          },
          onError: (_) {
            // v1.2.0-ADMIN: error vote (throttled 24h server+client).
            // ignore: unawaited_futures
            ScraperReporter.reportError(scraper.name);
            // v1.2.0-P1 (T1.3): a throw = persistent failure signal → reset the
            // 7-day retry clock. Note: zero-yield (empty) does NOT quarantine —
            // a healthy scraper may simply have no sources for a niche title.
            // Empty results only send a throttled crowd vote via reportEmpty.
            ScraperQuarantineService.markFailed(scraper.name);
          },
          onDone: () {
            if (yielded == 0) {
              // v1.2.0-ADMIN: empty vote (throttled 24h server+client).
              // ignore: unawaited_futures
              ScraperReporter.reportEmpty(scraper.name);
            }
            subs.remove(sub);
            onDone();
          },
        );
    subs.add(sub);
  }
}
