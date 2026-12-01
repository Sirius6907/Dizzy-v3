// Report models and writers for the stream verification harness.
//
// JSON is the machine record. HTML is the owner-facing sheet: one card per
// source with a poster, a frame strip, every check, and the questions only a
// human can answer.
//
// ASCII only: this file is read on Windows terminals.

import 'dart:convert';
import 'dart:io';

// ---------------------------------------------------------------------------
// Models
// ---------------------------------------------------------------------------

enum CheckStatus { pass, warn, fail, info, skip }

extension CheckStatusText on CheckStatus {
  String get label => switch (this) {
    CheckStatus.pass => 'pass',
    CheckStatus.warn => 'warn',
    CheckStatus.fail => 'fail',
    CheckStatus.info => 'info',
    CheckStatus.skip => 'skip',
  };
}

class Check {
  final String name;
  final CheckStatus status;
  final String detail;
  final bool hard;

  const Check(this.name, this.status, this.detail, {this.hard = false});

  Map<String, dynamic> toJson() => {
    'name': name,
    'status': status.label,
    'hard': hard,
    'detail': detail,
  };
}

class MediaInfo {
  final double durationSec;
  final int width;
  final int height;
  final int bitrate;
  final String videoCodec;
  final String audioCodec;
  final List<String> audioLangs;
  final int videoStreams;
  final int audioStreams;
  final String formatName;

  const MediaInfo({
    required this.durationSec,
    required this.width,
    required this.height,
    required this.bitrate,
    required this.videoCodec,
    required this.audioCodec,
    required this.audioLangs,
    required this.videoStreams,
    required this.audioStreams,
    required this.formatName,
  });

  static const empty = MediaInfo(
    durationSec: 0,
    width: 0,
    height: 0,
    bitrate: 0,
    videoCodec: '',
    audioCodec: '',
    audioLangs: [],
    videoStreams: 0,
    audioStreams: 0,
    formatName: '',
  );

  bool get hasVideo => videoStreams > 0;

  Map<String, dynamic> toJson() => {
    'durationSec': durationSec,
    'width': width,
    'height': height,
    'bitrate': bitrate,
    'videoCodec': videoCodec,
    'audioCodec': audioCodec,
    'audioLangs': audioLangs,
    'videoStreams': videoStreams,
    'audioStreams': audioStreams,
    'formatName': formatName,
  };
}

/// One scraped source after every check that could run.
class SourceOutcome {
  final String provider;
  final int index;
  final String label;

  // hls | master | mp4 | html | embed | dash | unknown. Known only after the
  // response is sniffed, so it is assigned during verification.
  String kind;
  final String url; // redacted
  final bool embed;

  String status = 'UNVERIFIED';
  String pollutionRisk = 'low';
  double confidence = 0;
  String notes = '';
  MediaInfo media = MediaInfo.empty;
  final List<Check> checks = [];
  final List<String> frames = [];
  final List<String> frameCaptions = [];

  SourceOutcome({
    required this.provider,
    required this.index,
    required this.label,
    required this.kind,
    required this.url,
    this.embed = false,
  });

  Check? check(String name) {
    for (final c in checks) {
      if (c.name == name) return c;
    }
    return null;
  }

  int get passed => checks.where((c) => c.status == CheckStatus.pass).length;
  int get failed => checks.where((c) => c.status == CheckStatus.fail).length;
  int get warned => checks.where((c) => c.status == CheckStatus.warn).length;
  int get ran => checks
      .where(
        (c) => c.status != CheckStatus.skip && c.status != CheckStatus.info,
      )
      .length;

  String get host {
    try {
      return Uri.parse(url).host;
    } catch (_) {
      return '';
    }
  }

  Map<String, dynamic> toJson() => {
    'provider': provider,
    'index': index,
    'label': label,
    'kind': kind,
    'embed': embed,
    'url': url,
    'status': status,
    'pollutionRisk': pollutionRisk,
    'confidence': (confidence * 100).round(),
    'notes': notes,
    'media': media.toJson(),
    'checks': checks.map((c) => c.toJson()).toList(),
  };
}

