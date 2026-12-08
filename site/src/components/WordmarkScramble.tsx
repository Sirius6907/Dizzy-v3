import { useRef, useState } from "react";

/* Footer wordmark with a Decrypted-Text style hover decode.
   Desktop pointing devices only; reduced-motion never scrambles.
   Server-renders the plain wordmark so no-JS/mobile see it static. */

const TEXT = "DIZZY";
const GLYPHS = "!<>-_/[]{}=+*^?#01XZMK";

export default function WordmarkScramble() {
  const [display, setDisplay] = useState(TEXT);
  const timer = useRef<number | null>(null);

  const stop = () => {
    if (timer.current !== null) {
      window.clearInterval(timer.current);
      timer.current = null;
    }
  };

  const start = () => {
    try {
      if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
      if (!window.matchMedia("(pointer: fine)").matches) return;
    } catch {
      return;
    }
    stop();
    let frame = 0;
    timer.current = window.setInterval(() => {
      frame += 1;
      const resolved = Math.floor(frame / 4);
      let out = "";
      for (let i = 0; i < TEXT.length; i++) {
        out +=
          i < resolved
            ? TEXT[i]
            : GLYPHS[Math.floor(Math.random() * GLYPHS.length)];
      }
      setDisplay(out);
      if (resolved >= TEXT.length) {
        stop();
        setDisplay(TEXT);
      }
    }, 30);
  };

  const settle = () => {
    stop();
    setDisplay(TEXT);
  };

  return (
    <div
      className="foot-word foot-word-on"
      aria-hidden="true"
      onPointerEnter={start}
      onPointerLeave={settle}
    >
      {display}
    </div>
  );
}
