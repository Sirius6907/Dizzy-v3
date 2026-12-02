import 'dart:convert';

import 'package:dizzy/services/scraper/sites/rivestream.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Captured from a live `GET /api/providers` on 2026-12-02 (http=200, 324
/// bytes). This is the evidence the stale fallback list is judged against.
const _capturedLiveList = [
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

http.Response _ok(List<String> names) => http.Response(
  jsonEncode({'data': names}),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  test('every fallback name exists in the captured live list', () {
    expect(_capturedLiveList, hasLength(34));
    for (final name in RiveStreamScraper.fallbackProviders) {
      expect(
        _capturedLiveList,
        contains(name),
        reason: '$name is not served by /api/providers any more',
      );
    }
  });

  test('one transport reset retries the live list, not the constants', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      if (calls == 1) throw const SocketExceptionStub();
      return _ok(_capturedLiveList);
    });

    final providers = await RiveStreamScraper.discoverProviders(client);

    expect(calls, 2, reason: 'a reset must trigger exactly one retry');
    expect(providers, _capturedLiveList);
    expect(providers, isNot(same(RiveStreamScraper.fallbackProviders)));
  });

  test('two failures fall back to the captured constants', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return http.Response('nope', 503);
    });

    final providers = await RiveStreamScraper.discoverProviders(client);

    expect(calls, 2);
    expect(providers, same(RiveStreamScraper.fallbackProviders));
  });

  test('an empty 200 body is a failure, never a zero-provider list', () async {
    final client = MockClient((_) async => http.Response('{"data":[]}', 200));
    final providers = await RiveStreamScraper.discoverProviders(client);
    expect(providers, same(RiveStreamScraper.fallbackProviders));
  });
}

/// A stand-in for a socket reset; the resolver only needs a thrown error.
class SocketExceptionStub implements Exception {
  const SocketExceptionStub();
}