class ProviderRun {
  final String provider;
  int ms = 0;
  int rawSources = 0;
  String? error;
  final List<SourceOutcome> sources = [];

  ProviderRun(this.provider);

  Map<String, dynamic> toJson() => {
    'provider': provider,
    'ms': ms,
    'rawSources': rawSources,
    'error': error,
    'sources': sources.map((s) => s.toJson()).toList(),
  };
}

class TargetRun {
  final String id;
  final int tmdbId;
  final String type; // movie | series
  final String title;
  final int? year;
  final int? season;
  final int? episode;
  final String language;

  double tmdbRuntimeSec = 0;
  String imdbId = '';
  String posterFile = '';

  final List<ProviderRun> providers = [];

  TargetRun({
    required this.id,
    required this.tmdbId,
    required this.type,
    required this.title,
    required this.year,
    required this.season,
    required this.episode,
    required this.language,
  });

  List<SourceOutcome> get sources =>
      providers.expand((p) => p.sources).toList();

  int count(String status) =>
      sources.where((s) => s.status == status).length;

  String get verdict {
    final total = sources.length;
    if (total == 0) return 'NO SOURCES';
    if (count('PLAYABLE') > 0) return 'HAS PLAYABLE';
    if (count('DEGRADED') > 0) return 'DEGRADED ONLY';
    if (count('WEBVIEW_ONLY') == total) return 'WEBVIEW ONLY';
    return 'UNPLAYABLE';
  }

  String get displayTitle {
    if (type == 'series') {
      return '$title S${season ?? 1}E${episode ?? 1}';
    }
    return year == null ? title : '$title ($year)';
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'tmdbId': tmdbId,
    'type': type,
    'title': title,
    'year': year,
    'season': season,
    'episode': episode,
    'language': language,
    'tmdbRuntimeSec': tmdbRuntimeSec,
    'imdbId': imdbId,
    'verdict': verdict,
    'providers': providers.map((p) => p.toJson()).toList(),
  };
}

class Report {
  final String stamp;
  final DateTime startedAt;
  final List<TargetRun> targets;
  final List<String> providerOrder;

  Report({
    required this.stamp,
    required this.startedAt,
    required this.targets,
    required this.providerOrder,
  });

  Map<String, dynamic> get summary {
    final all = targets.expand((t) => t.sources).toList();
    return {
      'titles': targets.length,
      'providers': providerOrder.length,
      'sources': all.length,
      'playable': all.where((s) => s.status == 'PLAYABLE').length,
      'degraded': all.where((s) => s.status == 'DEGRADED').length,
      'unplayable': all.where((s) => s.status == 'UNPLAYABLE').length,
      'webviewOnly': all.where((s) => s.status == 'WEBVIEW_ONLY').length,
      'titlesWithPlayable': targets
          .where((t) => t.count('PLAYABLE') > 0)
          .length,
    };
  }

  /// Per provider: how many titles answered, and how those sources scored.
  List<Map<String, dynamic>> get providerTable {
    final rows = <Map<String, dynamic>>[];
    for (final name in providerOrder) {
      var answered = 0;
      final sources = <SourceOutcome>[];
      var ms = 0;
      var errors = 0;
      for (final t in targets) {
        for (final p in t.providers) {
          if (p.provider != name) continue;
          ms += p.ms;
          if (p.error != null || p.rawSources > 0) answered++;
          if (p.error != null) errors++;
          sources.addAll(p.sources);
        }
      }
      rows.add({
        'provider': name,
        'answered': answered,
        'titles': targets.length,
        'ms': ms,
        'errors': errors,
        'sources': sources.length,
        'playable': sources.where((s) => s.status == 'PLAYABLE').length,
        'degraded': sources.where((s) => s.status == 'DEGRADED').length,
        'unplayable': sources.where((s) => s.status == 'UNPLAYABLE').length,
        'webview': sources.where((s) => s.status == 'WEBVIEW_ONLY').length,
      });
    }
    return rows;
  }

  Map<String, dynamic> toJson() => {
    'stamp': stamp,
    'startedAt': startedAt.toIso8601String(),
    'summary': summary,
    'providerTable': providerTable,
    'targets': targets.map((t) => t.toJson()).toList(),
  };
}

