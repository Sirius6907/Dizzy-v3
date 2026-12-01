# Stream verification harness

This is not a unit test. It drives the app's **real** scrapers, the real
header merge (`PlayerSettings.resolveStreamHeaders`), and the real player-page
resolver (`HtmlStreamResolver`) against a fixed list of titles, then proves -
as far as a machine can - that every source it found actually plays.

It answers: *is this stream real media that a player could open right now, and
is it plausibly the title we asked for?* It does **not** answer whether the
picture is the right movie, the audio is the right language, or it plays
smoothly on a phone. Those stay on the owner checklist inside the report.

## Prerequisites

- Flutter SDK (project uses 3.47.x). The harness runs under `flutter test`,
  not `dart run`, because 33 scrapers import `package:flutter/*`.
- `.env` at the package root with `TMDB_API_KEY` (already required by the app).
  Without it TMDB lookups fail and duration checks downgrade to skipped.
- `ffmpeg` and `ffprobe` on `PATH` (expected at `C:\ffmpeg\bin`). Without them
  probe, duration, and frame checks report as skipped, but the run still works.

## Run

```powershell
tool\verify\run.ps1
```

Options:

```powershell
tool\verify\run.ps1 -Target dune-part-two        # one title
tool\verify\run.ps1 -MaxSources 1                # one source per provider
tool\verify\run.ps1 -NoOpen                      # do not open the report
```

Or directly:

```powershell
flutter test tool/verify/verify_test.dart --reporter expanded
flutter test tool/verify/verify_test.dart --dart-define=VERIFY_TARGET=fight-club
```

A full run (4 titles x 11 providers, up to 2 sources each) takes a few minutes;
most of that is provider timeouts, not analysis.

## Output

Each run writes a timestamped folder and points `out/latest.txt` at it:

```
tool/verify/out/<stamp>/
  index.html        owner-facing sheet (open this)
  report.json       machine record, one entry per source and check
  <id>-poster.jpg   TMDB poster for the title
  <id>-<provider>-<n>-f0.jpg ... frames grabbed from the stream
```

`out/` is gitignored: posters and frames are large and regenerate.

## What a source means

| Status | Meaning |
| --- | --- |
| `PLAYABLE` | Every hard check passed: reachable, real playlist or media, variant reachable, segment reachable and real media, a video stream, no DRM. |
| `DEGRADED` | It opens, but a soft check failed: duration off, ladder dishonest, frames frozen or looping, wrong audio language. Read the checks. |
| `UNPLAYABLE` | A hard check failed. The app would show an error or a black screen. |
| `WEBVIEW_ONLY` | An embed page with no media URL in its HTML. Only the app webview can prove it; the owner must open it on the phone. |
| `UNVERIFIED` | The host refused this client (rate limit, hotlink rule, TLS fingerprint, captcha), the source is a DASH manifest the app player cannot open, or it produced no usable body. Re-check it in Brave. |

### Gates are not death

Pirate CDNs and their proxies gate aggressively: `429 Too Many Requests`,
`403/401`, Cloudflare `error code: 1027`, `id busy - concurrency limit
reached`, captcha pages, and TLS handshake refusals. A phone and a real browser
present a different fingerprint, `Referer` and session, so those responses say
nothing about whether the stream plays. The harness reports them as `skip`,
marks the source `gated`, and lands on `UNVERIFIED` - never `UNPLAYABLE`.
`report.json` notes the reason per source.

The contract: if Brave with its ad blocker plays the raw URL, the source is
alive and the phone should play it too. Only hard checks that actually ran may
condemn a source.

Likewise, ffmpeg 8 is strict about HLS segment extensions (`.jpg`, `.html`,
extensionless). The harness passes `-extension_picky 0 -allowed_extensions ALL
-allowed_segment_extensions ALL`, the same freedom libmpv gives the app, so
those playlists are not misread as dead.

`confidence` is the share of checks that actually ran. A source with 50%
confidence has half its checks skipped - treat its verdict as weak.

`pollution_risk` is `high` when duration or frame checks failed, `medium` on
two or more soft failures, `low` otherwise.

## Checks

Hard (a failure means `UNPLAYABLE`):

`http_reachable`, `playlist_or_media`, `variant_reachable`,
`segment_reachable`, `segment_is_media`, `video_stream`, `not_drm`.

Soft (a failure means `DEGRADED`):

`duration_vs_tmdb`, `duration_consensus`, `min_duration`, `frames_differ`,
`no_loop`, `frame_not_black`, `not_parked`, `redirect_chain`, `url_expiry`,
`has_playable_ladder`, `ladder_honest`, `bitrate_honest`, `not_live`,
`playlist_duration_consistent`, `key_fetchable`, `byterange`,
`discontinuity_ratio`, `proxy_aware_resolution`, `audio_stream`,
`audio_lang_match`, `ttfb_budget`, `throughput_fit`, `provider_yield`.

Info only, never affects the verdict: `sharpness`, `source_uniqueness`,
`headers_used`, `embed_resolved` when it is skipped.

The full failure-mode taxonomy behind these names is in
`docs/qa/content-pollution-map.md`.

## What it cannot prove

The report says this too, on every page:

- that the picture is the promised title, the right cut, or the right episode;
- that the audio is the promised language and stays in sync;
- that it plays without buffering on the target phone;
- that a JS-only webview source works at all;
- cam-rip detection: sharpness is reported as info only, never judged.

Each title's report has a short checklist for exactly these. The owner ticks
them on the phone; the machine part is already done.

## Adding or changing targets

Edit `tool/verify/targets.json`:

```json
{
  "id": "dune-part-two",
  "tmdbId": 693134,
  "type": "movie",
  "title": "Dune: Part Two",
  "year": 2024,
  "language": "en"
}
```

- `tmdbId` is required; `id` falls back to `tmdb-<id>`.
- `type` is `movie` or `series`. For a series set `season` and `episode`.
- `language` drives the audio check (`en` or `hi` are the only alias sets).

## Notes and limits

- Only **active HTTP providers** run: `StreamService.builtInHttpScrapers()`
  filtered by `appActiveScrapers` and not in `retiredScrapers`. Torrent
  providers are excluded - they need the engine and a swarm.
- Sources are verified one at a time; parity with the player's sequential
  resolve. Do not parallelise sources without removing the file-level
  `_declaredHeight` / `_declaredBitrate` scratch.
- `_declaredHeight` and `_declaredBitrate` are per-source globals by design.
- URL query strings are redacted in the report (`redactUrl`) so tokens and
  signatures do not end up in a file that gets shared.
- A run with every source `UNPLAYABLE` still exits 0: the harness did its job.
  Non-zero means the harness itself crashed.
