import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../design/prism_tokens.dart';
import '../../services/ai/wewatch_service.dart';
import '../../services/continue_watching/continue_watching_service.dart';
import '../../services/home/brand_sections_cache.dart';
import '../../utils/perf/performance_mode.dart';

/// Chrome ramp for the wordmark.
///
/// Cool greys with a blown-out specular band in the middle: the "metal catches
/// the light" look, done with a gradient instead of an image so it costs
/// nothing at runtime and scales to any resolution.
const List<Color> _chromeColors = <Color>[
  Color(0xFF59606D),
  Color(0xFFC7D1E2),
  Color(0xFFFFFFFF),
  Color(0xFF8A94A5),
  Color(0xFFF8FBFF),
  Color(0xFF444B58),
];

const List<double> _chromeStops = <double>[0.0, 0.20, 0.38, 0.58, 0.78, 1.0];

/// The specular band that crosses the wordmark. Fixed stops; the band travels
/// by translating the gradient, so nothing is rebuilt or re-measured.
const List<Color> _sweepBase = <Color>[
  Color(0x00000000),
  Color(0x1AFFFFFF),
  Color(0xFFFFFFFF),
  Color(0xFFFFFFFF),
  Color(0x00000000),
];

const List<double> _sweepStops = <double>[0.0, 0.34, 0.44, 0.52, 0.62];

/// The stage the whole sequence sits on. Matches the launcher plate so the
/// splash-to-intro hand-off reads as one surface, not two.
const Color _stage = Color(0xFF04050A);
// The app's real accent, not an invented red: the sweep's leading edge should
// agree with the rest of Prism.
const Color _fallbackAccent = PrismAccent.accent;

const String _wordmark = 'Dizzy';
const String _supportLine = 'Never wonder what to watch again.';
const String _defaultCredit = 'by sirius';

const Duration _kFullDuration = Duration(milliseconds: 3300);
const Duration _kReducedDuration = Duration(milliseconds: 700);

/// Elapsed milliseconds of each timeline, kept as doubles so the beat numbers
/// below read like the sheet they came from.
const double _kFullMs = 3300.0;
const double _kReducedMs = 700.0;

/// The intro hands off at 3060ms, not 3300ms, so the host can cross-fade the
/// last 240ms with the app already built underneath.
const double _kFinishFullMs = 3060.0;
const double _kFinishReducedMs = 640.0;
const Duration _kHostFadeDuration = Duration(milliseconds: 240);

const int _kTiles = 16;
const int _kTilesCompact = 12;

/// Support line and credit share one look; both are deliberately quiet.
// The intro sits above the Navigator, so no Material ancestor supplies a
// DefaultTextStyle. Every style here states its own decoration: without that,
// the ambient fallback style leaks a double underline under the words.
final TextStyle _supportStyle = TextStyle(
  fontFamily: PrismType.fontFamily,
  fontSize: 12.5,
  fontWeight: FontWeight.w500,
  letterSpacing: 0,
  decoration: TextDecoration.none,
  color: Colors.white.withValues(alpha: 0.62),
);

final TextStyle _creditStyle = TextStyle(
  fontFamily: PrismType.fontFamily,
  fontSize: 10.5,
  fontWeight: FontWeight.w500,
  letterSpacing: 1.6,
  decoration: TextDecoration.none,
  color: Colors.white.withValues(alpha: 0.42),
);

/// The wordmark at 100px: the reference every ratio is measured against.
const TextStyle _measureStyle = TextStyle(
  fontFamily: PrismType.fontFamily,
  fontSize: 100,
  height: 1.0,
  fontWeight: FontWeight.w700,
  letterSpacing: 0,
  decoration: TextDecoration.none,
  color: Colors.white,
);

/// Used when no poster resolved and no debug list was supplied.
const Widget _fallbackTile = DecoratedBox(
  decoration: BoxDecoration(
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[Color(0x0FFFFFFF), Color(0x05FFFFFF)],
    ),
  ),
);

/// Eased 0..1 ramp for one slice of the timeline, expressed in milliseconds.
double _seg(double ms, double begin, double end) {
  if (ms <= begin) return 0;
  if (ms >= end) return 1;
  return Curves.easeOutCubic.transform((ms - begin) / (end - begin));
}