// ---------------------------------------------------------------------------
// Writers
// ---------------------------------------------------------------------------

String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String _b64(String path) {
  if (path.isEmpty) return '';
  final f = File(path);
  if (!f.existsSync()) return '';
  return base64Encode(f.readAsBytesSync());
}

String _imgTag(String path, {String cls = '', String alt = ''}) {
  final data = _b64(path);
  if (data.isEmpty) return '';
  return '<img class="$_esc(cls)" alt="${_esc(alt)}" '
      'src="data:image/jpeg;base64,$data">';
}

String _dur(double sec) {
  if (sec <= 0) return '-';
  final t = sec.round();
  final h = t ~/ 3600;
  final m = (t % 3600) ~/ 60;
  final s = t % 60;
  if (h > 0) return '${h}h ${m.toString().padLeft(2, '0')}m';
  return '${m}m ${s.toString().padLeft(2, '0')}s';
}

String _mbps(int bits) {
  if (bits <= 0) return '-';
  return '${(bits / 1000000).toStringAsFixed(2)} Mbps';
}

const String _css = r'''
:root{--bg:#0b0c0f;--card:#14161b;--line:#252932;--txt:#e8eaf0;--dim:#9aa1b1;
--ok:#3ddc84;--warn:#f5b942;--bad:#ff5d5d;--info:#5aa9ff;--skip:#6b7280}
*{box-sizing:border-box}
body{margin:0;padding:32px;background:var(--bg);color:var(--txt);
font:14px/1.5 -apple-system,"Segoe UI",Roboto,Helvetica,Arial,sans-serif}
h1{font-size:24px;margin:0 0 4px}
h2{font-size:19px;margin:40px 0 12px;padding-bottom:8px;
border-bottom:1px solid var(--line)}
h3{font-size:15px;margin:0 0 6px;display:flex;gap:10px;align-items:center;
flex-wrap:wrap}
.meta,.dim{color:var(--dim)}
.meta{font-size:12.5px;margin:0 0 24px}
.stats{display:flex;gap:12px;flex-wrap:wrap;margin:20px 0 8px}
.stat{background:var(--card);border:1px solid var(--line);border-radius:10px;
padding:12px 16px;min-width:120px}
.stat b{display:block;font-size:22px;line-height:1.2}
.stat span{font-size:11.5px;color:var(--dim);text-transform:uppercase;
letter-spacing:.06em}
table{width:100%;border-collapse:collapse;font-size:13px}
th,td{text-align:left;padding:7px 10px;border-bottom:1px solid var(--line);
vertical-align:top}
th{color:var(--dim);font-weight:600;font-size:11.5px;text-transform:uppercase;
letter-spacing:.05em}
td.num{text-align:right;font-variant-numeric:tabular-nums}
.chip{display:inline-block;padding:2px 9px;border-radius:99px;font-size:11px;
font-weight:700;letter-spacing:.04em;border:1px solid}
.c-PLAYABLE{color:var(--ok);border-color:var(--ok);background:#3ddc841a}
.c-DEGRADED{color:var(--warn);border-color:var(--warn);background:#f5b9421a}
.c-UNPLAYABLE{color:var(--bad);border-color:var(--bad);background:#ff5d5d1a}
.c-WEBVIEW_ONLY{color:var(--info);border-color:var(--info);background:#5aa9ff1a}
.c-UNVERIFIED{color:var(--skip);border-color:var(--skip)}
.c-NO_SOURCE{color:var(--skip);border-color:var(--skip)}
.s-PLAYABLE{color:var(--ok)}
.s-DEGRADED{color:var(--warn)}
.s-UNPLAYABLE{color:var(--bad)}
.s-WEBVIEW_ONLY{color:var(--info)}
.s-UNVERIFIED,.s-NO_SOURCE{color:var(--skip)}
.card{background:var(--card);border:1px solid var(--line);border-radius:12px;
padding:16px 18px;margin:14px 0}
.card.fail{border-left:3px solid var(--bad)}
.card.warn{border-left:3px solid var(--warn)}
.card.ok{border-left:3px solid var(--ok)}
.card.web{border-left:3px solid var(--info)}
.head{display:flex;gap:22px;align-items:flex-start;flex-wrap:wrap}
.poster{width:112px;border-radius:8px;display:block}
.frames{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));
gap:10px;margin:12px 0 4px;max-width:760px}
.frames figure{margin:0}
.frames img{width:100%;border-radius:6px;display:block;
background:#000;border:1px solid var(--line)}
figcaption{font-size:11.5px;color:var(--dim);margin-top:4px}
.url{font-family:ui-monospace,Consolas,monospace;font-size:11.5px;
color:var(--dim);word-break:break-all;margin:4px 0 10px}
.owner{background:#1a1d24;border:1px dashed var(--line);border-radius:10px;
padding:12px 16px;margin:14px 0}
.owner b{display:block;margin-bottom:6px;font-size:12px;letter-spacing:.05em;
text-transform:uppercase;color:var(--dim)}
.owner label{display:block;padding:3px 0;cursor:pointer}
.owner input{margin-right:8px}
details{margin:8px 0}
summary{cursor:pointer;color:var(--info);font-size:12.5px}
code{font-family:ui-monospace,Consolas,monospace;font-size:12px}
.good{color:var(--ok)}.bad{color:var(--bad)}.warn2{color:var(--warn)}
''';

