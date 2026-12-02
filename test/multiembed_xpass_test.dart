import 'package:dizzy/services/scraper/sites/multiembed.dart';
import 'package:flutter_test/flutter_test.dart';

/// v1.3.8 P3: 2embed serves two link shapes. Matching only the `/xps` path
/// skipped the direct play.xpass.top page entirely, so titles whose only live
/// link was that page produced no sources at all.
void main() {
  test('direct movie link is recognised', () {
    expect(
      MultiEmbedScraper.isXpassUrl(
        'https://play.xpass.top/e/movie/tt0133093?autostart=true',
      ),
      isTrue,
    );
  });

  test('direct episode link is recognised', () {
    expect(
      MultiEmbedScraper.isXpassUrl(
        'https://play.xpass.top/e/tv/1399/1/3?autostart=true',
      ),
      isTrue,
    );
  });

  test('the legacy relative xps link is still recognised', () {
    expect(
      MultiEmbedScraper.isXpassUrl('https://streamsrcs.2embed.cc/xps?imdb=tt1'),
      isTrue,
    );
  });

  test('other hosts are not mistaken for xpass', () {
    expect(
      MultiEmbedScraper.isXpassUrl('https://vidsrc.xyz/embed/movie/tt1'),
      isFalse,
    );
    expect(
      MultiEmbedScraper.isXpassUrl('https://play.xpass.top.evil.example/x'),
      isFalse,
    );
  });
}
