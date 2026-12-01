# Content pollution map

Pirate sources do not fail in one way. They fail in about thirty. This file
names each failure mode, the automated signal that catches it, and the part
only a human can confirm. The verification harness
(`tool/verify/verify_test.dart`) implements the automated column and prints the
human column as a checklist.

Two-layer contract:

- **Agent** proves mechanics: reachability, playlist shape, segment bytes,
  container/codec, duration, ladder honesty, page-title identity, frame
  statistics, provider yield.
- **Owner** proves content: this is the right title, the right episode, the
  right language, the right cut, and it looks watchable.

No automated check can prove "this is the movie the poster promised". The
harness narrows the candidate to a frame strip and a duration, so the owner's
look is a yes/no, not an investigation.

---

## A. Catalogue and identity

| ID | What it looks like | Automated signal | Check |
|----|--------------------|------------------|-------|
| A1 | Wrong movie entirely (poster A, playback B) | Duration vs TMDB runtime; cross-provider duration consensus | `duration_vs_tmdb`, `duration_consensus` |
| A2 | Right movie, wrong episode | Episode runtime vs TMDB episode runtime; page title mentions season/episode | `duration_vs_tmdb`, `page_title_match` |
| A3 | Right title, wrong year/remake | Page title/og:title carries a different year | `page_title_match` |
| A4 | Right title, wrong cut (theatrical vs extended) | Duration outside tolerance but within 25 percent | `duration_vs_tmdb` (soft) |
| A5 | Provider remapped the TMDB/IMDb id internally | Provider returns 0 sources or an unrelated page title | `page_title_match`, provider yield |
| A6 | Trailer / teaser instead of the feature | Absolute duration < 5 min | `min_duration` |
| A7 | 30-second or 100-second clip labelled as the movie | Absolute duration < 5 min, or playlist duration far below TMDB | `min_duration`, `duration_vs_tmdb` |
| A8 | Same 20 seconds looped for three hours | Identical segment hashes at 30 percent and 65 percent; duplicate segment URIs | `frames_differ`, `no_loop` |
| A9 | Static card / "loading" slate with audio | Frame luma/saturation flat across timestamps; PSNR between distant frames very high | `frames_differ`, `frame_not_black` |
| A10 | Correct title text, unrelated video (bait and switch) | Page title matches but duration and frames do not; owner sees it | `duration_vs_tmdb` + owner |

## B. Transport and domain

| ID | What it looks like | Automated signal | Check |
|----|--------------------|------------------|-------|
| B1 | Domain dead / DNS failure | Socket error on fetch | `http_reachable` |
| B2 | Domain parked or for sale | HTML body contains "domain for sale", "parked", "suspended" | `not_parked` |
| B3 | TLS error or expired certificate | Handshake exception | `http_reachable` |
| B4 | Cloudflare / JS challenge instead of media | HTML body, 403/503, challenge markers | `playlist_or_media` |
| B5 | Redirect to an ad or unrelated host | Redirect chain leaves the media host | `redirect_chain` (info) |
| B6 | Signed URL expired | `exp`/`expires` in the past, or 403 on first byte | `http_reachable`, `url_expiry` |
| B7 | Token burned by a HEAD probe | HLS never trusted on HEAD; body must start `#EXTM3U` | `playlist_or_media` |
| B8 | Hotlink protection (needs Referer/Origin) | 403 without headers, 200 with provider headers | `http_reachable` + `headers_used` |
| B9 | CDN serves an error page with 200 | Content type text/html on a media URL | `playlist_or_media` |

## C. Playlist integrity

| ID | What it looks like | Automated signal | Check |
|----|--------------------|------------------|-------|
| C1 | `#EXTM3U` missing | Body does not start with `#EXTM3U` | `playlist_or_media` |
| C2 | Master with no variants | `#EXT-X-STREAM-INF` absent and no segments | `has_playable_ladder` |
| C3 | Variant 404s | Variant fetch non-2xx | `variant_reachable` |
| C4 | Ladder advertises 1080p, serves 360p | Advertised RESOLUTION vs ffprobe height | `ladder_honest` |
| C5 | Advertised 5 Mbps, serves 200 kbps | Measured segment bitrate vs BANDWIDTH | `bitrate_honest` |
| C6 | Live/rolling playlist for a catalogue movie | No `#EXT-X-ENDLIST` and type not VOD | `not_live` |
| C7 | Playlist duration disagrees with media duration | Sum of `#EXTINF` vs ffprobe duration | `playlist_duration_consistent` |
| C8 | DRM (Widevine/PlayReady/SAMPLE-AES) | `#EXT-X-KEY` method | `not_drm` |
| C9 | AES-128 key URL dead | Key URI fetch fails | `key_fetchable` |
| C10 | Byte-range-only playlist unsupported by player | `#EXT-X-BYTERANGE` present | `byterange` (info) |
| C11 | Discontinuity storm (stitched ads) | Discontinuity count high relative to segments | `discontinuity_ratio` (info) |
| C12 | Master served through a URL proxy, relative URIs unresolved | Proxy-wrapped base with inner URL; see `HlsRenditionParser.resolveUrl` | `proxy_aware_resolution` |