String _statusClass(String status) => status.replaceAll(' ', '_');

String _checkRow(Check c) {
  final cls = switch (c.status) {
    CheckStatus.pass => 'good',
    CheckStatus.fail => 'bad',
    CheckStatus.warn => 'warn2',
    _ => 'dim',
  };
  final hard = c.hard ? ' <span class="dim">(hard)</span>' : '';
  return '<tr><td><code>${_esc(c.name)}</code>$hard</td>'
      '<td class="$cls"><b>${c.status.label}</b></td>'
      '<td>${_esc(c.detail)}</td></tr>';
}

String _sourceCard(SourceOutcome s) {
  final edge = switch (s.status) {
    'PLAYABLE' => 'ok',
    'DEGRADED' => 'warn',
    'UNPLAYABLE' => 'fail',
    'WEBVIEW_ONLY' => 'web',
    _ => '',
  };
  final b = StringBuffer()
    ..writeln('<div class="card $edge">')
    ..writeln('<h3>${_esc(s.provider)} '
        '<span class="dim">#${s.index + 1}</span> '
        '<span class="chip c-${_statusClass(s.status)}">${_esc(s.status)}</span>'
        '${s.pollutionRisk != 'low' ? ' <span class="chip c-DEGRADED">risk ${_esc(s.pollutionRisk)}</span>' : ''}'
        '</h3>')
    ..writeln('<div class="dim">${_esc(s.label)} · ${_esc(s.kind)} · '
        'confidence ${(s.confidence * 100).round()}% · '
        '${s.passed} passed / ${s.warned} warned / ${s.failed} failed</div>')
    ..writeln('<div class="url">${_esc(s.url)}</div>');

  if (s.media.hasVideo) {
    final m = s.media;
    b.writeln('<div class="dim">${m.width}x${m.height} · '
        '${_esc(m.videoCodec)}/${_esc(m.audioCodec)} · '
        '${_mbps(m.bitrate)} · ${_dur(m.durationSec)} · '
        'audio ${m.audioStreams} '
        '${m.audioLangs.isEmpty ? '(lang untagged)' : m.audioLangs.map(_esc).join(", ")}</div>');
  }

  if (s.frames.isNotEmpty) {
    b.writeln('<div class="frames">');
    for (var i = 0; i < s.frames.length; i++) {
      final cap = i < s.frameCaptions.length ? s.frameCaptions[i] : '';
      b.writeln('<figure>${_imgTag(s.frames[i], alt: cap)}'
          '<figcaption>${_esc(cap)}</figcaption></figure>');
    }
    b.writeln('</div>');
  }

  if (s.notes.isNotEmpty) {
    b.writeln('<div class="dim">${_esc(s.notes)}</div>');
  }

  b.writeln('<details><summary>checks (${s.checks.length})</summary>');
  b.writeln('<table><thead><tr><th>check</th><th>status</th>'
      '<th>detail</th></tr></thead><tbody>');
  for (final c in s.checks) {
    b.writeln(_checkRow(c));
  }
  b.writeln('</tbody></table></details></div>');
  return b.toString();
}

