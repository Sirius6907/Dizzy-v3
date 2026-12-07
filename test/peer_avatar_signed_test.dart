import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dizzy/services/social/dizzy_social_service.dart';
import 'package:dizzy/widgets/social/peer_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 1x1 transparent PNG so NetworkImage loads succeed in tests.
final Uint8List _png1x1 = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=',
);

class _FakeHeaders extends Fake implements HttpHeaders {
  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  List<String>? operator [](String name) => null;
}

class _FakeResponse extends Fake implements HttpClientResponse {
  @override
  int get statusCode => 200;

  @override
  int get contentLength => _png1x1.length;

  @override
  HttpHeaders get headers => _FakeHeaders();

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => false;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_png1x1).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

class _FakeRequest extends Fake implements HttpClientRequest {
  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  int contentLength = -1;

  @override
  bool persistentConnection = true;

  @override
  HttpHeaders get headers => _FakeHeaders();

  @override
  Future<HttpClientResponse> close() async => _FakeResponse();
}

class _FakeClient extends Fake implements HttpClient {
  @override
  bool autoUncompress = true;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _FakeRequest();

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _FakeRequest();

  @override
  void close({bool force = false}) {}
}

class _FakeOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _FakeClient();
}

void main() {
  setUpAll(() {
    HttpOverrides.global = _FakeOverrides();
  });
  tearDownAll(() {
    HttpOverrides.global = null;
  });
  tearDown(() {
    DizzySocialService.avatarSignerForTest = null;
    DizzySocialService.signedAvatars.value = const {};
  });

  group('signed avatar resolution', () {
    test('storage path detection', () {
      expect(DizzySocialService.isAvatarStoragePath('u1/1717.jpg'), isTrue);
      expect(
        DizzySocialService.isAvatarStoragePath('https://x/y.jpg'),
        isFalse,
      );
      expect(DizzySocialService.isAvatarStoragePath('?'), isFalse);
      expect(DizzySocialService.isAvatarStoragePath(null), isFalse);
    });

    test('http passes through, token returns null, path is signed+cached', () async {
      var calls = 0;
      DizzySocialService.avatarSignerForTest = (path) async {
        calls++;
        return 'https://signed.example/$path';
      };
      expect(
        await DizzySocialService.signedAvatarUrl('https://x/a.png'),
        'https://x/a.png',
      );
      expect(await DizzySocialService.signedAvatarUrl('?'), isNull);
      expect(
        await DizzySocialService.signedAvatarUrl('u1/1.jpg'),
        'https://signed.example/u1/1.jpg',
      );
      // Second call hits the cache — signer not invoked again.
      expect(
        await DizzySocialService.signedAvatarUrl('u1/1.jpg'),
        'https://signed.example/u1/1.jpg',
      );
      expect(calls, 1);
      expect(
        DizzySocialService.cachedSignedAvatar('u1/1.jpg'),
        'https://signed.example/u1/1.jpg',
      );
    });

    test('signer failure returns null and caches nothing', () async {
      DizzySocialService.avatarSignerForTest = (_) async => null;
      expect(
        await DizzySocialService.signedAvatarUrl('u9/9.jpg'),
        isNull,
      );
      expect(DizzySocialService.cachedSignedAvatar('u9/9.jpg'), isNull);
    });
  });

  group('PeerAvatar widget', () {
    testWidgets('storage path shows initial while signing, then photo layer', (
      tester,
    ) async {
      final completer = Completer<String?>();
      var resolverCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PeerAvatar(
            avatarUrl: 'u1/2.jpg',
            fallbackName: 'Asha',
            radius: 20,
            signedUrlResolver: (_) {
              resolverCalls++;
              return completer.future;
            },
          ),
        ),
      );
      // While signing: initial underneath, no network image yet.
      expect(find.text('A'), findsOneWidget);
      expect(resolverCalls, 1);
      var avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
      expect(avatar.foregroundImage, isNull);

      completer.complete('https://signed.example/u1/2.jpg');
      await tester.pump();
      avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
      expect(avatar.foregroundImage, isNotNull);
    });

    testWidgets('http avatar renders immediately without signing', (
      tester,
    ) async {
      var resolverCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PeerAvatar(
            avatarUrl: 'https://example.com/a.png',
            fallbackName: 'Asha',
            radius: 20,
            signedUrlResolver: (_) async {
              resolverCalls++;
              return null;
            },
          ),
        ),
      );
      final avatar = tester.widget<CircleAvatar>(find.byType(CircleAvatar));
      expect(avatar.foregroundImage, isNotNull);
      expect(resolverCalls, 0);
    });
  });
}
