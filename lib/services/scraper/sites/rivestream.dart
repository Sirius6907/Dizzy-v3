import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../stream_scraper.dart';
import '../../../models/stream/stream_model.dart';
import 'tmdb_helper.dart';
import '../../errors/app_log.dart';

/// RiveStream Stream Scraper.
///
/// Scrapes multi-provider video streams (HLS/MP4) from RiveStream's backend
/// microservice (https://scrapper.rivestream.app/api/provider).
/// Excludes torrents, captions, and drive downloads.
class RiveStreamScraper extends StreamScraper {
  @override
  String get name => 'rivestream';

  /// Promoted provider: it resolves by TMDb id and answers with playable
  /// HLS, so it runs FIRST in the scrape pool (its sources reach the
  /// autoplay race before the slower providers answer).
  @override
  int get priority => 100;

  @override
  bool get indexesNewReleases => true;

  static const _apiBase = 'https://scrapper.rivestream.app';
  static const _referer = 'https://www.rivestream.app/';
  static const _origin = 'https://www.rivestream.app';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';

  static const _defaultHeaders = {
    'User-Agent': _ua,
    'Referer': _referer,
    'Origin': _origin,
    'Accept': 'application/json, text/plain, */*',
  };

  /// Last-resort provider names, captured from a live `/api/providers`
  /// response on 2026-12-02 (34 names). Only used when the live list cannot
  /// be fetched twice; the previous 11-name list was stale - 6 of those names
  /// no longer exist upstream, so a transport reset produced zero sources
  /// (v1.3.8 P2).
  @visibleForTesting
  static const List<String> fallbackProviders = [
    'riven',
    'sevyn',
    'borea',
    'mirex',
    'heron',
    'hera',
    'astron',
    'edgen',
    'polara',
    'seaton',
    'vegaso',
    'atlan',
    'triton',
    'tychon',
    'hadron',
    'theon',
    'oberon',
    'fortress',
    'kismet',
    'rift',
    'valiant',
    'sentinel',
    'mirage',
    'prometheus',
    'lumen',
    'horizon',
    'auris',
    'pulse',
    'bellatrix',
    'primetime',
    'primevids',
    'citadel',
    'apollo',
    'asiacloud',
  ];

  /// One attempt at the live provider list. Returns null on any failure so
  /// the caller can retry; the reason is logged instead of swallowed
  /// (v1.3.8 P2). Null is never confused with "the list is empty".
  @visibleForTesting
  static Future<List<String>?> fetchLiveProviders(http.Client client) async {
    try {
      final res = await client
          .get(
            Uri.parse('$_apiBase/api/providers'),
            headers: _defaultHeaders,
          )
          .timeout(const Duration(seconds: 3));
      if (res.statusCode != 200) {
        AppLog.d('[RiveStreamScraper] provider list http=${res.statusCode}');
        return null;
      }
      final data = jsonDecode(res.body);
      List<String>? names;
      if (data is Map && data['data'] is List) {
        names = (data['data'] as List).map((e) => e.toString()).toList();
      } else if (data is List) {
        names = data.map((e) => e.toString()).toList();
      }
      if (names == null || names.isEmpty) {
        AppLog.d('[RiveStreamScraper] provider list empty or malformed');
        return null;
      }
      return names;
    } catch (e) {
      AppLog.d('[RiveStreamScraper] provider list failed: $e');
      return null;
    }
  }

  /// The live list, retried once, then the captured constants. Kept separate
  /// from [scrapeStream] so the retry contract is unit-testable without the
  /// network (v1.3.8 P2).
  @visibleForTesting
  static Future<List<String>> discoverProviders(http.Client client) async {
    final first = await fetchLiveProviders(client);
    if (first != null) return first;
    final second = await fetchLiveProviders(client);
    if (second != null) return second;
    AppLog.d(
      '[RiveStreamScraper] live provider list unavailable after retry - '
      'using ${fallbackProviders.length} captured names',
    );
    return fallbackProviders;
  }

