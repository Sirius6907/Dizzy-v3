// Stream verification harness.
//
// This is NOT a unit test: it drives the app's real scrapers, the real
// header merge, and the real HTML player-page resolver against a fixed
// target list, then proves - as far as a machine can - that every source
// it found actually plays: a reachable manifest, a reachable segment that
// is really media, a video stream, no DRM, frames that move, and a
// duration that matches the title.
//
// What it cannot prove is written into the report itself: that the
// picture is the promised movie, the audio is the promised language, and
// it plays smoothly on the phone. Those are the owner checklist.
//
// Run with:
//   tool/verify/run.ps1
// or
//   flutter test tool/verify/verify_test.dart --reporter expanded
//
// Optional dart defines:
//   --dart-define=VERIFY_TARGET=dune-part-two   (one target only)
//   --dart-define=VERIFY_MAX_SOURCES=2          (sources per provider)
//
// ASCII only: this file is read on Windows terminals.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dizzy/models/stream/stream_model.dart';
import 'package:dizzy/services/config/env_service.dart';
import 'package:dizzy/services/player/player_settings.dart';
import 'package:dizzy/services/scraper/sites/tmdb_helper.dart';
import 'package:dizzy/services/scraper/stream_scraper.dart';
import 'package:dizzy/services/stream/html_stream_resolver.dart';
import 'package:dizzy/services/stream/stream_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'report.dart';
import 'verify_support.dart';

const String _outputRoot = 'tool/verify/out';
const String _targetsFile = 'tool/verify/targets.json';

// Per-source caps. A single dead CDN must never stall the whole run.
const Duration _fetchTimeout = Duration(seconds: 25);
const Duration _probeTimeout = Duration(seconds: 20);
const Duration _frameTimeout = Duration(seconds: 16);
const Duration _providerTimeout = Duration(seconds: 50);
const int _mediaFetchBytes = 2 * 1024 * 1024;
const int _segmentBytes = 16 * 1024 * 1024;

// The active provider set, upper-cased for header/log noise only.
const Map<String, Set<String>> _langAliases = {
  'en': {'en', 'eng', 'english'},
  'hi': {'hi', 'hin', 'hindi'},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'verifies every active provider against the target list',
    () async {
      // flutter_test installs an HttpOverrides that answers every request
      // with 400. This harness needs the real network.
      HttpOverrides.global = null;
      // The harness runs as a plain test file outside test/, so the library's
      // own visible-for-testing guard does not apply here.
      // ignore: invalid_use_of_visible_for_testing_member
      SharedPreferences.setMockInitialValues({});
      await EnvService.initialize();
      await _run();
    },
    timeout: const Timeout(Duration(minutes: 60)),
  );
}

// ---------------------------------------------------------------------------
// Driver
// ---------------------------------------------------------------------------

Future<void> _run() async {
  final startedAt = DateTime.now();
  final stamp = _stamp(startedAt);
  final outDir = Directory('$_outputRoot/$stamp');

  final all = _loadTargets();
  if (all.isEmpty) {
    print('No targets in $_targetsFile - nothing to do.');
    return;
  }

  const only = String.fromEnvironment('VERIFY_TARGET');
  final targets = only.isEmpty
      ? all
      : all.where((t) => t.id == only).toList();
  if (targets.isEmpty) {
    print('VERIFY_TARGET="$only" matched no target.');
    return;
  }

  const maxSources = int.fromEnvironment(
    'VERIFY_MAX_SOURCES',
    defaultValue: 2,
  );

  final scrapers = _activeScrapers();
  final providerOrder = scrapers.map((s) => s.name).toList();

  print('');
  print('Dizzy stream verification');
  print('run:       $stamp');
  print('targets:   ${targets.map((t) => t.id).join(', ')}');
  print('providers: ${providerOrder.length} (${providerOrder.join(', ')})');
  print('sources:   up to $maxSources per provider per title');
  print('output:    ${outDir.path}');
  print('');

  await outDir.create(recursive: true);

  final report = Report(
    stamp: stamp,
    startedAt: startedAt,
    targets: targets,
    providerOrder: providerOrder,
  );

  for (final target in targets) {
    print('=== ${target.displayTitle} (TMDB ${target.tmdbId}) ===');
    await _fillTargetMeta(target, outDir);
    if (target.tmdbRuntimeSec > 0) {
      print('  expected runtime: ${fmtDuration(target.tmdbRuntimeSec)}');
    } else {
      print('  expected runtime: unknown (TMDB lookup failed)');
    }

    final runs = await _poolProviders(
      scrapers,
      (scraper) => _runProvider(scraper, target, maxSources, outDir),
    );
    target.providers.addAll(runs);
    target.providers.sort(
      (a, b) => providerOrder.indexOf(a.provider).compareTo(
        providerOrder.indexOf(b.provider),
      ),
    );

    _postProcess(target);

    for (final s in target.sources) {
      print(
        '  ${s.provider.padRight(12)} #${s.index + 1} '
        '${s.status.padRight(12)} ${s.kind.padRight(7)} '
        '${(s.confidence * 100).round()}% conf  ${s.url}',
      );
    }
    print(
      '  -> ${target.verdict}: '
      '${target.count('PLAYABLE')} playable, '
      '${target.count('DEGRADED')} degraded, '
      '${target.count('UNPLAYABLE')} unplayable, '
      '${target.count('WEBVIEW_ONLY')} webview-only',
    );
    print('');
  }

  final jsonFile = File('${outDir.path}/report.json');
  final htmlFile = File('${outDir.path}/index.html');
  await writeReport(report, outDir);

  // A small machine-readable pointer for scripts that need the path.
  await File('$_outputRoot/latest.txt').writeAsString('${outDir.path}\n');

  _printSummary(report, htmlFile);

  expect(jsonFile.existsSync(), isTrue, reason: 'report.json was written');
  expect(htmlFile.existsSync(), isTrue, reason: 'index.html was written');
}

List<TargetRun> _loadTargets() {
  final file = File(_targetsFile);
  if (!file.existsSync()) {
    print('missing $_targetsFile');
    return const [];
  }
  final raw = jsonDecode(file.readAsStringSync());
  if (raw is! List) return const [];
  final out = <TargetRun>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    final m = entry.cast<String, dynamic>();
    final tmdb = m['tmdbId'];
    if (tmdb is! num) continue;
    out.add(
      TargetRun(
        id: m['id']?.toString() ?? 'tmdb-$tmdb',
        tmdbId: tmdb.toInt(),
        type: m['type']?.toString() ?? 'movie',
        title: m['title']?.toString() ?? '',
        year: (m['year'] as num?)?.toInt(),
        season: (m['season'] as num?)?.toInt(),
        episode: (m['episode'] as num?)?.toInt(),
        language: m['language']?.toString() ?? 'en',
      ),
    );
  }
  return out;
}

