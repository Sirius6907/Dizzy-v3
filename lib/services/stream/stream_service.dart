import 'dart:async';

import '../../models/addon/addon.dart';
import '../../models/stream/stream_model.dart';
import '../addon/addon_manager.dart';
import 'stream_addon_service.dart';
import '../scraper/stream_scraper.dart';
import '../scraper/sites/knaben.dart';
import '../scraper/sites/torrent_galaxy.dart';
import '../scraper/sites/fourkhdhub.dart';
import '../scraper/sites/xdownloader.dart';
import '../scraper/sites/videasy.dart';
import '../scraper/sites/vidsrc.dart';
import '../scraper/sites/multiembed.dart';
import '../scraper/sites/vidcore.dart';
import '../scraper/sites/flystream.dart';
import '../scraper/sites/movienight.dart';
import '../scraper/sites/downloadeverything.dart';
import '../scraper/sites/movy.dart';
import '../scraper/sites/vuflix.dart';
import '../scraper/sites/rivestream.dart';
import '../scraper/sites/cinejoy.dart';
import '../scraper/sites/dulo.dart';
import '../scraper/sites/vidup.dart';
import '../scraper/sites/flaxmovies.dart';
import '../scraper/sites/vidgod.dart';
import '../scraper/sites/vidfast.dart';
import '../scraper/sites/peestream.dart';
import '../scraper/sites/lookmovie.dart';
import '../scraper/sites/hexa.dart';
import '../scraper/sites/bcine.dart';
import '../scraper/sites/mapple.dart';
import '../scraper/sites/nova.dart';
import '../scraper/sites/megasource.dart';
import '../scraper/sites/purstream.dart';
import '../scraper/sites/vidapi.dart';
import '../scraper/sites/vidrock.dart';
import '../scraper/sites/vidvault.dart';
import '../scraper/sites/vidzee.dart';
import '../scraper/sites/cinesrc.dart';
import '../scraper/sites/cinesu.dart';
import '../scraper/sites/frame.dart';
import '../scraper/sites/fsharetv.dart';
import '../scraper/sites/fsonic.dart';
import '../scraper/sites/fsonline.dart';
import '../scraper/sites/kisskh.dart';
import '../scraper/sites/lmscript.dart';
import '../scraper/sites/meowtv.dart';
import '../scraper/sites/vidlink.dart';
import '../scraper/sites/vixsrc.dart';
import '../scraper/sites/xpass.dart';
import '../scraper/sites/a111477.dart';
import '../scraper/sites/vadapav.dart';
import '../scraper/sites/hindmoviez.dart';
import '../anime/anime_scraper_service.dart';
import '../anime/kitsu_resolver.dart';
import '../anime_arabic/anime_arabic_service.dart';
import '../anime_arabic/anime_arabic_extractor.dart';

/// Service that fetches playback streams from all installed Stremio addons
/// and built-in scrapers.
class StreamService {
  StreamService._();

  /// Scrapers whose upstream hosts are gone (2026-11-06 audit: DNS/timeout).
  /// Keeping them registered only burns the resolve budget; the verified
  /// default stream addons cover the same content.
  static const Set<String> retiredScrapers = {
    'bcine',
    'cinesrc',
    'cinesu',
    'downloadeverything',
    'hindmoviez',
    'lookmovie',
    'torrentgalaxy',
    'vidgod',
    'vidrock',
    'vidsrc',
    'vidvault',
    'vuflix',
    'vixsrc',
    'fsonline',
    'movy',
    // 2026-11-09 bulk live-probe (186 titles, new+old+series): 0 sources
    // everywhere — they only add latency to every scrape.
    'videasy',
    'vidcore',
    'fourkhdhub',
    'xdownloader',
    'cinejoy',
    'dulo',
    'flystream',
    'movienight',
    'mapple',
    'nova',
    'megasource',
    'purstream',
    'frame',
    'fsharetv',
    'fsonic',
    'kisskh',
    'meowtv',
    'xpass',
    // 2026-11-28 live probe: vadapav = NXDOMAIN (stremio.vadapav.mov),
    // peestream = 12s timeout on site + providers.peestream.in. Both fully
    // dead; they were still in the active whitelist and cost a 12s timeout
    // on every scrape.
    'vadapav',
    'peestream',
  };