/// Piecewise poster-field opacity for the full-motion path (sheet 5.5).
double _fullLayerOpacity(double t) {
  if (t <= 0.040) return 0;
  if (t < 0.140) return Curves.easeOutCubic.transform((t - 0.040) / 0.100);
  if (t <= 0.383) return 1.0;
  if (t < 0.500) {
    return 1.0 - 0.70 * Curves.easeOutCubic.transform((t - 0.383) / 0.117);
  }
  if (t < 0.700) {
    return 0.30 - 0.20 * Curves.easeOutCubic.transform((t - 0.500) / 0.200);
  }
  return 0.10;
}

/// Mounts the brand moment above every route, once per process launch.
///
/// The child is built and laid out immediately - the intro is an overlay, not a
/// gate - so a slow first frame can never be mistaken for a hung boot. A tap
/// anywhere dismisses it, and it never replays for the life of the process.
class BrandIntroHost extends StatefulWidget {
  const BrandIntroHost({super.key, required this.child, this.enabled = true});

  final Widget child;
  final bool enabled;

  @override
  State<BrandIntroHost> createState() => _BrandIntroHostState();
}

class _BrandIntroHostState extends State<BrandIntroHost> {
  static bool _playedThisLaunch = false;

  late bool _visible;
  bool _introOpaque = true;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _visible = widget.enabled && !_playedThisLaunch;
    if (_visible) _playedThisLaunch = true;
  }

  /// The intro reports done at 3060ms; the host owns the last 240ms so the app
  /// underneath is already mounted and the hand-off is a cross-fade, not a cut.
  void _onIntroFinished() {
    if (!mounted || !_visible || !_introOpaque) return;
    setState(() => _introOpaque = false);
    _hideTimer?.cancel();
    _hideTimer = Timer(_kHostFadeDuration, () {
      if (mounted) setState(() => _visible = false);
    });
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        widget.child,
        if (_visible)
          IgnorePointer(
            ignoring: !_introOpaque,
            child: AnimatedOpacity(
              opacity: _introOpaque ? 1.0 : 0.0,
              duration: _kHostFadeDuration,
              curve: Curves.easeOutCubic,
              child: DizzyBrandIntro(onFinished: _onIntroFinished),
            ),
          ),
      ],
    );
  }
}

/// The Dizzy cold-start signature: "Focus".
///
/// A defocused helix of real Dizzy posters racks into focus, the wordmark
/// resolves out of it, then everything releases into the app.
///
/// Beat sheet (full motion, 3300ms) - one controller drives all of it.
/// Fractions are the truth: lengthening the timeline moves every beat with it,
/// so the painters' literal milliseconds are this length times these numbers.
///   0.000-0.040  black beat, hides first-frame jank
///   0.040-0.140  poster field fades in
///   0.140-0.500  focus pull: sigma 18 -> 0 while the helix decelerates
///   0.383-0.500  field dims toward 0.30 as the wordmark arrives
///   0.467-0.684  five letters clip up from the baseline, 64ms apart
///   0.617-0.733  specular band crosses the chrome
///   0.700-0.783  support line fades up
///   0.760-0.833  "by sirius" fades up
///   0.927        onFinished(); host cross-fades the remaining 240ms
///
/// Reduced motion collapses this to a 700ms static card: no rotation, no focus
/// pull, no stagger, no sweep.
class DizzyBrandIntro extends StatefulWidget {
  const DizzyBrandIntro({
    super.key,
    required this.onFinished,
    this.accent,
    this.signOffLabel,
    this.freezeAtMs,
    this.debugPosters,
  });

  final VoidCallback onFinished;

  /// Tints the leading edge of the chrome sweep only.
  final Color? accent;

  /// Defaults to "by sirius".
  final String? signOffLabel;

  /// Freezes the timeline at this elapsed millisecond and stops the ticker.
  ///
  /// This is the only frame-accurate way to capture the sequence: no timers,
  /// no delayed futures, just a controller parked at an exact beat.
  @visibleForTesting
  final int? freezeAtMs;