/// Only the providers the app actually registers: the whitelist gates them
/// and the retired list removes them, exactly like StreamService._reg.
List<StreamScraper> _activeScrapers() {
  return StreamService.builtInHttpScrapers().where((s) {
    if (s.isTorrentScraper) return false;
    final name = s.name.toLowerCase();
    return StreamService.appActiveScrapers.contains(name) &&
        !StreamService.retiredScrapers.contains(name);
  }).toList();
}

/// Runs [fn] over [items] with at most [limit] in flight, preserving order.
Future<List<ProviderRun>> _poolProviders(
  List<StreamScraper> items,
  Future<ProviderRun> Function(StreamScraper) fn,
) async {
  final out = List<ProviderRun?>.filled(items.length, null);
  var next = 0;

  Future<void> worker() async {
    while (true) {
      final i = next++;
      if (i >= items.length) return;
      try {
        out[i] = await fn(items[i]);
      } catch (e) {
        final run = ProviderRun(items[i].name);
        run.error = _shortError(e);
        out[i] = run;
      }
    }
  }

  final workers = math.min(4, items.length);
  await Future.wait(List.generate(workers, (_) => worker()));
  return out.whereType<ProviderRun>().toList();
}

// ---------------------------------------------------------------------------
// Target metadata
// ---------------------------------------------------------------------------

Future<void> _fillTargetMeta(TargetRun t, Directory outDir) async {
  final endpoint = t.type == 'movie' ? 'movie' : 'tv';
  try {
    final detail = await TmdbHelper.fetchDetail(
      endpoint: endpoint,
      tmdbId: t.tmdbId,
    ).timeout(const Duration(seconds: 15));
    if (detail != null) {
      var sec = 0.0;
      final runtime = detail['runtime'];
      if (runtime is num && runtime > 0) sec = runtime.toDouble() * 60;
      if (sec <= 0) {
        final ert = detail['episode_run_time'];
        if (ert is List) {
          final nums = ert.whereType<num>().where((n) => n > 0).toList();
          if (nums.isNotEmpty) sec = nums.first.toDouble() * 60;
        }
      }
      if (sec <= 0) {
        final last = detail['last_episode_to_air'];
        if (last is Map && last['runtime'] is num) {
          final r = (last['runtime'] as num).toDouble();
          if (r > 0) sec = r * 60;
        }
      }
      t.tmdbRuntimeSec = sec;

      final poster = detail['poster_path']?.toString() ?? '';
      if (poster.isNotEmpty) {
        final fetched = await httpGet(
          'https://image.tmdb.org/t/p/w342$poster',
          maxBytes: 1024 * 1024,
          timeout: const Duration(seconds: 12),
        );
        if (fetched.ok && fetched.bytes.isNotEmpty) {
          final file = File('${outDir.path}/${t.id}-poster.jpg');
          await file.writeAsBytes(fetched.bytes);
          t.posterFile = file.path;
        }
      }
    }
  } catch (e) {
    print('  tmdb detail failed: ${_shortError(e)}');
  }

  try {
    final imdb = await TmdbHelper.fetchImdbId(
      endpoint: endpoint,
      tmdbId: t.tmdbId,
    ).timeout(const Duration(seconds: 12));
    if (imdb != null && imdb.isNotEmpty) t.imdbId = imdb;
  } catch (_) {
    // Optional: only Cinemeta-backed scrapers use it.
  }
}

// ---------------------------------------------------------------------------
// Provider run
// ---------------------------------------------------------------------------

Future<ProviderRun> _runProvider(
  StreamScraper scraper,
  TargetRun target,
  int maxSources,
  Directory outDir,
) async {
  final run = ProviderRun(scraper.name);
  final sw = Stopwatch()..start();

  // The app never calls scrape(): 37 of 45 scrapers only override
  // scrapeStream() and the base scrape() returns []. Driving scrapeStream is
  // the only honest path - and it is what the player actually does.
  final collected = await _collectSources(scraper, target, maxSources);

  run
    ..ms = sw.elapsedMilliseconds
    ..rawSources = collected.sources.length
    ..error = collected.error;

  for (var i = 0; i < collected.sources.length; i++) {
    run.sources.add(
      await _verifySource(scraper.name, i, collected.sources[i], target, outDir),
    );
  }
  return run;
}

class _Collected {
  const _Collected(this.sources, this.error);
  final List<StreamSource> sources;
  final String? error;
}