  /// Scrapers registered in the app. RiveStream and FlaxMovies lead (the two
  /// verified end-to-end providers, in that order); the other nine are the
  /// non-retired built-ins, kept because two providers alone returned nothing
  /// for many titles. Dead ones still fall out via quarantine and remote kill.
  ///
  /// 2026-11-28 live probe: `vadapav` (NXDOMAIN on stremio.vadapav.mov) and
  /// `peestream` (12s timeout on both the site and providers.peestream.in)
  /// are fully dead. They stayed registered and burned a 12s timeout on every
  /// scrape, so they are dropped here. The scraper implementations remain in
  /// [builtInHttpScrapers] for re-testing; only registration is gated.
  static const Set<String> appActiveScrapers = {
    'rivestream',
    'flaxmovies',
    'a111477',
    'hexa',
    'lmscript',
    'multiembed',
    'vidapi',
    'vidfast',
    'vidlink',
    'vidup',
    'vidzee',
  };

  static void _reg(StreamScraper scraper) {
    final name = scraper.name.toLowerCase();
    if (retiredScrapers.contains(name)) return;
    if (!appActiveScrapers.contains(name)) return;
    ScraperManager.instance.registerScraper(scraper);
  }

  /// Every built-in HTTP scraper implementation, in the app's registration
  /// order.
  ///
  /// This is the single source of truth: [_registerBuiltInScrapers] registers
  /// this list (minus [retiredScrapers]) and tooling such as the source probe
  /// uses the same list. A retired site therefore stays reachable for
  /// re-testing without being reinstated in the app by accident.
  static List<StreamScraper> builtInHttpScrapers() => [
    // Priority order: the two verified providers answer first.
    RiveStreamScraper(),
    FlaxMoviesScraper(),
    A111477Scraper(),
    VadapavScraper(),
    HindMoviezScraper(),
    FourKHDHubScraper(),
    XDownloaderScraper(),
    VideasyScraper(),
    VidSrcScraper(),
    MultiEmbedScraper(),
    VidCoreScraper(),
    FlyStreamScraper(),
    MovieNightScraper(),
    DownloadEverythingScraper(),
    MovyScraper(),
    VuflixScraper(),
    CinejoyScraper(),
    DuloScraper(),
    VidUpScraper(),
    VidGodScraper(),
    VidFastScraper(),
    PeeStreamScraper(),
    LookMovieScraper(),
    HexaScraper(),
    BcineScraper(),
    MappleScraper(),
    NovaScraper(),
    MegaSourceScraper(),
    PurstreamScraper(),
    VidApiScraper(),
    VidRockScraper(),
    VidVaultScraper(),
    VidZeeScraper(),
    CineSrcScraper(),
    CineSuScraper(),
    FrameScraper(),
    FshareTvScraper(),
    FSonicScraper(),
    FSOnlineScraper(),
    KissKhScraper(),
    LMScriptScraper(),
    MeowTvScraper(),
    VidLinkScraper(),
    VixSrcScraper(),
    XPassScraper(),
  ];

  static void _registerBuiltInScrapers() {
    // Source of truth = builtin addon entry (kept in lockstep with the
    // Settings switch via AddonManager.toggleAddon). isP2pEnabled mirrors it.
    if (AddonManager.instance.isDizzyActive) {
      _reg(KnabenScraper());
      _reg(TorrentGalaxyScraper());
    } else {
      ScraperManager.instance.unregisterTorrentScrapers();
    }
    for (final scraper in builtInHttpScrapers()) {
      _reg(scraper);
    }
  }

