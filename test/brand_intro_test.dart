import 'package:dizzy/widgets/brand/dizzy_brand_intro.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Fixed poster list: no test in this file may touch the network.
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

/// Boots the intro at a real surface size so what the layout box sees and what
/// MediaQuery reports are the same thing.
Future<void> _boot(
  WidgetTester tester, {
  required VoidCallback onFinished,
  Size size = const Size(400, 800),
  bool disableAnimations = false,
  bool accessibleNavigation = false,
  double textScale = 1.0,
  List<String> posters = _posters,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
          accessibleNavigation: accessibleNavigation,
        ),
        child: DizzyBrandIntro(onFinished: onFinished, debugPosters: posters),
      ),
    ),
  );
}

void main() {
  setUp(() {
    // The poster sources read prefs before they resolve; the intro itself only
    // reads them when no debug list is supplied.
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('DizzyBrandIntro', () {
    testWidgets('completes once, not before 2760ms', (tester) async {
      int finished = 0;
      await _boot(tester, onFinished: () => finished++);
      await tester.pump();

      await tester.pump(const Duration(milliseconds: 2700));
      expect(finished, 0);

      await tester.pump(const Duration(milliseconds: 60));
      expect(finished, 1);

      await tester.pump(const Duration(milliseconds: 1000));
      expect(finished, 1);
    });

    testWidgets('reduced motion fires at 640ms', (tester) async {
      int finished = 0;
      await _boot(
        tester,
        onFinished: () => finished++,
        disableAnimations: true,
      );
      await tester.pump();

      await tester.pump(const Duration(milliseconds: 600));
      expect(finished, 0);

      await tester.pump(const Duration(milliseconds: 120));
      expect(finished, 1);
    });

    testWidgets('accessible navigation takes the reduced path', (tester) async {
      int finished = 0;
      await _boot(
        tester,
        onFinished: () => finished++,
        accessibleNavigation: true,
      );
      await tester.pump();

      await tester.pump(const Duration(milliseconds: 600));
      expect(finished, 0);

      await tester.pump(const Duration(milliseconds: 120));
      expect(finished, 1);
    });

    testWidgets('tap skips and never reports twice', (tester) async {
      int finished = 0;
      await _boot(tester, onFinished: () => finished++);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byType(DizzyBrandIntro));
      await tester.pump();
      expect(finished, 1);

      await tester.tap(find.byType(DizzyBrandIntro));
      await tester.pump();
      expect(finished, 1);
    });

    testWidgets('no posters falls back without a crash', (tester) async {
      int finished = 0;
      await _boot(
        tester,
        onFinished: () => finished++,
        posters: const <String>[],
      );
      await tester.pump();

      for (int i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(tester.takeException(), isNull);
      expect(finished, 1);
    });

    testWidgets('text scale 2.0 fits 320x568', (tester) async {
      int finished = 0;
      await _boot(
        tester,
        onFinished: () => finished++,
        size: const Size(320, 568),
        textScale: 2.0,
      );
      await tester.pump();

      for (int i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
      }
      expect(finished, 1);
    });

    testWidgets('text scale 2.0 fits 800x360', (tester) async {
      int finished = 0;
      await _boot(
        tester,
        onFinished: () => finished++,
        size: const Size(800, 360),
        textScale: 2.0,
      );
      await tester.pump();

      for (int i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.takeException(), isNull);
      }
      expect(finished, 1);
    });

    testWidgets('reduced motion keeps one constant soft blur', (tester) async {
      await _boot(
        tester,
        onFinished: () {},
        disableAnimations: true,
      );
      await tester.pump();

      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(ImageFiltered), findsOneWidget);
      final String first = tester
          .widget<ImageFiltered>(find.byType(ImageFiltered))
          .imageFilter
          .toString();

      await tester.pump(const Duration(milliseconds: 240));
      expect(find.byType(ImageFiltered), findsOneWidget);
      final String second = tester
          .widget<ImageFiltered>(find.byType(ImageFiltered))
          .imageFilter
          .toString();

      // Static soft: the sigma never changes while the card is up.
      expect(second, first);
    });

    testWidgets('exposes one brand sentence and hides the poster field', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await _boot(tester, onFinished: () {});
      await tester.pump();

      expect(
        find.bySemanticsLabel('Dizzy. Never wonder what to watch again.'),
        findsOneWidget,
      );
      // Exactly one false node for screen readers: the poster field.
      expect(
        find.byWidgetPredicate(
          (Widget widget) => widget is Semantics && widget.excludeSemantics,
        ),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('disposal mid-flight never reports finished', (tester) async {
      int finished = 0;
      await _boot(tester, onFinished: () => finished++);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1000));

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 3000));

      expect(finished, 0);
    });
  });

  group('BrandIntroHost', () {
    testWidgets('plays once per launch and cross-fades out', (tester) async {
      // `_playedThisLaunch` is process-global, so this is the only host test.
      await tester.pumpWidget(
        const MaterialApp(
          home: BrandIntroHost(
            child: Scaffold(body: Text('app')),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(DizzyBrandIntro), findsOneWidget);

      // The intro hands off at 2760ms; the host owns the last 240ms.
      await tester.pump(const Duration(milliseconds: 2800));
      await tester.pump(const Duration(milliseconds: 240));
      await tester.pump(const Duration(milliseconds: 16));

      expect(find.byType(DizzyBrandIntro), findsNothing);
      expect(find.text('app'), findsOneWidget);

      // A rebuild must not bring it back.
      await tester.pumpWidget(
        const MaterialApp(
          home: BrandIntroHost(
            child: Scaffold(body: Text('app')),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(DizzyBrandIntro), findsNothing);
    });
  });
}