String _ownerBlock(TargetRun t) {
  final lang = t.language == 'hi' ? 'Hindi' : 'English';
  final episode = t.type == 'series'
      ? '<label><input type="checkbox"> This is the right episode, not a recap or a "next time" montage</label>'
      : '<label><input type="checkbox"> This is the right cut (theatrical vs extended vs remaster)</label>';
  return '<div class="owner"><b>Owner checklist - ${_esc(t.displayTitle)}</b>'
      '<label><input type="checkbox"> The frame is this title, not a lookalike</label>'
      '<label><input type="checkbox"> The audio is $lang and in sync</label>'
      '$episode'
      '<label><input type="checkbox"> No burned-in cam watermark or hardsub I cannot turn off</label>'
      '<label><input type="checkbox"> It plays without buffering on the phone (device only)</label>'
      '</div>';
}

String _targetSection(TargetRun t) {
  final b = StringBuffer()
    ..writeln('<h2>${_esc(t.displayTitle)} '
        '<span class="chip c-${t.count("PLAYABLE") > 0 ? "PLAYABLE" : "UNPLAYABLE"}">'
        '${_esc(t.verdict)}</span></h2>')
    ..writeln('<div class="head">');
  if (t.posterFile.isNotEmpty) {
    b.writeln(_imgTag(t.posterFile, cls: 'poster', alt: t.title));
  }
  b
    ..writeln('<div style="flex:1;min-width:260px">')
    ..writeln('<div>TMDB <code>${t.tmdbId}</code>'
        '${t.imdbId.isNotEmpty ? ' · IMDb <code>${_esc(t.imdbId)}</code>' : ''}'
        ' · expected runtime ${_dur(t.tmdbRuntimeSec)}'
        ' · expected audio ${_esc(t.language)}</div>')
    ..writeln('<div class="dim">${t.sources.length} sources from '
        '${t.providers.where((p) => p.sources.isNotEmpty).length} providers: '
        '${t.count("PLAYABLE")} playable, ${t.count("DEGRADED")} degraded, '
        '${t.count("UNPLAYABLE")} unplayable, '
        '${t.count("WEBVIEW_ONLY")} webview-only</div>')
    ..writeln('</div></div>')
    ..writeln(_ownerBlock(t));

  // Playable first, then degraded, then the rest.
  const order = ['PLAYABLE', 'DEGRADED', 'WEBVIEW_ONLY', 'UNPLAYABLE'];
  final sorted = [...t.sources];
  sorted.sort((a, z) {
    final ia = order.indexOf(a.status);
    final iz = order.indexOf(z.status);
    if (ia != iz) return (ia < 0 ? 99 : ia).compareTo(iz < 0 ? 99 : iz);
    return a.provider.compareTo(z.provider);
  });
  for (final s in sorted) {
    b.writeln(_sourceCard(s));
  }

  final empty = t.providers.where((p) => p.error != null).toList();
  if (empty.isNotEmpty) {
    b.writeln('<details><summary>provider errors '
        '(${empty.length})</summary><table><tbody>');
    for (final p in empty) {
      b.writeln('<tr><td><code>${_esc(p.provider)}</code></td>'
          '<td class="bad">${_esc(p.error!)}</td>'
          '<td class="num">${p.ms} ms</td></tr>');
    }
    b.writeln('</tbody></table></details>');
  }
  return b.toString();
}