  /// P2P off means P2P off, including for Stremio stream addons.
  ///
  /// Torrentio/TorrentsDB (shipped as default addons) answer only with swarm
  /// sources, and those bypass the built-in scraper gate — so with P2P turned
  /// off a torrent still won the race, started TorrServer and sat on
  /// "Gathering metadata & peers…" while the HTTP scrapers were working.
  /// Debrid links stream from a provider cache over HTTP, so they stay.
  static bool _p2pSourceAllowed(StreamSource source) {
    if (AddonManager.instance.isDizzyActive) return true;
    final hash = source.infoHash;
    return hash == null || hash.isEmpty || source.isDebrid;
  }

  /// Fetches streams from all active stream-capable addons for the given
  /// content type and ID.
  static Stream<StreamSource> fetchStreams({
    required String type,
    required String id,
    required String title,
    int? year,
    int? season,
    int? episode,
  }) {
    final controller = StreamController<StreamSource>();

    // 18+ Heaven: adult stream addons answer only when the gate is open.
    final addons = AddonManager.instance.activeStreamAddons
        .where(AddonManager.allowAddon)
        .toList(growable: false);
    final isHttpActive = AddonManager.instance.isDizzyHttpActive;

    if (addons.isEmpty && !isHttpActive) {
      controller.close();
      return controller.stream;
    }

    _registerBuiltInScrapers();

    int pending = addons.length + (isHttpActive ? 1 : 0);

    // A listener cancel does NOT set isClosed, so cancellation needs its own
    // flag — otherwise queued addons keep hitting the network after the user
    // has left the sheet (and every late result is buffered forever).
    var disposed = false;
    StreamSubscription<StreamSource>? scraperSub;
    Timer? budget;
    var closed = false;

    void closeOnce() {
      if (closed) return;
      closed = true;
      budget?.cancel();
      if (!controller.isClosed) controller.close();
    }

    // Hard resolve budget: past 20s the sheet shows what it already has, and
    // the scrape itself is cancelled (not just the UI stream).
    budget = Timer(const Duration(seconds: 20), () {
      scraperSub?.cancel();
      closeOnce();
    });

    controller.onCancel = () {
      disposed = true;
      budget?.cancel();
      scraperSub?.cancel();
    };

    // Built-in scrapers (if active)
    if (isHttpActive) {
      final isImdb = id.startsWith('tt');
      final cleanImdbId = isImdb ? id.split(':')[0] : null;

      scraperSub = ScraperManager.instance
          .scrapeAll(
            type: type,
            title: title,
            year: year,
            season: season,
            episode: episode,
            imdbId: cleanImdbId,
          )
          .listen(
            (source) {
              if (!disposed && !controller.isClosed) controller.add(source);
            },
            onDone: () {
              pending--;
              if (pending <= 0) closeOnce();
            },
          );
    }

    // P4: bounded addon pool — a flat window of 10 addon fetches. A worker
    // takes the next addon the moment its own fetch finishes, so addon #11
    // no longer waits for #10's whole wave. Close semantics unchanged.
    () async {
      const addonParallel = 10;
      final queue = List<InstalledAddon>.from(addons);

      Future<void> runAddon(InstalledAddon addon) async {
        try {
          final sources = await _fetchFromAddon(
            addon,
            type,
            id,
            season: season,
            episode: episode,
          );
          if (!disposed && !controller.isClosed) {
            for (final source in sources.where(_p2pSourceAllowed)) {
              controller.add(source);
            }
          }
        } catch (_) {
        } finally {
          pending--;
          if (pending <= 0) closeOnce();
        }
      }

      Future<void> worker() async {
        while (queue.isNotEmpty) {
          if (disposed || controller.isClosed) return;
          await runAddon(queue.removeAt(0));
        }
      }

      await Future.wait(
        List.generate(
          addons.length < addonParallel ? addons.length : addonParallel,
          (_) => worker(),
        ),
      );
    }();

    return controller.stream;
  }

