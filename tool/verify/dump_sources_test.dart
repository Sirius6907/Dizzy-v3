// Dumps the RAW sources each active provider yields, with no verification.
//
// Why this exists: the verifier applies network rules of its own (Dart TLS,
// byte caps, ffprobe). When a verdict looks wrong, the first question is
// "what URL did the scraper actually hand the player?". This prints exactly
// that, plus the merged headers the player would send, so the same URL can be
// opened by hand in a real browser.
//
// Run:
//   flutter test tool/verify/dump_sources_test.dart --reporter expanded \
//     --dart-define=VERIFY_TARGET=fight-club --dart-define=VERIFY_MAX_SOURCES=1
//
// Writes tool/verify/out/dump-<stamp>/sources.json and prints the same list.
//
// ASCII only: this file is read on Windows terminals.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dizzy/models/stream/stream_model.dart';
import 'package:dizzy/services/config/env_service.dart';
import 'package:dizzy/services/player/player_settings.dart';
import 'package:dizzy/services/scraper/sites/tmdb_helper.dart';
import 'package:dizzy/services/scraper/stream_scraper.dart';
import 'package:dizzy/services/stream/stream_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _targetsFile = 'tool/verify/targets.json';
const String _outputRoot = 'tool/verify/out';
const Duration _providerTimeout = Duration(seconds: 45);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'dumps raw provider sources',
    () async {
      HttpOverrides.global = null;
      // ignore: invalid_use_of_visible_for_testing_member
      SharedPreferences.setMockInitialValues({});
      await EnvService.initialize();
      await _run();
    },
    timeout: const Timeout(Duration(minutes: 20)),
  );
}

Future<void> _run() async {
  final stamp = _stamp(DateTime.now());
  final outDir = Directory('$_outputRoot/dump-$stamp');
  await outDir.create(recursive: true);

  final all = _loadTargets();
  const only = String.fromEnvironment('VERIFY_TARGET');
  final targets = only.isEmpty ? all : all.where((t) => t.id == only).toList();
  if (targets.isEmpty) {
    print('VERIFY_TARGET="$only" matched no target.');
    return;
  }
  const maxSources = int.fromEnvironment(
    'VERIFY_MAX_SOURCES',
    defaultValue: 1,
  );

  final scrapers = _activeScrapers();
  print('');
  print('Dizzy source dump');
  print('run:       $stamp');
  print('targets:   ${targets.map((t) => t.id).join(', ')}');
  print('providers: ${scrapers.map((s) => s.name).join(', ')}');
  print('');

  final rows = <Map<String, dynamic>>[];
  for (final t in targets) {
    await _fillTmdb(t);
    for (final s in scrapers) {
      final sw = Stopwatch()..start();
      final got = await _collect(s, t, maxSources);
      final entry = <String, dynamic>{
        'target': t.id,
        'provider': s.name,
        'ms': sw.elapsedMilliseconds,
        'error': got.error,
        'sources': got.items.map((src) {
          final url = src.url ?? src.externalUrl;
          final merged = url == null
              ? const <String, String>{}
              : PlayerSettings.resolveStreamHeaders(url, src.headers);
          final proxy = src.behaviorHints?['proxyHeaders'];
          return {
            'url': url,
            'isEmbed': src.isEmbedSource,
            'title': src.title,
            'name': src.name,
            'headers': merged,
            'proxyHeaders': proxy,
            'timeout': src.behaviorHints?['timeout'],
          };
        }).toList(),
      };
      rows.add(entry);

      final n = got.items.length;
      if (n == 0) {
        print('  ${s.name.padRight(12)} 0 sources  ${sw.elapsedMilliseconds}ms'
            '${got.error == null ? '' : '  error: ${got.error}'}');
      } else {
        for (var i = 0; i < n; i++) {
          final src = got.items[i];
          print('  ${s.name.padRight(12)} #${i + 1}  '
              '${src.isEmbedSource ? 'EMBED' : 'MEDIA'}  ${src.url ?? src.externalUrl}');
        }
      }
    }
  }

  final file = File('${outDir.path}/sources.json');
  await file.writeAsString(
    const JsonEncoder.withIndent('  ').convert({
      'stamp': stamp,
      'targets': targets.map((t) => t.toJson()).toList(),
      'rows': rows,
    }),
  );
  print('');
  print('wrote: ${file.path}');
}