String _providerTable(Report r) {
  final b = StringBuffer()
    ..writeln('<table><thead><tr><th>provider</th><th class="num">answered</th>'
        '<th class="num">sources</th><th class="num">playable</th>'
        '<th class="num">degraded</th><th class="num">unplayable</th>'
        '<th class="num">webview</th><th class="num">time</th>'
        '<th>verdict</th></tr></thead><tbody>');
  for (final row in r.providerTable) {
    final playable = row['playable'] as int;
    final unplayable = row['unplayable'] as int;
    final answered = row['answered'] as int;
    final verdict = playable > 0
        ? '<span class="s-PLAYABLE">works</span>'
        : unplayable > 0
        ? '<span class="s-UNPLAYABLE">all dead</span>'
        : answered > 0
        ? '<span class="s-DEGRADED">no sources</span>'
        : '<span class="s-UNVERIFIED">silent</span>';
    b.writeln('<tr><td><code>${_esc(row['provider'] as String)}</code></td>'
        '<td class="num">${row['answered']}/${row['titles']}</td>'
        '<td class="num">${row['sources']}</td>'
        '<td class="num">$playable</td>'
        '<td class="num">${row['degraded']}</td>'
        '<td class="num">$unplayable</td>'
        '<td class="num">${row['webview']}</td>'
        '<td class="num">${((row['ms'] as int) / 1000).toStringAsFixed(1)}s</td>'
        '<td>$verdict</td></tr>');
  }
  b.writeln('</tbody></table>');
  return b.toString();
}

Future<void> writeReport(Report report, Directory outDir) async {
  await outDir.create(recursive: true);

  final jsonFile = File('${outDir.path}/report.json');
  await jsonFile.writeAsString(
    const JsonEncoder.withIndent('  ').convert(report.toJson()),
  );

  final s = report.summary;
  final b = StringBuffer()
    ..writeln('<!doctype html><html lang="en"><head><meta charset="utf-8">')
    ..writeln('<meta name="viewport" content="width=device-width,initial-scale=1">')
    ..writeln('<title>Dizzy stream verification ${_esc(report.stamp)}</title>')
    ..writeln('<style>$_css</style></head><body>')
    ..writeln('<h1>Dizzy stream verification</h1>')
    ..writeln('<p class="meta">run ${_esc(report.stamp)} · started '
        '${report.startedAt.toIso8601String()} · '
        '${s['providers']} providers x ${s['titles']} titles</p>')
    ..writeln('<div class="stats">')
    ..writeln('<div class="stat"><b>${s['sources']}</b><span>sources</span></div>')
    ..writeln('<div class="stat"><b class="good">${s['playable']}</b>'
        '<span>playable</span></div>')
    ..writeln('<div class="stat"><b class="warn2">${s['degraded']}</b>'
        '<span>degraded</span></div>')
    ..writeln('<div class="stat"><b class="bad">${s['unplayable']}</b>'
        '<span>unplayable</span></div>')
    ..writeln('<div class="stat"><b>${s['webviewOnly']}</b>'
        '<span>webview only</span></div>')
    ..writeln('<div class="stat"><b>${s['titlesWithPlayable']}'
        '/${s['titles']}</b><span>titles with a playable source</span></div>')
    ..writeln('</div>')
    ..writeln('<p class="dim" style="max-width:820px">A source is PLAYABLE only '
        'when every hard check passed: reachable, real playlist or media, '
        'variant reachable, segment reachable and real media, a video stream, '
        'and no DRM. DEGRADED means it will open but something is off '
        '(duration, ladder, loops, language). WEBVIEW_ONLY means the source is '
        'an embed page that only the app webview can prove. Nothing here '
        'proves the picture is the promised movie - that is the checklist.</p>')
    ..writeln('<h2>Providers</h2>')
    ..writeln(_providerTable(report));

  for (final t in report.targets) {
    b.writeln(_targetSection(t));
  }

  b
    ..writeln('<h2>What this run cannot prove</h2>')
    ..writeln('<ul class="dim">')
    ..writeln('<li>That the picture is the promised title, the right cut, or '
        'the right episode - owner.</li>')
    ..writeln('<li>That the audio is the promised language and stays in sync - '
        'owner.</li>')
    ..writeln('<li>That it plays smoothly on the target phone - owner.</li>')
    ..writeln('<li>That a JS-only webview source works - owner.</li>')
    ..writeln('<li>Cam-rip detection: sharpness is reported as info only.</li>')
    ..writeln('</ul>')
    ..writeln('<p class="meta">machine record: report.json</p>')
    ..writeln('</body></html>');

  final htmlFile = File('${outDir.path}/index.html');
  await htmlFile.writeAsString(b.toString());

  stdout.writeln('report: ${htmlFile.path}');
  stdout.writeln('json:   ${jsonFile.path}');
}