  /// Fetches streams specifically for a targeted provider/addon that was previously used by the user.
  ///
  /// - If [targetAddonName] == 'DizzyHTTP' (legacy, pre-v1.2.0): scrapes all built-in alive HTTP scrapers.
  /// - If [targetAddonName] == 'Dizzy' (legacy): only built-in torrent scrapers.
  /// - If [targetAddonName] is a v1.2.0 site key (e.g. 'flystream'): prefers that scraper, falls back to full pool.
  /// - If [targetAddonName] matches a Stremio addon (e.g. 'Torrentio', 'CyberFlix'): Only calls that specific addon.
  static Stream<StreamSource> fetchStreamsForTargetAddon({
    required String targetAddonName,
    required String type,
    required String id,
    required String title,
    int? year,
    int? season,
    int? episode,
  }) {
    final controller = StreamController<StreamSource>();
    final normalizedTarget = targetAddonName.trim().toLowerCase();

    final isArabicAnime =
        id.startsWith('arabic_anime:') ||
        normalizedTarget == 'arabicanime' ||
        normalizedTarget.contains('arabic');

    if (isArabicAnime) {
      () async {
        try {
          String slug = '';
          if (id.startsWith('arabic_anime:')) {
            final parts = id.split(':');
            if (parts.length >= 2) slug = parts[1];
          } else if (id.isNotEmpty) {
            slug = id;
          }
          if (slug.isEmpty && title.isNotEmpty) {
            final searchResults = await AnimeArabicService.instance.search(
              title,
            );
            if (searchResults.isNotEmpty) {
              slug = searchResults.first.slug;
            }
          }
          final epNum = episode ?? 1;
          if (slug.isNotEmpty) {
            final details = await AnimeArabicService.instance.getDetails(slug);
            final targetEp = details.episodes.firstWhere(
              (e) => e.number == epNum,
              orElse: () => ArabicEpisode(
                number: epNum,
                title: 'الحلقة $epNum',
                encodedHref: '',
                watchPath: '/e/$slug-$epNum#tok',
              ),
            );
            final hits = await AnimeArabicExtractor.instance.resolveEpisode(
              targetEp,
            );
            final sources = AnimeArabicExtractor.toSources(
              hits,
              animeTitle: details.title,
              episodeNumber: epNum,
            );
            for (final s in sources) {
              if (!controller.isClosed) controller.add(s);
            }
          }
        } catch (_) {}
        if (!controller.isClosed) controller.close();
      }();
      return controller.stream;
    }

    // Check if targeting general anime providers
    final isAnime =
        type == 'anime' ||
        id.startsWith('anilist:') ||
        normalizedTarget == 'megaplay' ||
        normalizedTarget == 'anidb' ||
        normalizedTarget == 'watchhentai' ||
        normalizedTarget == 'hentaini' ||
        normalizedTarget == 'anime';

    if (isAnime) {
      int? anilistId;
      if (id.startsWith('anilist:')) {
        final parts = id.split(':');
        if (parts.length >= 2) {
          anilistId = int.tryParse(parts[1]);
        }
      }
      return AnimeScraperService.instance.scrapeStreamsByDetails(
        title: title,
        anilistId: anilistId,
        episodeNumber: episode ?? 1,
      );
    }

    // Check if targeting built-in DizzyHTTP / Dizzy
    // v1.2.0-P1: Continue Watching stores unique site keys (e.g. 'flystream',
    // 'vidsrc') but ALSO legacy 'DizzyHTTP' (pre-v1.2.0). DizzyHTTP = run the
    // full HTTP pool; a unique key = filter that scraper's sources after the
    // run. Legacy 'Dizzy' = torrent-only filter. Zero-match targets fall back
    // to the general fetch (never an empty screen).
    final isLocalDizzyTorrent = normalizedTarget == 'dizzy';
    final isLegacyHttpPool =
        normalizedTarget == 'dizzyhttp' ||
        (normalizedTarget.contains('dizzy') && !isLocalDizzyTorrent);

    // A unique v1.2.0 site key (e.g. 'flystream') = prefer that scraper's
    // sources, fall back to the full pool when it yields nothing.
    final isUniqueSiteKey =
        !isLegacyHttpPool &&
        !isLocalDizzyTorrent &&
        ScraperManager.instance.hasScraper(normalizedTarget);

    if (isLegacyHttpPool || isLocalDizzyTorrent || isUniqueSiteKey) {
      _registerBuiltInScrapers();

      final isImdb = id.startsWith('tt');
      final cleanImdbId = isImdb ? id.split(':')[0] : null;
      final siteKeyFallback = <StreamSource>[];
      var siteKeyDirectHits = 0;

      StreamSubscription<StreamSource>? sub;
      controller.onCancel = () => sub?.cancel();

      sub = ScraperManager.instance
          .scrapeAll(
            type: type,
            title: title,
            year: year,
            season: season,
            episode: episode,
            imdbId: cleanImdbId,
          )
          .listen(
            (source) {
              if (!controller.isClosed) {
                // Legacy DizzyHTTP pool = HTTP-only; legacy Dizzy = torrents-only.
                if (isLegacyHttpPool &&
                    (source.infoHash != null && source.infoHash!.isNotEmpty)) {
                  return;
                }
                if (isLocalDizzyTorrent &&
                    (source.infoHash == null || source.infoHash!.isEmpty)) {
                  return;
                }
                // Unique site key: stash non-matching sources for fallback.
                if (isUniqueSiteKey &&
                    source.addonName.trim().toLowerCase() != normalizedTarget) {
                  siteKeyFallback.add(source);
                  return;
                }
                if (isUniqueSiteKey) siteKeyDirectHits++;
                controller.add(source);
              }
            },
            onError: (_) {},
            onDone: () {
              // Unique key with zero direct hits → release the fallback pool.
              if (isUniqueSiteKey &&
                  siteKeyDirectHits == 0 &&
                  !controller.isClosed) {
                for (final s in siteKeyFallback) {
                  controller.add(s);
                }
              }
              if (!controller.isClosed) controller.close();
            },
          );

      return controller.stream;
    }

    // Otherwise, find the matching Stremio addon.
    // 18+ Heaven: adult addons match only when the gate is open.
    final matchingAddons = AddonManager.instance.activeStreamAddons
        .where(
          (a) =>
              AddonManager.allowAddon(a) &&
              (a.manifest.name.toLowerCase() == normalizedTarget ||
                  a.manifest.name.toLowerCase().contains(normalizedTarget) ||
                  normalizedTarget.contains(a.manifest.name.toLowerCase())),
        )
        .toList();

    if (matchingAddons.isNotEmpty) {
      final matchingAddon = matchingAddons.first;
      () async {
        var fetchType = type;
        var fetchId = id;
        // Anime pages carry an AniList id; addons understand Kitsu. Resolve
        // once so the panel keeps working instead of showing "No streams".
        if (id.startsWith('anilist:')) {
          final kitsuId = await KitsuResolver.instance.kitsuIdFor(
            anilistId: int.tryParse(id.substring('anilist:'.length)),
            titles: [title],
            year: year,
          );
          if (kitsuId != null) {
            fetchType = 'anime';
            fetchId = 'kitsu:$kitsuId';
          }
        }
        final sources = await _fetchFromAddon(
          matchingAddon,
          fetchType,
          fetchId,
          season: season,
          episode: episode,
        );
        if (!controller.isClosed) {
          for (final source in sources.where(_p2pSourceAllowed)) {
            controller.add(source);
          }
          await controller.close();
        }
      }();
    } else {
      // Fallback: If no exact addon match found, run general fetch
      return fetchStreams(
        type: type,
        id: id,
        title: title,
        year: year,
        season: season,
        episode: episode,
      );
    }

    return controller.stream;
  }

  /// Stremio stream path for an addon call.
  ///
  /// Series and anime addons need the episode in the ID itself
  /// (`series/tt123:1:2`, `anime/kitsu:123:53`); calling with the bare title
  /// ID returns nothing or the wrong episode.
  static String buildAddonStreamPath({
    required String type,
    required String id,
    int? season,
    int? episode,
  }) => StreamAddonService.buildPath(
    type: type,
    id: id,
    season: season,
    episode: episode,
  );

  static Future<List<StreamSource>> _fetchFromAddon(
    InstalledAddon addon,
    String type,
    String id, {
    int? season,
    int? episode,
  }) => StreamAddonService.fetchFrom(
    addon,
    type,
    id,
    season: season,
    episode: episode,
  );
}