  @override
  Stream<StreamSource> scrapeStream({
    required String type,
    required String title,
    int? year,
    int? season,
    int? episode,
    String? imdbId,
  }) {
    final controller = StreamController<StreamSource>();
    final isTv = (type == 'series' || type == 'tv');
    final mediaType = isTv ? 'tv' : 'movie';

    () async {
      try {
        final tmdbId = await TmdbHelper.resolveTmdbId(
          imdbId: imdbId,
          title: title,
          type: mediaType,
          year: year,
        );

        if (tmdbId == null || tmdbId <= 0) {
          AppLog.d(
            '[RiveStreamScraper] Could not resolve TMDb ID for "$title"',
          );
          controller.close();
          return;
        }

        AppLog.d(
          '[RiveStreamScraper] Starting concurrent scrape for "$title" (tmdb: $tmdbId, S:${season}E:$episode)',
        );

        // Discover active providers dynamically. One retry covers the real
        // failure mode on this host (an intermittent transport reset), and
        // only then do the captured constants apply (v1.3.8 P2).
        final listClient = http.Client();
        List<String> providers;
        try {
          providers = await discoverProviders(listClient);
        } finally {
          listClient.close();
        }

        final seenUrls = <String>{};
        final cbValue = DateTime.now().millisecondsSinceEpoch ~/ 3000000;

        final providerTasks = providers.map((provider) async {
          try {
            final cbParam = (provider == 'primevids' || provider == 'citadel')
                ? '&cb=$cbValue'
                : '';

            final String endpoint;
            if (isTv) {
              final s = season ?? 1;
              final e = episode ?? 1;
              endpoint =
                  '$_apiBase/api/provider?provider=$provider&id=$tmdbId&season=$s&episode=$e$cbParam';
            } else {
              endpoint =
                  '$_apiBase/api/provider?provider=$provider&id=$tmdbId$cbParam';
            }

            final client = http.Client();
            final res = await client
                .get(Uri.parse(endpoint), headers: _defaultHeaders)
                .timeout(const Duration(seconds: 6));

            if (res.statusCode != 200) {
              client.close();
              return;
            }

            final data = jsonDecode(res.body);
            client.close();

            if (data is! Map || data['data'] is! Map) {
              return;
            }

            final sources = data['data']['sources'] as List?;
            if (sources == null || sources.isEmpty) {
              return;
            }

            for (final src in sources) {
              if (src is! Map) continue;

              final rawUrl = (src['url'] ?? '').toString().trim();
              if (rawUrl.isEmpty ||
                  !rawUrl.startsWith('http') ||
                  seenUrls.contains(rawUrl)) {
                continue;
              }
              seenUrls.add(rawUrl);

              final srcName = (src['source'] ?? provider).toString();
              final quality = (src['quality'] ?? 'Auto').toString();
              final format = (src['format'] ?? 'hls').toString().toUpperCase();
              final size = src['size']?.toString();

              // The upstream `source` is the CDN/provider name ("Borealis",
              // "Pulse"), never the show name. Carry the requested title so
              // the row is identifiable in the list and by the relevance
              // filter.
              final streamTitle = '$title · $srcName · $quality';
              final desc = size != null
                  ? '$srcName • $quality • $format • ${_formatSize(size)}'
                  : '$srcName • $quality • $format';

              if (!controller.isClosed) {
                controller.add(
                  _buildSource(
                    url: rawUrl,
                    title: streamTitle,
                    quality: quality,
                    description: desc,
                  ),
                );
              }
            }
          } catch (_) {
            // Skip individual provider error
          }
        });

        await Future.wait(providerTasks);
      } catch (e) {
        AppLog.d('[RiveStreamScraper] Error scraping "$title": $e');
      } finally {
        if (!controller.isClosed) {
          controller.close();
        }
      }
    }();

    return controller.stream;
  }

  String _formatSize(String sizeStr) {
    final bytes = int.tryParse(sizeStr);
    if (bytes == null || bytes <= 0) return sizeStr;
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    } else if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '$bytes B';
  }

  StreamSource _buildSource({
    required String url,
    required String title,
    required String quality,
    required String description,
  }) {
    return StreamSource(
      name: title,
      title: title,
      description: description,
      url: url,
      addonName: 'rivestream',
      headers: {'User-Agent': _ua, 'Referer': _referer, 'Origin': _origin},
      behaviorHints: {
        'notWebReady': false,
        // Resolved by TMDb id: the row label carries the CDN name, not the
        // show name, so the relevance filter must not judge it by title.
        'dizzyVerifiedById': true,
        'proxyHeaders': {
          'request': {
            'User-Agent': _ua,
            'Referer': _referer,
            'Origin': _origin,
          },
        },
      },
    );
  }
}
