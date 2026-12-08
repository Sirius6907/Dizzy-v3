import { useEffect, useRef } from "react";

/* Circular gallery (React Bits-inspired), desktop only.
   The existing screenshot rail stays for mobile/tablet and no-JS:
   CSS shows this ring only at >=1024px and hides the rail there. */

const SHOTS: Array<[string, string, string]> = [
  ["intro.webp", "Welcome", "Dizzy welcome screen on first launch"],
  ["home.webp", "Home", "Dizzy home screen: spotlight title, Explore and Details, New and Trending rows"],
  ["music.webp", "Music", "Music home: chart hit banner, mood chips and Made For You mixes"],
  ["music-albums.webp", "Artists & albums", "Music browse with a Your Artists row, albums for your taste and curated charts"],
  ["music-player.webp", "Player", "Full-screen music player with cover art, waveform seek bar and controls"],
  ["music-player-2.webp", "Player · Hindi", "Music player playing Sun Saathiya with a waveform seek bar"],
  ["music-player-3.webp", "Player · Up next", "Music player playing Gulabi with an up-next row underneath"],
  ["music-queue.webp", "Queue", "Music queue drawer showing the next tracks"],
  ["music-queue-2.webp", "Queue · reorder", "Queue and up-next sheet with drag handles for reordering"],
  ["music-eq.webp", "Equaliser", "Equalizer sheet with 3D spatializer, bass boost and five frequency bands"],
  ["music-album.webp", "Player · 40 in queue", "Music player for Loco with a 40-song up-next queue"],
  ["manga.webp", "Manga", "Discover Manga grid with One Piece, Blue Lock, Overgeared and Black Clover"],
  ["manga-reader.webp", "Reader", "Manga reader showing a full One Piece page with chapter and page progress"],
  ["anime.webp", "Anime", "Anime details with rating, episode count and a Watch Ep 1 button"],
  ["anime-trending.webp", "Trending anime", "Trending Anime and Airing Now grids with One Piece, Overgeared and Firefly Wedding"],
  ["audiobook.webp", "Audiobooks", "Audiobook Hub with genre filters, spotlight title and the AI Audiobook Studio"],
  ["watch-party.webp", "Watch Party", "Watch Party screen with create a room, join a room and live public rooms"],
  ["social.webp", "Social Hub", "Social Hub sheet with Listen Together, start a jam room and join with code"],
  ["downloads.webp", "Downloads", "Downloads screen with Dizzy Storage usage and Active, Video and Music tabs"],
  ["settings.webp", "Settings", "Settings with My Dizzy Wrap, Privacy and Account, Profiles and Social Hub entries"],
];

const STEP = 360 / SHOTS.length;
const RADIUS = 640;

export default function GalleryRing() {
  const wrapRef = useRef<HTMLDivElement>(null);
  const ringRef = useRef<HTMLDivElement>(null);
  const state = useRef({ rot: 0, dragging: false, lastX: 0, visible: false });

  useEffect(() => {
    const wrap = wrapRef.current;
    const ring = ringRef.current;
    if (!wrap || !ring) return;
    let reduced = false;
    try {
      reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    } catch {
      /* static ring still fine */
    }
    const s = state.current;
    const apply = () => {
      ring.style.transform = `translateZ(-${RADIUS}px) rotateY(${s.rot}deg)`;
    };
    apply();

    let raf = 0;
    const loop = () => {
      raf = requestAnimationFrame(loop);
      if (s.visible && !s.dragging && !reduced) {
        s.rot += 0.07;
        apply();
      }
    };
    raf = requestAnimationFrame(loop);

    const io = new IntersectionObserver((es) => {
      s.visible = es.some((e) => e.isIntersecting);
    });
    io.observe(wrap);

    const down = (e: PointerEvent) => {
      s.dragging = true;
      s.lastX = e.clientX;
      wrap.setPointerCapture(e.pointerId);
      wrap.style.cursor = "grabbing";
    };
    const move = (e: PointerEvent) => {
      if (!s.dragging) return;
      s.rot += (e.clientX - s.lastX) * 0.18;
      s.lastX = e.clientX;
      apply();
    };
    const up = () => {
      s.dragging = false;
      wrap.style.cursor = "";
    };
    wrap.addEventListener("pointerdown", down);
    wrap.addEventListener("pointermove", move);
    wrap.addEventListener("pointerup", up);
    wrap.addEventListener("pointercancel", up);

    // settle the front-most card toward centre after a drag
    const settle = setInterval(() => {
      if (s.dragging || !s.visible) return;
      const snap = Math.round(s.rot / STEP) * STEP;
      if (Math.abs(snap - s.rot) > 0.05) {
        s.rot += (snap - s.rot) * 0.06;
        apply();
      }
    }, 50);

    return () => {
      cancelAnimationFrame(raf);
      clearInterval(settle);
      io.disconnect();
      wrap.removeEventListener("pointerdown", down);
      wrap.removeEventListener("pointermove", move);
      wrap.removeEventListener("pointerup", up);
      wrap.removeEventListener("pointercancel", up);
    };
  }, []);

  return (
    <div className="circ" ref={wrapRef} aria-label="App screenshots ring. Drag to rotate.">
      <div className="circ-ring" ref={ringRef}>
        {SHOTS.map(([file, caption, alt], i) => (
          <figure
            key={file}
            className="circ-card"
            style={{
              transform: `translate(-50%,-50%) rotateY(${i * STEP}deg) translateZ(${RADIUS}px)`,
            }}
          >
            <img
              src={`./assets/img/shots/${file}`}
              alt={alt}
              width="760"
              height="1594"
              loading="lazy"
              decoding="async"
              draggable={false}
            />
            <figcaption>{caption}</figcaption>
          </figure>
        ))}
      </div>
    </div>
  );
}