/// Drains [scraper]'s progressive stream with a hard deadline, keeping what it
/// yielded. Equivalent to the app's bounded resolve: sources arrive one by one
/// and a slow provider never blocks the rest.
Future<_Collected> _collectSources(
  StreamScraper scraper,
  TargetRun target,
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
        type: target.type,
        title: target.title,
        year: target.year,
        season: target.season,
        episode: target.episode,
        imdbId: target.imdbId.isEmpty ? null : target.imdbId,
      )
      .listen(
        (source) {
          out.add(source);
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

// ---------------------------------------------------------------------------
// One source, every check that can run
// ---------------------------------------------------------------------------

Future<SourceOutcome> _verifySource(
  String provider,
  int index,
  StreamSource source,
  TargetRun target,
  Directory outDir,
) async {
  final embed = source.isEmbedSource;
  final label = source.title ?? source.name ?? provider;
  final raw = embed
      ? (source.externalUrl ?? source.url ?? '')
      : (source.url ?? source.externalUrl ?? '');

  final outcome = SourceOutcome(
    provider: provider,
    index: index,
    label: label,
    kind: embed ? 'embed' : 'unknown',
    url: redactUrl(raw),
    embed: embed,
  );

  if (raw.isEmpty) {
    outcome.checks.add(
      const Check('http_reachable', CheckStatus.fail, 'source has no URL',
          hard: true),
    );
    _score(outcome);
    return outcome;
  }

  // Mirror the player exactly: provider headers first, then the app's CDN
  // defaults, then behaviorHints proxyHeaders.
  final headers = PlayerSettings.resolveStreamHeaders(raw, source.headers);
  final proxyReq = source.behaviorHints?['proxyHeaders']?['request'];
  if (proxyReq is Map) {
    headers.addAll(Map<String, String>.from(proxyReq));
  }

  outcome.checks.add(_headersUsedCheck(source.headers, headers));

  var workUrl = raw;
  var fetch = await httpGet(
    workUrl,
    headers: headers,
    maxBytes: _mediaFetchBytes,
    timeout: _fetchTimeout,
  );

  // ---- Embed sources ---------------------------------------------------
  // The app plays these in a webview and only hands mpv a captured media
  // URL. Without the webview the only thing a machine can do is look for a
  // media URL in the page HTML.
  if (embed) {
    final pageTitle = fetch.isHtml ? extractPageTitle(fetch.text) : null;
    outcome.checks.add(
      Check(
        'http_reachable',
        fetch.ok ? CheckStatus.pass : CheckStatus.warn,
        fetch.error != null
            ? 'embed page error: ${fetch.error}'
            : 'embed page HTTP ${fetch.status}'
                  '${fetch.isHtml ? ' (html)' : ''}',
      ),
    );

    final resolved = await HtmlStreamResolver.resolve(
      raw,
      headers: headers,
      timeout: const Duration(seconds: 12),
    );
    if (resolved == null) {
      outcome.kind = 'embed';
      outcome.checks.add(
        const Check(
          'embed_resolved',
          CheckStatus.skip,
          'no media URL in the page HTML; the app webview is the only prover',
        ),
      );
      if (pageTitle != null) {
        outcome.checks.add(_pageTitleCheck(pageTitle, target));
      }
      outcome.notes = 'Embed-only source. Open it on the phone.';
      _score(outcome);
      return outcome;
    }

    outcome.kind = 'html';
    outcome.checks.add(
      Check(
        'embed_resolved',
        CheckStatus.pass,
        'page exposes a media URL (${resolved.kind})',
      ),
    );
    workUrl = resolved.url;
    headers.addAll(resolved.headers);
    fetch = await httpGet(
      workUrl,
      headers: headers,
      maxBytes: _mediaFetchBytes,
      timeout: _fetchTimeout,
    );
    if (pageTitle != null) {
      outcome.checks.add(_pageTitleCheck(pageTitle, target));
    }
  }

  // ---- Reachability ----------------------------------------------------
  if (!embed) {
    final gate = upstreamGateReason(
      status: fetch.status,
      body: fetch.isPlaylist ? null : fetch.text,
      error: fetch.error,
    );
    if (gate != null) {
      outcome.kind = 'gated';
      outcome.checks.add(
        Check(
          'http_reachable',
          CheckStatus.skip,
          'upstream gate: $gate (HTTP ${fetch.status})',
        ),
      );
      outcome.notes =
          'The host refused the harness client: $gate. That is not proof the '
          'source is dead — the phone and Brave present a different TLS '
          'fingerprint and Referer. Open this URL in Brave to judge it.';
      _score(outcome);
      return outcome;
    }
    outcome.checks.add(
      Check(
        'http_reachable',
        fetch.ok ? CheckStatus.pass : CheckStatus.fail,
        fetch.error != null
            ? 'error: ${fetch.error}'
            : 'HTTP ${fetch.status} '
                  '${fetch.contentType.isEmpty ? '(no type)' : fetch.contentType} '
                  '${fmtBytes(fetch.bytes.length)} '
                  'ttfb ${fetch.ttfbMs}ms',
        hard: true,
      ),
    );
  }

  // ---- Redirects, TTFB, expiry ----------------------------------------
  final hops = fetch.redirects.length;
  outcome.checks.add(
    Check(
      'redirect_chain',
      hops <= 2
          ? CheckStatus.pass
          : (hops <= 4 ? CheckStatus.warn : CheckStatus.fail),
      hops == 0 ? 'no redirects' : '$hops redirect(s)',
    ),
  );
  outcome.checks.add(
    Check(
      'ttfb_budget',
      fetch.ttfbMs < 1200
          ? CheckStatus.pass
          : (fetch.ttfbMs < 2500 ? CheckStatus.warn : CheckStatus.fail),
      'ttfb ${fetch.ttfbMs}ms (pass < 1200, fail >= 2500)',
    ),
  );
  outcome.checks.add(_expiryCheck(fetch.finalUrl));

  // ---- Parked / challenge ---------------------------------------------
  final body = fetch.isHtml ? fetch.text : '';
  outcome.checks.add(
    Check(
      'not_parked',
      hasParkedMarker(body)
          ? CheckStatus.fail
          : (hasChallengeMarker(body) ? CheckStatus.warn : CheckStatus.pass),
      hasParkedMarker(body)
          ? 'parked-domain marker in the page'
          : hasChallengeMarker(body)
          ? 'Cloudflare/JS challenge page: the app may still pass'
          : 'not a parked page',
    ),
  );

  // ---- HTML player page without an embed hint -------------------------
  if (fetch.isHtml && !embed) {
    final pageTitle = extractPageTitle(fetch.text);
    outcome.checks.add(_pageTitleCheck(pageTitle, target));

    final resolved = await HtmlStreamResolver.resolve(
      fetch.finalUrl,
      headers: headers,
      timeout: const Duration(seconds: 12),
    );
    if (resolved == null) {
      outcome.kind = 'html';
      outcome.checks.add(
        const Check(
          'playlist_or_media',
          CheckStatus.fail,
          'HTML page with no extractable media URL',
          hard: true,
        ),
      );
      outcome.notes = 'The extractor returned a player page and no media URL '
          'was found in it.';
      _score(outcome);
      return outcome;
    }
    outcome.kind = 'html';
    outcome.checks.add(
      Check(
        'embed_resolved',
        CheckStatus.pass,
        'player page resolved (${resolved.kind})',
      ),
    );
    workUrl = resolved.url;
    headers.addAll(resolved.headers);
    fetch = await httpGet(
      workUrl,
      headers: headers,
      maxBytes: _mediaFetchBytes,
      timeout: _fetchTimeout,
    );
  }

  // ---- Classify the body ----------------------------------------------
  final lowerUrl = workUrl.toLowerCase();
  final head = fetch.text.trimLeft();
  final isDash = lowerUrl.contains('.mpd') ||
      head.startsWith('<?xml') ||
      head.startsWith('<MPD');
  final kind = isDash
      ? 'dash'
      : fetch.isPlaylist
      ? 'hls'
      : fetch.kind;
  outcome.kind = kind;

  final mediaLike = kind == 'hls' || kind == 'dash' || isMediaKind(kind);
  outcome.checks.add(
    Check(
      'playlist_or_media',
      mediaLike ? CheckStatus.pass : CheckStatus.fail,
      kind == 'dash'
          ? 'MPEG-DASH manifest (not openable by the app player)'
          : kind == 'hls'
          ? 'HLS playlist'
          : mediaLike
          ? '$kind media'
          : 'unexpected body: $kind',
      hard: !mediaLike,
    ),
  );

  if (kind == 'dash') {
    outcome.checks.add(
      const Check(
        'not_drm',
        CheckStatus.skip,
        'DASH is not probed by this harness',
      ),
    );
    outcome.notes = 'DASH manifest: the app player cannot open it; '
        'left UNVERIFIED on purpose.';
    _score(outcome);
    return outcome;
  }

  if (!mediaLike) {
    _score(outcome);
    return outcome;
  }

  // ---- HLS branch ------------------------------------------------------
  PlaylistInfo? playlist;
  SegmentInfo? segment;
  int segmentBytes = 0;
  int segmentMs = 0;

  if (kind == 'hls') {
    var info = parsePlaylist(fetch.text, fetch.finalUrl);

    if (info.isMaster) {
      final ladder = _pickVariant(info);
      outcome.checks.add(
        Check(
          'has_playable_ladder',
          ladder != null ? CheckStatus.pass : CheckStatus.fail,
          ladder == null
              ? 'master playlist with no usable variant'
              : '${info.variants.length} variant(s), picked '
                    '${ladder.label.isEmpty ? ladder.bandwidth ~/ 1000 == 0 ? '?' : '${ladder.bandwidth ~/ 1000}k' : ladder.label}',
        ),
      );

      if (ladder == null) {
        _score(outcome);
        return outcome;
      }

      final variant = await httpGet(
        ladder.uri,
        headers: headers,
        maxBytes: 1024 * 1024,
        timeout: const Duration(seconds: 20),
      );
      final variantOk = variant.ok && variant.isPlaylist;
      final variantGate = variantOk
          ? null
          : upstreamGateReason(
              status: variant.status,
              body: variant.text,
              error: variant.error,
            );
      if (variantGate != null) {
        outcome.kind = 'gated';
        outcome.checks.add(
          Check(
            'variant_reachable',
            CheckStatus.skip,
            'upstream gate on the variant: $variantGate',
          ),
        );
        outcome.notes = 'Variant blocked by the host ($variantGate), not by the '
            'source. Confirm in Brave.';
        _score(outcome);
        return outcome;
      }
      outcome.checks.add(
        Check(
          'variant_reachable',
          variantOk ? CheckStatus.pass : CheckStatus.fail,
          variant.error != null
              ? 'variant error: ${variant.error}'
              : 'HTTP ${variant.status} ${fmtBytes(variant.bytes.length)}',
          hard: true,
        ),
      );
      if (!variantOk) {
        _score(outcome);
        return outcome;
      }
      info = parsePlaylist(variant.text, variant.finalUrl);
      _declaredHeight = ladder.height;
      _declaredBitrate = ladder.averageBandwidth > 0
          ? ladder.averageBandwidth
          : ladder.bandwidth;
    } else {
      outcome.checks.add(
        const Check(
          'has_playable_ladder',
          CheckStatus.pass,
          'single-rendition media playlist (no ladder)',
        ),
      );
      _declaredHeight = info.variants.isNotEmpty ? info.variants.first.height : 0;
      _declaredBitrate = 0;
    }

    playlist = info;

    outcome.checks.add(
      Check(
        'not_live',
        lowerUrl.contains('/live/') || lowerUrl.contains('/hls/live')
            ? CheckStatus.fail
            : (info.hasEndlist || (info.playlistType ?? '') == 'VOD'
                  ? CheckStatus.pass
                  : CheckStatus.warn),
        lowerUrl.contains('/live/')
            ? 'URL looks live'
            : info.hasEndlist
            ? 'EXT-X-ENDLIST present (VOD)'
            : 'no ENDLIST / VOD tag: may be live or a rolling window',
      ),
    );

    // Segments longer than the declared target duration are a strong sign
    // of a re-packaged or truncated playlist.
    if (info.targetDuration > 0 && info.segments.isNotEmpty) {
      var worst = 0.0;
      var over = 0;
      for (final s in info.segments) {
        final ratio = s.duration / info.targetDuration;
        if (ratio > worst) worst = ratio;
        if (ratio > 1.5) over++;
      }
      outcome.checks.add(
        Check(
          'duration_consensus',
          over > 0
              ? CheckStatus.fail
              : (worst > 1.2 ? CheckStatus.warn : CheckStatus.pass),
          'target ${info.targetDuration}s, worst segment '
          '${worst.toStringAsFixed(2)}x target, $over over 1.5x',
        ),
      );
    } else {
      outcome.checks.add(
        const Check(
          'duration_consensus',
          CheckStatus.skip,
          'no EXT-X-TARGETDURATION',
        ),
      );
    }

    if (info.segments.isNotEmpty) {
      final ratio = info.discontinuityCount / info.segments.length;
      outcome.checks.add(
        Check(
          'discontinuity_ratio',
          ratio <= 0.05
              ? CheckStatus.pass
              : (ratio <= 0.2 ? CheckStatus.warn : CheckStatus.fail),
          '${info.discontinuityCount} discontinuities / '
          '${info.segments.length} segments '
          '(${(ratio * 100).toStringAsFixed(1)}%)',
        ),
      );
    } else {
      outcome.checks.add(
        const Check('discontinuity_ratio', CheckStatus.skip, 'no segments'),
      );
    }

    // AES-128 is fine if the key actually answers with 16 bytes.
    if (info.encryptedAes128 && info.keyUris.isNotEmpty) {
      final key = await httpGet(
        info.keyUris.first,
        headers: headers,
        maxBytes: 1024,
        timeout: const Duration(seconds: 12),
      );
      outcome.checks.add(
        Check(
          'key_fetchable',
          key.ok && key.bytes.length == 16
              ? CheckStatus.pass
              : (key.ok ? CheckStatus.warn : CheckStatus.fail),
          key.ok
              ? 'key HTTP ${key.status}, ${key.bytes.length} bytes'
              : 'key error: ${key.error}',
        ),
      );
    } else {
      outcome.checks.add(
        Check(
          'key_fetchable',
          CheckStatus.skip,
          info.keyMethods.isEmpty
              ? 'no EXT-X-KEY (clear)'
              : 'keys: ${info.keyMethods.join(', ')}',
        ),
      );
    }

    outcome.checks.add(
      Check(
        'not_drm',
        info.hasDrm ? CheckStatus.fail : CheckStatus.pass,
        info.keyMethods.isEmpty
            ? 'no EXT-X-KEY (clear)'
            : info.hasDrm
            ? 'DRM methods: ${info.keyMethods.join(', ')}'
            : 'AES-128 only (not DRM)',
        hard: true,
      ),
    );

    segment = segmentAt(info, 0.5);
    if (segment == null) {
      outcome.checks.add(
        const Check(
          'segment_reachable',
          CheckStatus.fail,
          'playlist has no segments',
          hard: true,
        ),
      );
    }
  }

  // ---- Probe the stream ------------------------------------------------
  final probe = await ffprobeUrl(
    workUrl,
    headers: headers,
    timeout: _probeTimeout,
  );
  // ffprobe goes through the same CDN gate as the browser: 429/403/1027/TLS
  // refusals land here as an error string. Those mean "this client was
  // refused", not "the media is broken".
  final probeGate = probe.ok ? null : upstreamGateReason(error: probe.error);
  if (probeGate != null) {
    outcome.kind = 'gated';
    if (outcome.notes.isEmpty) {
      outcome.notes =
          'ffprobe was refused by the host ($probeGate). Open the URL in '
          'Brave to judge playback; this harness cannot settle it.';
    }
  }
  outcome.media = MediaInfo(
    durationSec: probe.durationSec,
    width: probe.width,
    height: probe.height,
    bitrate: probe.bitrate,
    videoCodec: probe.videoCodec,
    audioCodec: probe.audioCodec,
    audioLangs: probe.audioLangs,
    videoStreams: probe.videoStreams,
    audioStreams: probe.audioStreams,
    formatName: probe.formatName,
  );

  outcome.checks.add(
    Check(
      'video_stream',
      probe.ok && probe.videoStreams > 0
          ? CheckStatus.pass
          : (probeGate != null ? CheckStatus.skip : CheckStatus.fail),
      probe.error != null
          ? 'ffprobe: ${probe.error}'
          : '${probe.videoStreams} video, ${probe.width}x${probe.height}, '
                '${probe.videoCodec}',
      hard: probeGate == null,
    ),
  );
  outcome.checks.add(
    Check(
      'audio_stream',
      probeGate != null
          ? CheckStatus.skip
          : (probe.audioStreams > 0 ? CheckStatus.pass : CheckStatus.fail),
      probe.audioStreams > 0
          ? '${probe.audioStreams} audio (${probe.audioCodec})'
          : probeGate != null
          ? 'audio unknown: host refused the probe ($probeGate)'
          : 'no audio stream (video-only track)',
      // A video-only rendition plays but has no sound; that is a real
      // defect, so it must not let the source score PLAYABLE.
      hard: false,
    ),
  );
  outcome.checks.add(
    probeGate != null
        ? const Check(
            'audio_lang_match',
            CheckStatus.skip,
            'audio unknown: host refused the probe',
          )
        : _audioLangCheck(probe, target),
  );
  outcome.checks.addAll(_durationChecks(probe, target, playlist));

  // Declared-vs-measured honesty, only when both sides are known.
  if (_declaredHeight > 0 && probe.height > 0) {
    final ratio = probe.height / _declaredHeight;
    outcome.checks.add(
      Check(
        'ladder_honest',
        ratio >= 0.85 ? CheckStatus.pass : CheckStatus.warn,
        'declared ${_declaredHeight}p, measured ${probe.height}p '
        '(${(ratio * 100).toStringAsFixed(0)}%)',
      ),
    );
  } else {
    outcome.checks.add(
      const Check('ladder_honest', CheckStatus.skip, 'no declared height'),
    );
  }

  if (_declaredBitrate > 0 && probe.bitrate > 0) {
    final ratio = probe.bitrate / _declaredBitrate;
    outcome.checks.add(
      Check(
        'bitrate_honest',
        ratio >= 0.45 && ratio <= 2.2 ? CheckStatus.pass : CheckStatus.warn,
        'declared ${( _declaredBitrate / 1000000).toStringAsFixed(2)} Mbps, '
        'measured ${(probe.bitrate / 1000000).toStringAsFixed(2)} Mbps',
      ),
    );
  } else {
    outcome.checks.add(
      const Check('bitrate_honest', CheckStatus.skip, 'no declared bitrate'),
    );
  }

  // ---- Segment fetch ---------------------------------------------------
  if (kind == 'hls') {
    if (segment != null) {
      final segHeaders = Map<String, String>.from(headers);
      final hasRange = segment.rangeStart != null && segment.rangeLength != null;
      if (hasRange) {
        segHeaders['Range'] =
            'bytes=${segment.rangeStart}-${segment.rangeStart! + segment.rangeLength! - 1}';
      }

      final fetched = await httpGet(
        segment.uri,
        headers: segHeaders,
        maxBytes: _segmentBytes,
        timeout: const Duration(seconds: 20),
      );
      segmentBytes = fetched.bytes.length;
      segmentMs = fetched.totalMs;

      final reachable = fetched.ok && fetched.bytes.length > 1024;
      final segGate = reachable
          ? null
          : upstreamGateReason(
              status: fetched.status,
              body: fetched.isPlaylist ? null : fetched.text,
              error: fetched.error,
            );
      if (segGate != null && outcome.notes.isEmpty) {
        outcome.notes =
            'The segment host refused the harness client ($segGate). The '
            'playlist itself resolved, so verify the segment in Brave.';
      }
      outcome.checks.add(
        Check(
          'segment_reachable',
          reachable
              ? CheckStatus.pass
              : (segGate != null ? CheckStatus.skip : CheckStatus.fail),
          fetched.error != null
              ? 'segment error: ${fetched.error}'
              : 'HTTP ${fetched.status} ${fmtBytes(fetched.bytes.length)} '
                    'in ${fetched.totalMs}ms'
                    '${segGate != null ? ' (gate: $segGate)' : ''}',
          hard: segGate == null,
        ),
      );

      final segKind = magicKind(fetched.bytes);
      outcome.checks.add(
        Check(
          'segment_is_media',
          segGate != null
              ? CheckStatus.skip
              : (isMediaKind(segKind) ? CheckStatus.pass : CheckStatus.fail),
          segGate != null
              ? 'segment unknown: host refused the request'
              : (isMediaKind(segKind)
                    ? '$segKind segment'
                    : 'segment looks like $segKind, not media'),
          hard: segGate == null,
        ),
      );

      if (hasRange) {
        outcome.checks.add(
          Check(
            'byterange',
            fetched.status == 206
                ? CheckStatus.pass
                : (fetched.status == 200 ? CheckStatus.warn : CheckStatus.fail),
            'Range request answered ${fetched.status}',
          ),
        );
      } else {
        outcome.checks.add(
          const Check('byterange', CheckStatus.skip, 'no EXT-X-BYTERANGE'),
        );
      }

      if (playlist?.proxyWrapped == true) {
        outcome.checks.add(
          Check(
            'proxy_aware_resolution',
            reachable ? CheckStatus.pass : CheckStatus.fail,
            reachable
                ? 'proxy-wrapped playlist re-wrapped and fetched'
                : 'proxy-wrapped playlist did not resolve to a fetchable URL',
          ),
        );
      } else {
        outcome.checks.add(
          const Check(
            'proxy_aware_resolution',
            CheckStatus.skip,
            'not proxy-wrapped',
          ),
        );
      }

      // Throughput against what the stream says it needs.
      final needed = probe.bitrate > 0 ? probe.bitrate : _declaredBitrate;
      if (needed > 0 && segmentMs > 0 && segmentBytes > 0) {
        final bps = segmentBytes * 8 * 1000 / segmentMs;
        final ratio = bps / needed;
        outcome.checks.add(
          Check(
            'throughput_fit',
            ratio >= 1.25
                ? CheckStatus.pass
                : (ratio >= 0.9 ? CheckStatus.warn : CheckStatus.fail),
            '${(bps / 1000000).toStringAsFixed(2)} Mbps measured vs '
            '${(needed / 1000000).toStringAsFixed(2)} Mbps needed '
            '(${ratio.toStringAsFixed(2)}x)',
          ),
        );
      } else {
        outcome.checks.add(
          const Check(
            'throughput_fit',
            CheckStatus.skip,
            'bitrate or segment timing unknown',
          ),
        );
      }
    } else {
      for (final name in const [
        'segment_is_media',
        'byterange',
        'proxy_aware_resolution',
        'throughput_fit',
      ]) {
        outcome.checks.add(Check(name, CheckStatus.skip, 'no segment'));
      }
    }
  } else {
    // Direct file: the fetch itself is the media proof.
    for (final name in const [
      'has_playable_ladder',
      'variant_reachable',
      'ladder_honest',
      'bitrate_honest',
      'not_live',
      'playlist_duration_consistent',
      'duration_consensus',
      'key_fetchable',
      'byterange',
      'discontinuity_ratio',
      'proxy_aware_resolution',
      'segment_reachable',
      'throughput_fit',
    ]) {
      outcome.checks.add(Check(name, CheckStatus.skip, 'direct media, no HLS'));
    }
    outcome.checks.add(
      Check(
        'segment_is_media',
        isMediaKind(kind) ? CheckStatus.pass : CheckStatus.fail,
        '$kind container',
        hard: !isMediaKind(kind),
      ),
    );
  }

  // ---- Frames ----------------------------------------------------------
  if (probe.ok && probe.durationSec > 0) {
    final base = '${target.id}-${outcome.provider}-${index + 1}';
    final frames = await _grabFrames(
      workUrl,
      headers,
      probe.durationSec,
      base,
      outDir,
    );
    outcome.frames.addAll(frames);

    if (frames.length >= 2) {
      final p1 = await psnrBetween(frames[0], frames[1]);
      outcome.checks.add(
        Check(
          'frames_differ',
          p1 == null
              ? CheckStatus.skip
              : (p1 >= 45
                    ? CheckStatus.fail
                    : (p1 >= 35 ? CheckStatus.warn : CheckStatus.pass)),
          p1 == null
              ? 'PSNR unavailable'
              : 'PSNR ${p1.toStringAsFixed(1)} dB '
                    '(pass < 35, fail >= 45)',
        ),
      );

      if (frames.length >= 3) {
        final p2 = await psnrBetween(frames[1], frames[2]);
        final p3 = await psnrBetween(frames[0], frames[2]);
        final looping = p2 != null && p3 != null && p2 >= 48 && p3 >= 48;
        outcome.checks.add(
          Check(
            'no_loop',
            p2 == null || p3 == null
                ? CheckStatus.skip
                : (looping ? CheckStatus.fail : CheckStatus.pass),
            p2 == null || p3 == null
                ? 'PSNR unavailable'
                : 'mid/end ${p2.toStringAsFixed(1)} dB, '
                      'start/end ${p3.toStringAsFixed(1)} dB',
          ),
        );
      } else {
        outcome.checks.add(
          const Check('no_loop', CheckStatus.skip, 'only two frames'),
        );
      }

      final stats = await frameStats(frames[0], timeout: const Duration(seconds: 15));
      if (stats.ok) {
        outcome.checks.add(
          Check(
            'frame_not_black',
            stats.yavg >= 16
                ? CheckStatus.pass
                : (stats.yavg >= 8 ? CheckStatus.warn : CheckStatus.fail),
            'YAVG ${stats.yavg.toStringAsFixed(1)} '
            '(pass >= 16, fail < 8)',
          ),
        );
        outcome.checks.add(
          Check(
            'sharpness',
            CheckStatus.info,
            'YAVG ${stats.yavg.toStringAsFixed(1)}, '
            'SATAVG ${stats.satavg.toStringAsFixed(1)}, '
            'luma ${stats.ymin.toStringAsFixed(0)}..'
            '${stats.ymax.toStringAsFixed(0)} (info only)',
          ),
        );
      } else {
        outcome.checks.add(
          const Check('frame_not_black', CheckStatus.skip, 'stats failed'),
        );
        outcome.checks.add(
          const Check('sharpness', CheckStatus.info, 'stats failed'),
        );
      }
    } else {
      for (final name in const [
        'frames_differ',
        'no_loop',
        'frame_not_black',
      ]) {
        outcome.checks.add(Check(name, CheckStatus.skip, 'frames not grabbed'));
      }
      outcome.checks.add(
        const Check('sharpness', CheckStatus.info, 'frames not grabbed'),
      );
    }
  } else {
    for (final name in const [
      'frames_differ',
      'no_loop',
      'frame_not_black',
    ]) {
      outcome.checks.add(
        Check(name, CheckStatus.skip, 'probe failed, no frames'),
      );
    }
    outcome.checks.add(
      const Check('sharpness', CheckStatus.info, 'probe failed'),
    );
  }

  // Frames are stored on disk; the report embeds them base64.
  _score(outcome);
  return outcome;
}

// Per-source scratch used by the ladder checks.
int _declaredHeight = 0;
int _declaredBitrate = 0;

VariantInfo? _pickVariant(PlaylistInfo master) {
  VariantInfo? best;
  for (final v in master.variants) {
    if (v.height > 1080) continue;
    if (best == null || v.bandwidth > best.bandwidth) best = v;
  }
  if (best != null) return best;
  return master.variants.isEmpty ? null : master.variants.first;
}

// ---------------------------------------------------------------------------
// Individual checks
// ---------------------------------------------------------------------------

Check _headersUsedCheck(
  Map<String, String>? declared,
  Map<String, String> sent,
) {
  const defaults = {'connection', 'accept', 'user-agent'};
  final extra = sent.keys
      .where((k) => !defaults.contains(k.toLowerCase()))
      .toList();
  if (declared == null || declared.isEmpty) {
    return Check(
      'headers_used',
      CheckStatus.pass,
      extra.isEmpty ? 'browser UA only' : 'sent ${extra.join(', ')}',
    );
  }
  final kept = declared.keys
      .where((k) => sent.keys.any((h) => h.toLowerCase() == k.toLowerCase()))
      .toList();
  if (kept.length == declared.length) {
    return Check(
      'headers_used',
      CheckStatus.pass,
      'sent ${kept.join(', ')}',
    );
  }
  final dropped = declared.keys.where((k) => !kept.contains(k)).toList();
  return Check(
    'headers_used',
    CheckStatus.warn,
    'dropped ${dropped.join(', ')}',
  );
}

Check _pageTitleCheck(PageTitle page, TargetRun target) {
  final title = page.best.trim();
  if (title.isEmpty) {
    return const Check(
      'page_title_match',
      CheckStatus.skip,
      'page has no <title>/og:title',
    );
  }
  final overlap = tokenOverlap(title, target.title);
  final yearHit = target.year != null && title.contains('${target.year}');
  if (overlap >= 0.4 || yearHit) {
    return Check(
      'page_title_match',
      CheckStatus.pass,
      'page title "$title"',
    );
  }
  return Check(
    'page_title_match',
    CheckStatus.warn,
    'page title "$title" does not name the title '
    '(normal for embed players, suspicious for a download page)',
  );
}

Check _expiryCheck(String url) {
  DateTime? expiry;
  try {
    final uri = Uri.parse(url);
    for (final key in const ['exp', 'expires', 'expiry', 'expire']) {
      final raw = uri.queryParameters[key];
      final value = double.tryParse(raw ?? '');
      if (value == null || value <= 0) continue;
      final ms = value > 1e12 ? value : value * 1000;
      final at = DateTime.fromMillisecondsSinceEpoch(ms.round(), isUtc: true);
      if (at.year >= 2000 && at.year <= 2100) {
        expiry = at;
        break;
      }
    }
  } catch (_) {
    // Fall through to "no expiry parameter".
  }

  if (expiry == null) {
    return const Check(
      'url_expiry',
      CheckStatus.skip,
      'no exp/expires query parameter',
    );
  }
  final left = expiry.difference(DateTime.now().toUtc());
  if (left.isNegative) {
    return Check(
      'url_expiry',
      CheckStatus.fail,
      'expired ${fmtDuration(-left.inSeconds.toDouble())} ago',
    );
  }
  if (left.inMinutes < 10) {
    return Check(
      'url_expiry',
      CheckStatus.warn,
      'expires in ${left.inMinutes}m ${left.inSeconds % 60}s',
    );
  }
  return Check(
    'url_expiry',
    CheckStatus.pass,
    'expires in ${fmtDuration(left.inSeconds.toDouble())}',
  );
}

Check _audioLangCheck(ProbeResult probe, TargetRun target) {
  if (probe.audioStreams == 0) {
    return const Check('audio_lang_match', CheckStatus.skip, 'no audio stream');
  }
  final allowed = _langAliases[target.language] ?? {target.language};
  final tagged = probe.audioLangs
      .map((l) => l.toLowerCase().trim())
      .where((l) => l.isNotEmpty && l != 'und')
      .toList();
  if (tagged.isEmpty) {
    return Check(
      'audio_lang_match',
      CheckStatus.warn,
      'audio stream is untagged; cannot prove ${target.language}',
    );
  }
  if (tagged.any(allowed.contains)) {
    return Check(
      'audio_lang_match',
      CheckStatus.pass,
      'audio tags: ${tagged.join(', ')}',
    );
  }
  return Check(
    'audio_lang_match',
    CheckStatus.fail,
    'audio tagged ${tagged.join(', ')}, expected ${target.language}',
  );
}

List<Check> _durationChecks(
  ProbeResult probe,
  TargetRun target,
  PlaylistInfo? playlist,
) {
  final checks = <Check>[];
  final measured = probe.durationSec;

  if (measured <= 0) {
    checks.add(
      const Check('duration_vs_tmdb', CheckStatus.skip, 'no measured duration'),
    );
    checks.add(
      const Check('min_duration', CheckStatus.skip, 'no measured duration'),
    );
  } else {
    checks.add(
      Check(
        'min_duration',
        measured >= 300
            ? CheckStatus.pass
            : (measured >= 60 ? CheckStatus.warn : CheckStatus.fail),
        'measured ${fmtDuration(measured)} '
        '(pass >= 5m, fail < 1m)',
      ),
    );

    if (target.tmdbRuntimeSec <= 0) {
      checks.add(
        const Check(
          'duration_vs_tmdb',
          CheckStatus.skip,
          'TMDB runtime unknown',
        ),
      );
    } else {
      final ratio = measured / target.tmdbRuntimeSec;
      checks.add(
        Check(
          'duration_vs_tmdb',
          ratio >= 0.88 && ratio <= 1.12
              ? CheckStatus.pass
              : (ratio >= 0.7 && ratio <= 1.35
                    ? CheckStatus.warn
                    : CheckStatus.fail),
          'measured ${fmtDuration(measured)} vs TMDB '
          '${fmtDuration(target.tmdbRuntimeSec)} '
          '(${(ratio * 100).toStringAsFixed(0)}%)',
        ),
      );
    }
  }

  if (playlist != null && playlist.totalDuration > 0 && measured > 0) {
    final ratio = playlist.totalDuration / measured;
    checks.add(
      Check(
        'playlist_duration_consistent',
        ratio >= 0.9 && ratio <= 1.1
            ? CheckStatus.pass
            : (ratio >= 0.7 && ratio <= 1.3
                  ? CheckStatus.warn
                  : CheckStatus.fail),
        'playlist ${fmtDuration(playlist.totalDuration)} vs '
        'ffprobe ${fmtDuration(measured)} '
        '(${(ratio * 100).toStringAsFixed(0)}%)',
      ),
    );
  } else {
    checks.add(
      const Check(
        'playlist_duration_consistent',
        CheckStatus.skip,
        'not HLS or no duration',
      ),
    );
  }

  return checks;
}

// ---------------------------------------------------------------------------
// Frames
// ---------------------------------------------------------------------------

Future<List<String>> _grabFrames(
  String url,
  Map<String, String> headers,
  double duration,
  String base,
  Directory outDir,
) async {
  final files = <String>[];
  final fractions = <double>[0.12, 0.5, 0.86];
  for (var i = 0; i < fractions.length; i++) {
    final raw = duration * fractions[i];
    final max = duration > 4 ? duration - 2 : 1.0;
    final at = raw.clamp(0.5, max).toDouble();
    final path = '${outDir.path}/$base-f$i.jpg';
    final ok = await grabFrame(
      url,
      at,
      path,
      headers: headers,
      width: 480,
      timeout: _frameTimeout,
      remote: true,
    );
    if (!ok) break;
    files.add(path);
  }
  return files;
}

// ---------------------------------------------------------------------------
// Scoring
// ---------------------------------------------------------------------------

void _score(SourceOutcome s) {
  final hardFail = s.checks.any(
    (c) => c.hard && c.status == CheckStatus.fail,
  );
  final softFails = s.checks
      .where((c) => !c.hard && c.status == CheckStatus.fail)
      .length;
  final warns = s.checks
      .where((c) => c.status == CheckStatus.warn)
      .length;

  if (hardFail) {
    s.status = 'UNPLAYABLE';
  } else if (s.kind == 'gated') {
    // The host refused this client (rate limit, hotlink rule, TLS
    // fingerprint, captcha). The phone and Brave present differently, so the
    // honest verdict is "we could not settle it", never "unplayable".
    s.status = 'UNVERIFIED';
  } else if (s.kind == 'dash') {
    s.status = 'UNVERIFIED';
  } else if (s.kind == 'embed' || s.kind == 'html') {
    s.status = 'WEBVIEW_ONLY';
  } else if (softFails > 0) {
    s.status = 'DEGRADED';
  } else {
    s.status = 'PLAYABLE';
  }

  const highRisk = {'duration_consensus', 'frames_differ', 'no_loop'};
  final high = s.checks.any(
    (c) => highRisk.contains(c.name) && c.status == CheckStatus.fail,
  );
  if (high) {
    s.pollutionRisk = 'high';
  } else if (softFails >= 2 || warns >= 4) {
    s.pollutionRisk = 'medium';
  } else {
    s.pollutionRisk = 'low';
  }

  final ran = s.checks
      .where(
        (c) => c.status != CheckStatus.skip && c.status != CheckStatus.info,
      )
      .length;
  final skipped = s.checks
      .where((c) => c.status == CheckStatus.skip)
      .length;
  s.confidence = ran + skipped == 0 ? 0 : ran / (ran + skipped);

  if (s.notes.isEmpty) {
    if (s.status == 'WEBVIEW_ONLY') {
      s.notes = 'Embed page: only the app webview can prove it.';
    } else if (s.status == 'UNPLAYABLE') {
      final first = s.checks.firstWhere(
        (c) => c.hard && c.status == CheckStatus.fail,
        orElse: () => const Check('', CheckStatus.fail, ''),
      );
      if (first.name.isNotEmpty) s.notes = '${first.name}: ${first.detail}';
    }
  }
}

// ---------------------------------------------------------------------------
// Target post-processing
// ---------------------------------------------------------------------------

void _postProcess(TargetRun target) {
  final sources = target.sources;
  if (sources.isEmpty) return;

  // provider_yield: did this provider hand out anything that reached media?
  final byProvider = <String, List<SourceOutcome>>{};
  for (final s in sources) {
    byProvider.putIfAbsent(s.provider, () => []).add(s);
  }
  for (final entry in byProvider.entries) {
    final list = entry.value;
    final viable = list
        .where((s) => s.status == 'PLAYABLE' || s.status == 'DEGRADED')
        .length;
    final webview = list.where((s) => s.status == 'WEBVIEW_ONLY').length;
    final check = Check(
      'provider_yield',
      viable > 0
          ? CheckStatus.pass
          : (webview == list.length ? CheckStatus.warn : CheckStatus.fail),
      '$viable/${list.length} source(s) reached media'
      '${webview > 0 ? ', $webview webview-only' : ''}',
    );
    for (final s in list) {
      s.checks.add(check);
    }
  }

  // source_uniqueness: the same CDN URL reused by two providers is a
  // catalogue note, not a playback defect, so it is info-only.
  final seen = <String, SourceOutcome>{};
  for (final s in sources) {
    final key = _urlKey(s.url);
    final other = seen[key];
    if (other == null) {
      seen[key] = s;
      s.checks.add(
        const Check(
          'source_uniqueness',
          CheckStatus.pass,
          'unique URL within this title',
        ),
      );
    } else {
      s.checks.add(
        Check(
          'source_uniqueness',
          CheckStatus.info,
          'same URL as ${other.provider} #${other.index + 1} (info only)',
        ),
      );
    }
  }

  // Re-score: post-process checks change the warn/fail counts.
  for (final s in sources) {
    _score(s);
  }
}

String _urlKey(String url) {
  try {
    final uri = Uri.parse(url);
    return '${uri.host}${uri.path}';
  } catch (_) {
    return url;
  }
}

// ---------------------------------------------------------------------------
// Console summary
// ---------------------------------------------------------------------------

void _printSummary(Report report, File htmlFile) {
  final s = report.summary;
  print('');
  print('----------------------------------------------------------------');
  print('SUMMARY  ${s['titles']} titles x ${s['providers']} providers');
  print('  sources:    ${s['sources']}');
  print('  playable:   ${s['playable']}');
  print('  degraded:   ${s['degraded']}');
  print('  unplayable: ${s['unplayable']}');
  print('  webview:    ${s['webviewOnly']}');
  print(
    '  titles with a playable source: '
    '${s['titlesWithPlayable']}/${s['titles']}',
  );
  print('');
  print('PROVIDERS');
  for (final row in report.providerTable) {
    print(
      '  ${(row['provider'] as String).padRight(12)} '
      'answered ${row['answered']}/${row['titles']}  '
      'sources ${row['sources']}  '
      'playable ${row['playable']}  '
      'degraded ${row['degraded']}  '
      'unplayable ${row['unplayable']}  '
      'webview ${row['webview']}',
    );
  }
  print('');
  print('report: ${htmlFile.path}');
  print('----------------------------------------------------------------');
}

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

String _stamp(DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}';
}

String _shortError(Object e) {
  final text = e.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  return text.length > 160 ? '${text.substring(0, 160)}...' : text;
}