  /// Bypasses every poster source so tests never touch the network.
  @visibleForTesting
  final List<String>? debugPosters;

  @override
  State<DizzyBrandIntro> createState() => _DizzyBrandIntroState();
}

class _DizzyBrandIntroState extends State<DizzyBrandIntro>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Color _accent;

  bool _started = false;
  bool _done = false;
  bool _reduced = false;
  bool _lowEnd = false;

  // Stage geometry, measured once per size change (never inside a ticker).
  double _width = 0;
  double _height = 0;
  double _cx = 0;
  double _cy = 0;
  double _helixRadius = 0;
  double _helixHeight = 0;
  double _tileWBase = 96;
  int _tileCount = _kTiles;
  BorderRadius _tileRadius = BorderRadius.circular(PrismRadius.sm);

  // Wordmark metrics, measured once with a TextPainter.
  double _wordRatio = 2.75;
  double _baselineRatio = 0.78;
  double _wordBoxRatio = 1.0;
  double _wordWidth = 0;
  final List<double> _edgeRatio = <double>[];
  final List<double> _edgeX = <double>[];
  late TextStyle _wordStyle;
  TextScaler _textScaler = TextScaler.noScaling;
  double _supportGap = PrismSpace.md;

  // Poster sources.
  List<String> _posters = const <String>[];
  List<Widget> _images = const <Widget>[];

  // Per-frame scratch, reused so the animated builders stay allocation-light.
  late final List<double> _reveal = List<double>.filled(_wordmark.length, 0);
  double _revealKey = -1;

  late List<Color> _sweepColors = _sweepBase;

  final Widget _vignette = DecoratedBox(
    decoration: BoxDecoration(
      gradient: RadialGradient(
        center: Alignment.center,
        radius: 0.95,
        colors: <Color>[
          _stage.withValues(alpha: 0.00),
          _stage.withValues(alpha: 0.00),
          _stage.withValues(alpha: 0.72),
          _stage.withValues(alpha: 1.00),
        ],
        stops: const <double>[0.0, 0.42, 0.80, 1.0],
      ),
    ),
  );

  ui.Shader? _cachedChrome;
  Rect? _cachedChromeBounds;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this);
    _accent = widget.accent ?? _fallbackAccent;
    // The sweep's leading edge is the only place the accent appears.
    final Color tint = Color.alphaBlend(
      _accent.withValues(alpha: 0.06),
      const Color(0xFFFFFFFF),
    );
    _sweepColors = <Color>[
      _sweepBase[0],
      const Color(0x1AFFFFFF),
      tint,
      const Color(0xB3FFFFFF),
      _sweepBase[4],
    ];
    _seedPosters();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final MediaQueryData? data = MediaQuery.maybeOf(context);
    _reduced =
        (data?.disableAnimations ?? false) ||
        (data?.accessibleNavigation ?? false);
    _lowEnd = PerformanceMode.lowEndDeviceMode.value;
    _textScaler = (data?.textScaler ?? TextScaler.noScaling).clamp(
      maxScaleFactor: 1.3,
    );
    _measureWord();
    _layout(data?.size ?? const Size(400, 800));
    _startController();
  }

  @override
  void dispose() {
    _controller.removeListener(_checkFinish);
    _controller.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Timeline
  // ---------------------------------------------------------------------------

  void _startController() {
    if (_started) return;
    _started = true;
    _controller.duration = _reduced ? _kReducedDuration : _kFullDuration;

    final int? freeze = widget.freezeAtMs;
    if (freeze != null) {
      final double span = _reduced ? _kReducedMs : _kFullMs;
      _controller.value = (freeze / span).clamp(0.0, 1.0);
      _controller.stop();
      return;
    }

    _controller.addListener(_checkFinish);
    _controller.forward();
  }

  /// Fires [DizzyBrandIntro.onFinished] the moment the timeline reaches its
  /// hand-off beat. A listener - not a setState inside the ticker - so nothing
  /// rebuilds for it.
  void _checkFinish() {
    final double ms = _controller.value * (_reduced ? _kReducedMs : _kFullMs);
    final double target = _reduced ? _kFinishReducedMs : _kFinishFullMs;
    if (ms >= target - 0.5) _finish();
  }

  void _finish() {
    if (_done || !mounted) return;
    _done = true;
    widget.onFinished();
  }

  void _skip() {
    if (_done) return;
    _controller.stop();
    _controller.value = 1.0;
    _finish();
  }

  // ---------------------------------------------------------------------------
  // Poster sources
  // ---------------------------------------------------------------------------

  void _seedPosters() {
    final List<String>? debug = widget.debugPosters;
    if (debug != null) {
      _setPosters(debug);
      return;
    }
    // Source 1 is already in memory before runApp: read it synchronously so the
    // first frame has tiles and nothing awaits before paint.
    _setPosters(_continueWatchingUrls());
    unawaited(_mergeAsyncPosters());
  }

  List<String> _continueWatchingUrls() {
    final List<String> urls = <String>[];
    for (final item in ContinueWatchingService.activeItems.value) {
      final String? url = item.posterUrl;
      if (url != null) urls.add(url);
    }
    return urls;
  }

  Future<void> _mergeAsyncPosters() async {
    final List<String> merged = <String>[..._continueWatchingUrls()];
    try {
      final sections = await BrandSectionsCache.load();
      for (final section in sections) {
        for (final movie in section.movies) {
          final String? url = movie.poster;
          if (url != null) merged.add(url);
        }
      }
    } catch (_) {
      // A cold cache is not an error: the sync source may already be enough.
    }
    try {
      for (final pick in WeWatchService.starterPicks) {
        merged.add(pick.posterUrl);
      }
    } catch (_) {
      // Same: seeds are a bonus, never a requirement.
    }
    if (!mounted) return;
    setState(() => _setPosters(merged));
  }

  void _setPosters(List<String> raw) {
    final Set<String> seen = <String>{};
    final List<String> urls = <String>[];
    for (final String url in raw) {
      if (!url.startsWith('http')) continue;
      if (!seen.add(url)) continue;
      urls.add(url);
    }
    // Fixed seed: two runs of the intro stack the same way.
    urls.shuffle(math.Random(7));
    if (urls.length > _kTiles) urls.removeRange(_kTiles, urls.length);

    final List<Widget> images = <Widget>[];
    for (final String url in urls) {
      images.add(_posterImage(url));
    }
    _posters = urls;
    _images = images;
  }

  Widget _posterImage(String url) {
    return CachedNetworkImage(
      imageUrl: url,
      fit: BoxFit.cover,
      memCacheWidth: 240,
      memCacheHeight: 360,
      maxWidthDiskCache: 240,
      fadeInDuration: const Duration(milliseconds: 220),
      fadeOutDuration: Duration.zero,
      placeholder: (_, __) => const SizedBox.shrink(),
      errorWidget: (_, __, ___) => const SizedBox.shrink(),
    );
  }

  Widget _tileChild(int index) {
    if (_posters.isEmpty || _images.isEmpty) return _fallbackTile;
    return _images[index % _images.length];
  }

  // ---------------------------------------------------------------------------
  // Measurement
  // ---------------------------------------------------------------------------

  /// The wordmark is measured once at 100px so the ratio, the baseline and the
  /// five glyph bands are exact for any size without laying text out per frame.
  void _measureWord() {
    if (_edgeRatio.isNotEmpty) return;
    final TextPainter painter = TextPainter(
      text: const TextSpan(text: _wordmark, style: _measureStyle),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();

    _wordRatio = painter.width / 100;
    _wordBoxRatio = painter.height / 100;
    _baselineRatio =
        painter.computeDistanceToActualBaseline(TextBaseline.alphabetic) / 100;
    for (int i = 0; i <= _wordmark.length; i++) {
      final Offset caret = painter.getOffsetForCaret(
        TextPosition(offset: i),
        Rect.zero,
      );
      _edgeRatio.add(caret.dx / 100);
    }
    painter.dispose();
  }

  void _layout(Size size) {
    _width = size.width;
    _height = size.height;
    _cx = _width / 2;
    _cy = _height / 2;

    final double minSide = math.min(_width, _height);
    _helixRadius = minSide * 0.42;
    _helixHeight = _height * 0.62;
    // Keyed off the shortest side, not the width: a width-driven tile grew to
    // 132x198 in an 800x360 viewport and swallowed the wordmark whole.
    _tileWBase = (minSide * 0.19).clamp(44.0, 104.0);
    _tileCount = (_reduced || _lowEnd || _width < 360 || _height < 700)
        ? _kTilesCompact
        : _kTiles;
    _tileRadius = BorderRadius.circular(PrismRadius.sm);

    // The wordmark keeps its exact optical width whatever the OS text scale:
    // the size is measured here, so the glyph bands must match it precisely.
    // Support line and credit still honour the clamp below.
    final double scale = _textScaler.scale(1).clamp(0.5, 3.0);
    final double ratio = _wordRatio <= 0 ? 2.75 : _wordRatio;
    // 62% of the width is the mark's optical target; the height cap keeps it
    // from eating a landscape viewport.
    final double targetW = math.min(
      (_width * 0.62).clamp(150.0, 300.0),
      _height * 0.52,
    );
    _wordWidth = targetW;
    final double fontSize = targetW / (ratio * scale);
    _wordStyle = TextStyle(
      fontFamily: PrismType.fontFamily,
      fontSize: fontSize,
      height: 1.0,
      fontWeight: FontWeight.w700,
      letterSpacing: 0,
      decoration: TextDecoration.none,
      color: Colors.white,
    );

    final double markSize = fontSize * scale;
    _edgeX
      ..clear()
      ..addAll(_edgeRatio.map((double e) => e * markSize));

    // PrismSpace.md below the baseline, not below the line box: Poppins' 'y'
    // descender would otherwise eat a third of the gap. The floor scales with
    // the mark so a 248px wordmark never touches its support line.
    final double descender = (_wordBoxRatio - _baselineRatio) * markSize;
    _supportGap = math.max(PrismSpace.md - descender, markSize * 0.12);
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    // The accessible tree for a 3-second brand card is one sentence: both
    // scenes exclude their own semantics so nothing is read twice.
    return Semantics(
      container: true,
      label: 'Dizzy. Never wonder what to watch again.',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _skip,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            const ColoredBox(color: _stage),
            RepaintBoundary(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (BuildContext context, Widget? child) =>
                    _posterFrame(_controller.value),
              ),
            ),
            // Vignette over the poster field, never a bloom behind the mark.
            _vignette,
            ExcludeSemantics(
              child: RepaintBoundary(
                child: AnimatedBuilder(
                  animation: _controller,
                  builder: (BuildContext context, Widget? child) =>
                      _textFrame(_controller.value),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Scene 1: the poster helix
  // ---------------------------------------------------------------------------

  Widget _posterFrame(double t) {
    final double ms = _reduced ? t * _kReducedMs : t * _kFullMs;
    final double layerOpacity = _reduced
        ? 0.55 * _seg(ms, 0, 220)
        : _fullLayerOpacity(t);

    double focusDeficit;
    if (_reduced) {
      // Static soft: a fixed defocus, never animated.
      focusDeficit = 0.30;
    } else if (t < 0.50) {
      focusDeficit = 1.0 - Curves.easeOutCubic.transform(t / 0.50);
    } else {
      focusDeficit = 0.0;
    }
    final double sigma = focusDeficit * (_lowEnd ? 10.0 : 18.0);

    // Fast spin that decelerates into the focus pull, then creeps. Reduced
    // motion holds the helix still.
    final double spin = _reduced
        ? 0.0
        : Curves.easeOutCubic.transform((t / 0.55).clamp(0.0, 1.0));
    final double scrollProgress = _reduced ? 0.0 : 0.75 * spin + 0.25 * t;
    final double crawl = (_reduced || _lowEnd) ? 0.0 : t * 40.0;
    final double phase = 2 * math.pi * scrollProgress;

    final List<Widget> tiles = <Widget>[];
    for (int i = 0; i < _tileCount; i++) {
      final double u = (i + 0.5) / _tileCount;
      final double a = 2 * math.pi * (u * 2.4) + phase;
      final double depth = math.cos(a);
      final double persp = 1.0 / (1.0 + 0.45 * (1.0 - depth));
      final double x = _cx + math.sin(a) * _helixRadius * persp;
      final double y =
          _cy + (u - 0.5) * _helixHeight * (0.55 + 0.45 * persp) - crawl;
      final double tw = _tileWBase * persp;
      final double th = tw * 1.5;
      final double op = (0.34 + 0.38 * ((depth + 1) / 2)) * layerOpacity;

      tiles.add(
        Positioned(
          left: x - tw / 2,
          top: y - th / 2,
          width: tw,
          height: th,
          child: ClipRRect(
            borderRadius: _tileRadius,
            // A stage-coloured foreground scrim instead of an Opacity widget:
            // depth costs one rect fill per tile, not one saveLayer.
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                color: _stage.withValues(alpha: (1.0 - op).clamp(0.0, 1.0)),
              ),
              child: _tileChild(i),
            ),
          ),
        ),
      );
    }

    Widget field = Stack(clipBehavior: Clip.none, children: tiles);
    // One global rack focus for the whole field; per-tile blur would cost 16
    // saveLayers. Below sigma 0.4 the filter leaves the tree entirely, because
    // an ImageFiltered at sigma 0 still pays for a layer.
    if (sigma >= 0.4) {
      field = ImageFiltered(
        imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: field,
      );
    }

    return Semantics(excludeSemantics: true, child: field);
  }

  // ---------------------------------------------------------------------------
  // Scene 2 and 3: wordmark, support line, credit
  // ---------------------------------------------------------------------------

  Widget _textFrame(double t) {
    final double ms = _reduced ? t * _kReducedMs : t * _kFullMs;

    final double wordOpacity = _reduced ? _seg(ms, 120, 420) : 1.0;
    final double supportIn = _reduced
        ? _seg(ms, 380, 560)
        : _seg(ms, 2310, 2585);
    final double creditIn = _reduced
        ? _seg(ms, 520, 640)
        : _seg(ms, 2508, 2750);
    final double supportLift = _reduced ? 0.0 : 6.0 * (1 - supportIn);
    final double sweep = _reduced ? 1.0 : _seg(ms, 2035, 2420);
    // The legibility band arrives with the mark, never before it: at 400ms the
    // poster field is still at full strength and a band would read as a stripe.
    final double bandIn = _reduced ? _seg(ms, 100, 320) : _seg(ms, 1265, 1606);

    _fillReveal(ms);

    return Center(
      // Optical centre: trim the bottom so the block sits 2% of height high.
      child: Padding(
        padding: EdgeInsets.only(bottom: _height * 0.04),
        // 3.3-second brand card, not content: at 2.0x the wordmark and the credit
        // collide and the card becomes unreadable, which is worse for a11y than
        // a clamped card. The app root already clamps to DizzyA11y.kMaxTextScale.
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: SizedBox(
            // Full bleed on purpose: a band that stops at the text would leave
            // two hard vertical edges, which reads as a rectangle, not a pool.
            width: double.infinity,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                Positioned.fill(child: _scrim(bandIn)),
                // The band is padded past the type so both gradient fades land
                // outside the glyphs. Without this the top of "Dizzy" sits in
                // the fade and tiles read straight through the cap heights.
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: PrismSpace.xl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Opacity(
                        opacity: wordOpacity,
                        child: RepaintBoundary(child: _buildWordmark(sweep)),
                      ),
                      SizedBox(height: _supportGap),
                      Transform.translate(
                        offset: Offset(0, supportLift),
                        child: Opacity(
                          opacity: supportIn,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: _wordWidth * 0.92,
                            ),
                            child: Text(
                              _supportLine,
                              textAlign: TextAlign.center,
                              style: _supportStyle,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: PrismSpace.xl),
                      DizzyBrandSignOff(
                        progress: creditIn,
                        label: widget.signOffLabel ?? _defaultCredit,
                        accent: _accent,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Neutral stage-coloured band behind the type.
  ///
  /// Not a glow and not an accent: it exists so poster tiles stop cutting
  /// through the wordmark. [strength] scales the whole thing, so the band can
  /// arrive and leave with the mark instead of popping.
  Widget _scrim(double strength) {
    final double s = strength.clamp(0.0, 1.0);
    if (s <= 0) return const SizedBox.shrink();
    final double core = 0.78 * s;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            _stage.withValues(alpha: 0.0),
            _stage.withValues(alpha: core),
            _stage.withValues(alpha: core),
            _stage.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.14, 0.86, 1.0],
        ),
      ),
    );
  }

  /// Bottom-up per-letter reveal. Five clip bands over one shaped string, so
  /// kerning survives and the mark is still a single Text.
  void _fillReveal(double ms) {
    if (_reduced) {
      final double p = _seg(ms, 120, 420);
      for (int i = 0; i < _reveal.length; i++) {
        _reveal[i] = p;
      }
    } else {
      for (int i = 0; i < _reveal.length; i++) {
        _reveal[i] = _seg(ms, 1540.0 + 64.0 * i, 2002.0 + 64.0 * i);
      }
    }
    _revealKey = ms;
  }

  Widget _buildWordmark(double sweep) {
    return ClipPath(
      clipper: _LetterRevealClipper(
        progress: _reveal,
        edges: _edgeX,
        key: _revealKey,
      ),
      child: ShaderMask(
        // The band replaces colour only where the glyphs already are.
        blendMode: BlendMode.srcATop,
        shaderCallback: (Rect bounds) => LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: _sweepColors,
          stops: _sweepStops,
          transform: _SweepTransform(sweep),
        ).createShader(bounds),
        child: ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: _chromeShader,
          child: Text(_wordmark, style: _wordStyle),
        ),
      ),
    );
  }

  ui.Shader _chromeShader(Rect bounds) {
    final ui.Shader? cached = _cachedChrome;
    if (cached != null && _cachedChromeBounds == bounds) return cached;
    _cachedChromeBounds = bounds;
    final ui.Shader shader = const LinearGradient(
      colors: _chromeColors,
      stops: _chromeStops,
    ).createShader(bounds);
    _cachedChrome = shader;
    return shader;
  }
}

/// Reveals one glyph band per letter, growing from the baseline up.
///
/// [progress] is a reused buffer filled by the builder; [key] is the timeline
/// value that changes, so reclipping stays a single comparison.
class _LetterRevealClipper extends CustomClipper<Path> {
  _LetterRevealClipper({
    required this.progress,
    required this.edges,
    required double key,
  }) : _key = key;

  final List<double> progress;
  final List<double> edges;
  final double _key;

  @override
  Path getClip(Size size) {
    final Path path = Path();
    final int count = math.min(progress.length, edges.length - 1);
    for (int i = 0; i < count; i++) {
      final double p = progress[i].clamp(0.0, 1.0);
      if (p <= 0) continue;
      path.addRect(
        Rect.fromLTRB(
          edges[i],
          size.height * (1 - p),
          edges[i + 1],
          size.height,
        ),
      );
    }
    return path;
  }

  @override
  bool shouldReclip(_LetterRevealClipper old) => old._key != _key;
}

/// Slides the specular band across the glyphs, so the light travels instead of
/// the whole gradient flashing at once.
class _SweepTransform extends GradientTransform {
  const _SweepTransform(this.t);

  final double t;

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) {
    return Matrix4.translationValues(bounds.width * (t * 1.6 - 0.8), 0, 0);
  }
}

/// The "by sirius" credit: one line of quiet text.
///
/// Public because the intro is not the only place the brand should sign off;
/// onboarding and the about sheet can reuse it with their own progress value.
/// [progress] is purely an opacity driver - there is no rule, bar or divider.
class DizzyBrandSignOff extends StatelessWidget {
  const DizzyBrandSignOff({
    super.key,
    required this.progress,
    required this.label,
    required this.accent,
  });

  final double progress;
  final String label;

  /// Kept for API compatibility; the credit itself carries no accent.
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final double p = progress.clamp(0.0, 1.0);
    if (p <= 0) return const SizedBox.shrink();
    return Opacity(
      opacity: p,
      child: Text(label, textAlign: TextAlign.center, style: _creditStyle),
    );
  }
}
