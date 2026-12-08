import 'package:dizzy/widgets/common/dizzy_image.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('imageKitPosterUrl', () {
    test('builds the documented remote-fetch pattern', () {
      expect(
        imageKitPosterUrl(
          'https://image.tmdb.org/t/p/w500/9gk7adHYeDvHkCSEqAvQNLV5Uge.jpg',
          500,
          'dizzyapp',
        ),
        'https://ik.imagekit.io/dizzyapp/tr:w-500,q-auto,f-auto/'
        'https://image.tmdb.org/t/p/w500/9gk7adHYeDvHkCSEqAvQNLV5Uge.jpg',
      );
    });

    test('width is interpolated per kind cap', () {
      expect(
        imageKitPosterUrl('https://image.tmdb.org/t/p/original/x.jpg', 220, 'dizzyapp'),
        contains('tr:w-220,'),
      );
      expect(
        imageKitPosterUrl('https://image.tmdb.org/t/p/original/x.jpg', 960, 'dizzyapp'),
        contains('tr:w-960,'),
      );
    });
  });
}
