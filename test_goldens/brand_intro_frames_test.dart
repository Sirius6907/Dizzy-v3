@Tags(<String>['golden'])
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dizzy/widgets/brand/dizzy_brand_intro.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';

/// Frames for human review only.
///
/// Lives outside `test/` on purpose: `@Tags(['golden'])` does not keep a file
/// out of a bare `flutter test` run (there is no dart_test.yaml), so 23 PNG
/// comparisons would join every suite. Run it explicitly:
///   flutter test --tags golden --update-goldens test_goldens/brand_intro_frames_test.dart
const List<String> _posters = <String>[
  'https://image.tmdb.org/t/p/w500/dizzy-intro-01.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-02.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-03.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-04.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-05.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-06.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-07.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-08.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-09.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-10.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-11.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-12.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-13.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-14.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-15.jpg',
  'https://image.tmdb.org/t/p/w500/dizzy-intro-16.jpg',
];

const List<int> _fullBeats = <int>[0, 400, 900, 1400, 1600, 1900, 2200, 2500, 2760];
const List<int> _reducedBeats = <int>[0, 120, 300, 450, 620];

final List<ui.Image> _images = <ui.Image>[];

/// Without this the goldens would render the test fallback font instead of the
/// real Poppins lockup.
Future<void> _loadFonts() async {
  final FontLoader loader = FontLoader('Poppins')
    ..addFont(rootBundle.load('assets/fonts/Poppins-Regular.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Poppins-Medium.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Poppins-SemiBold.ttf'))
    ..addFont(rootBundle.load('assets/fonts/Poppins-Bold.ttf'));
  await loader.load();
}

/// Stand-in artwork: a distinct vertical ramp per poster so the helix reads in
/// the PNGs without any network access.
Future<ui.Image> _decodePoster(int seed) {
  const int w = 240;
  const int h = 360;
  final Uint8List pixels = Uint8List(w * h * 4);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final int i = (y * w + x) * 4;
      final int band = 24 + ((x * 3 + y + seed * 23) % 150);
      pixels[i] = (band + seed * 9) % 256;
      pixels[i + 1] = (band ~/ 2 + seed * 5) % 256;
      pixels[i + 2] = (220 - band ~/ 2 + seed * 3) % 256;
      pixels[i + 3] = 255;
    }
  }
  final Completer<ui.Image> done = Completer<ui.Image>();
  ui.decodeImageFromPixels(pixels, w, h, ui.PixelFormat.rgba8888, done.complete);
  return done.future;
}

/// Seeds the image cache with the exact key CachedNetworkImage asks for, so the
/// tiles paint real pixels in a test that cannot reach the network.
/// The key is obtained from the provider itself: ResizeImageKey cannot be
/// constructed outside the framework on purpose.
Future<void> _seed(String url, ui.Image image) async {
  final ResizeImage resize = ResizeImage(
    CachedNetworkImageProvider(url, maxWidth: 240),
    width: 240,
    height: 360,
  );
  final ResizeImageKey key = await resize.obtainKey(ImageConfiguration.empty);
  PaintingBinding.instance.imageCache.putIfAbsent(
    key,
    () => OneFrameImageStreamCompleter(
      Future<ImageInfo>.value(ImageInfo(image: image.clone())),
    ),
  );
}

Future<void> _shoot(
  WidgetTester tester, {
  required Size size,
  required int ms,
  required String path,
  bool reduced = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          disableAnimations: reduced,
          accessibleNavigation: reduced,
        ),
        child: DizzyBrandIntro(
          onFinished: () {},
          freezeAtMs: ms,
          debugPosters: _posters,
        ),
      ),
    ),
  );
  // One frame to lay out, one beat for the tile fade-in to finish.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 320));

  await expectLater(find.byType(DizzyBrandIntro), matchesGoldenFile(path));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await _loadFonts();
    for (int i = 0; i < _posters.length; i++) {
      _images.add(await _decodePoster(i));
    }
  });

  setUp(() async {
    for (int i = 0; i < _posters.length; i++) {
      await _seed(_posters[i], _images[i]);
    }
  });

  for (final Size size in <Size>[const Size(400, 800), const Size(800, 360)]) {
    for (final int ms in _fullBeats) {
      final String stamp =
          '${size.width.toInt()}x${size.height.toInt()}';
      testWidgets('full motion $stamp at ${ms}ms', (tester) async {
        await _shoot(
          tester,
          size: size,
          ms: ms,
          path: 'intro/${stamp}_$ms.png',
        );
      });
    }
  }

  for (final int ms in _reducedBeats) {
    testWidgets('reduced motion 400x800 at ${ms}ms', (tester) async {
      await _shoot(
        tester,
        size: const Size(400, 800),
        ms: ms,
        reduced: true,
        path: 'intro/400x800_reduced_$ms.png',
      );
    });
  }
}