class _Target {
  _Target({
    required this.id,
    required this.tmdbId,
    required this.type,
    required this.title,
    required this.language,
    this.year,
    this.season,
    this.episode,
  });

  final String id;
  final int tmdbId;
  final String type;
  final String title;
  final String language;
  int? year;
  int? season;
  int? episode;
  String imdbId = '';

  Map<String, dynamic> toJson() => {
    'id': id,
    'tmdbId': tmdbId,
    'type': type,
    'title': title,
    'language': language,
    'year': year,
    'season': season,
    'episode': episode,
    'imdbId': imdbId,
  };
}

List<_Target> _loadTargets() {
  final file = File(_targetsFile);
  if (!file.existsSync()) return const [];
  final raw = jsonDecode(file.readAsStringSync());
  if (raw is! List) return const [];
  final out = <_Target>[];
  for (final e in raw) {
    if (e is! Map) continue;
    final tmdb = e['tmdbId'];
    if (tmdb is! int) continue;
    out.add(
      _Target(
        id: (e['id'] as String?) ?? 'tmdb-$tmdb',
        tmdbId: tmdb,
        type: (e['type'] as String?) ?? 'movie',
        title: (e['title'] as String?) ?? '',
        language: (e['language'] as String?) ?? 'en',
        year: e['year'] is int ? e['year'] as int : null,
        season: e['season'] is int ? e['season'] as int : null,
        episode: e['episode'] is int ? e['episode'] as int : null,
      ),
    );
  }
  return out;
}

List<StreamScraper> _activeScrapers() {
  return StreamService.builtInHttpScrapers().where((s) {
    if (s.isTorrentScraper) return false;
    final name = s.name.toLowerCase();
    return StreamService.appActiveScrapers.contains(name) &&
        !StreamService.retiredScrapers.contains(name);
  }).toList();
}

Future<void> _fillTmdb(_Target t) async {
  try {
    final endpoint = t.type == 'series' || t.type == 'tv' ? 'tv' : 'movie';
    final imdb = await TmdbHelper.fetchImdbId(
      endpoint: endpoint,
      tmdbId: t.tmdbId,
    ).timeout(const Duration(seconds: 12));
    if (imdb != null && imdb.isNotEmpty) t.imdbId = imdb;
  } catch (_) {
    // Optional: only Cinemeta-backed scrapers use it.
  }
}

class _Collected {
  const _Collected(this.items, this.error);
  final List<StreamSource> items;
  final String? error;
}

Future<_Collected> _collect(
  StreamScraper scraper,
  _Target t,
  int maxSources,
) async {
  final out = <StreamSource>[];
  String? error;
  final done = Completer<void>();

  void finish() {
    if (!done.isCompleted) done.complete();
  }

  final timer = Timer(_providerTimeout, finish);
  final sub = scraper
      .scrapeStream(
        type: t.type,
        title: t.title,
        year: t.year,
        season: t.season,
        episode: t.episode,
        imdbId: t.imdbId.isEmpty ? null : t.imdbId,
      )
      .listen(
        (src) {
          out.add(src);
          if (out.length >= maxSources) finish();
        },
        onError: (Object e) {
          error ??= _shortError(e);
          finish();
        },
        onDone: finish,
        cancelOnError: false,
      );

  await done.future;
  timer.cancel();
  await sub.cancel();
  return _Collected(out.take(maxSources).toList(), error);
}

String _stamp(DateTime t) {
  String p(int v, [int w = 2]) => v.toString().padLeft(w, '0');
  return '${t.year}${p(t.month)}${p(t.day)}-'
      '${p(t.hour)}${p(t.minute)}${p(t.second)}';
}

String _shortError(Object e) {
  final s = e.toString().replaceAll('\n', ' ');
  return s.length <= 220 ? s : '${s.substring(0, 220)}...';
}