## D. Segment and media

| ID | What it looks like | Automated signal | Check |
|----|--------------------|------------------|-------|
| D1 | Segment 404/403 | Segment fetch non-2xx | `segment_reachable` |
| D2 | Segment is an HTML challenge page | Body starts `<html` / `<!doctype` | `segment_is_media` |
| D3 | Wrong container / corrupt bytes | Magic bytes and ffprobe | `segment_is_media`, `video_stream` |
| D4 | No video stream (audio only) | ffprobe stream list | `video_stream` |
| D5 | No audio stream (silent) | ffprobe stream list | `audio_stream` |
| D6 | Wrong audio language | ffprobe `tags.language` vs expected | `audio_lang_match` |
| D7 | Hardcoded subtitles / burned-in watermark | Not reliably automatable | owner |
| D8 | Cam-rip / screen recording | Low sharpness, high noise, low bitrate for the resolution | `sharpness` (info) + owner |
| D9 | Upscaled 360p labelled 1080p | ffprobe height vs bitrate per pixel | `ladder_honest` |
| D10 | Truncated file (moov missing / segment cut) | ffprobe fails or duration zero | `video_stream`, `duration_vs_tmdb` |
| D11 | Segment byte size absurdly small for its duration | Bytes per second below 50 kbps | `bitrate_honest` |

## E. Content identity

| ID | What it looks like | Automated signal | Check |
|----|--------------------|------------------|-------|
| E1 | Embed page names a different title | `<title>` / `og:title` token overlap with expected title | `page_title_match` |
| E2 | Page contains the title but the player loads another id | Page title matches, media duration does not | `duration_vs_tmdb` |
| E3 | Providers disagree about duration | Median duration vs each source | `duration_consensus` |
| E4 | Movie runtime matches but episode is a recap | Owner sees the frame strip | owner |
| E5 | Poster frame vs playing frame mismatch | Frame strip shown next to the TMDB poster | owner |
| E6 | Right content, wrong language track by default | ffprobe audio languages; owner hears it | `audio_lang_match` + owner |

## F. Playback experience

| ID | What it looks like | Automated signal | Check |
|----|--------------------|------------------|-------|
| F1 | Long black spinner before first frame | TTFB on master and first segment | `ttfb_budget` |
| F2 | Buffers every few seconds | Measured Mbps vs chosen rung bitrate | `throughput_fit` |
| F3 | Auto picks a rung the link cannot feed | `ThroughputProbe.sampleHls` + `StartupBandwidthPolicy` | `throughput_fit` |
| F4 | Seek hangs | Playlist has no ENDLIST / is live | `not_live` |
| F5 | Audio out of sync | Not automatable | owner |
| F6 | Stutter only on the device | Not automatable here | owner |

## G. Extraction drift

| ID | What it looks like | Automated signal | Check |
|----|--------------------|------------------|-------|
| G1 | Scraper returns 0 sources (selector/API changed) | Provider yield table | `provider_yield` |
| G2 | Scraper returns an embed page only | Media URL needs `HtmlStreamResolver` | `embed_resolved` |
| G3 | Scraper returns the same URL for every title | Fingerprint identical across targets | `source_uniqueness` |
| G4 | Provider order changed, promoted provider now dead | Promoted provider yield | `provider_yield` |

---

## Scoring

- Any hard failure (`http_reachable`, `playlist_or_media`,
  `variant_reachable`, `segment_reachable`, `segment_is_media`,
  `video_stream`, `not_drm`) makes the source `UNPLAYABLE`.
- Any soft failure makes it `DEGRADED`.
- No failure makes it `PLAYABLE`.
- `pollution_risk` is `high` when a duration/clip/loop check fails, `medium`
  when two or more soft checks fail, `low` otherwise.
- `confidence` reports how many checks actually ran. A source with a dead
  ffprobe is not "clean", it is "unproven".

## What the harness cannot prove

- That the picture is the promised movie (owner).
- That the audio is the promised language and in sync (owner).
- That the cut is the intended version (owner).
- That it plays smoothly on the target phone (owner).
- That a JS-only webview source works without running the webview (owner or
  the existing `tool/player_probe` app).
