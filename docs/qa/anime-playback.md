# Anime playback - v1.3.8 QA

## The complaint, decomposed

The owner reported that anime playback shows wrong or invented episodes and
does not play the episode that is displayed. The claim is split into four
letters, each checked separately.

### A - The episode list is invented

TRUE, now fixed. `AnimeStreamService.getEpisodes` used
`totalEpisodes > 0 ? totalEpisodes : 24`, and both detail surfaces had the same
`return 24` fallback. A title whose AniList record has no episode count
therefore asked providers for 24 episodes that may not exist. [T1]

Fix: `AnimeMedia.resolvedEpisodeCount` (real count, else `nextAiring - 1`,
else 1 for a movie, else 0 = unknown). Unknown renders "not announced yet" and
no grid. Tests: `test/p9_anime_episodes_test.dart`. [T1][T2]

### B - The displayed number is not the number sent to the provider

NOT PROVEN. The boundary is explicit and consistent on the reading:
`anime_details_page.dart` passes `episodeNumber`, `AnimeStreamSheet` forwards
it, `AnimeScraperService` branches on it, and sub/dub is carried through
`initialCategory`. Numbering is season-local everywhere it was read. [T1]

What is still unproven: whether a provider that numbers absolutely (episode 13
of a split cour) answers the season-local number. That needs a live provider
response per title, not a code read. No live anime probe was run in this
round, so this letter stays UNKNOWN.

### C - The provider yields sources but the wrong episode plays

NOT PROVEN. `StreamRelevance` guards year and SxxEyy mismatches, and the
scraper's episode filter uses the requested number. No counter-example was
found in code. [T1]

What would prove it: for three titles, capture the provider URL for episode N
and ffprobe it, then confirm the media is episode N. This was not run: it
needs live extractor responses and a media probe from this host, and the
extractors that were probed in earlier rounds were HTTP scrapers, not anime
providers.

### D - The scraper set is smaller than believed

TRUE but by design. Nine extractors are wired; `anineko`,
`one_two_three_anime` and `vidnest` exist as classes with no caller, and
`anidb_extractor` is imported only for its model. `kitsu` bridging is live on
the play path. [T1]

No extractor was added or removed in v1.3.8.

## What changed in this release

- Fabricated episode counts removed (A).
- Detail page, modal and stream service now share one resolver.
- Unknown count no longer produces a 24-episode grid or a 24-episode request.

## What a tester should check

1. A finished TV anime with a known count shows exactly that many episodes and
   the last one has a source list.
2. A currently airing show shows the aired count (next episode minus one), not
   24 and not the full announced run.
3. A title whose AniList record has no count shows "not announced yet", no
   fabricated grid, and can still be played from the provider sheet.
4. Episode 1 and the last aired episode both open the number shown on the tile.

## Residual risk

If letter B is true for a split-cour provider, the displayed season-local
number will still fetch the wrong absolute episode for that provider only.
v1.3.8 does not add a mapping table; it removes the fabrication, which was
masking the mismatch with 24 fake rows.
