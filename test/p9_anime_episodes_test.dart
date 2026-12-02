import 'package:flutter_test/flutter_test.dart';

import 'package:dizzy/models/anime/anime_media.dart';
import 'package:dizzy/services/anime/anime_stream_service.dart';

/// P9 (v1.3.8): the episode list must match the metadata's real set.
/// The old fallback invented 24 episodes for every unknown title.
void main() {
  AnimeMedia anime({
    int totalEpisodes = 0,
    String format = 'TV',
    AnimeNextAiring? nextAiring,
  }) {
    return AnimeMedia(
      id: 1,
      titleRomaji: 'Show',
      titleEnglish: 'Show',
      titleNative: '',
      titleUserPreferred: 'Show',
      format: format,
      totalEpisodes: totalEpisodes,
      nextAiring: nextAiring,
    );
  }

  test('unknown episode count resolves to zero, never 24', () {
    expect(anime().resolvedEpisodeCount, 0);
    expect(AnimeStreamService.instance.getEpisodes(anime()), isEmpty);
  });

  test('a known count produces exactly that many real episodes', () {
    final list = AnimeStreamService.instance.getEpisodes(
      anime(totalEpisodes: 8),
    );
    expect(list, hasLength(8));
    expect(list.map((e) => e.number), [1, 2, 3, 4, 5, 6, 7, 8]);
  });

  test('a releasing show uses the aired count from nextAiring', () {
    final show = anime(
      nextAiring: const AnimeNextAiring(
        episode: 13,
        timeUntilAiringSeconds: 0,
        airingAtTimestamp: 0,
      ),
    );
    expect(show.resolvedEpisodeCount, 12);
    expect(
      AnimeStreamService.instance.getEpisodes(show),
      hasLength(12),
    );
  });

  test('a movie without a count is one episode', () {
    expect(anime(format: 'MOVIE').resolvedEpisodeCount, 1);
  });

  test('episode titles are the real numbers with no duplicates', () {
    final list = AnimeStreamService.instance.getEpisodes(
      anime(totalEpisodes: 5),
    );
    final titles = list.map((e) => e.title).toList();
    expect(titles, [
      'Episode 1',
      'Episode 2',
      'Episode 3',
      'Episode 4',
      'Episode 5',
    ]);
    expect(titles.toSet(), hasLength(5));
  });
}
