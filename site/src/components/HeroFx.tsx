import { useEffect, useRef, useState } from "react";

/* Hero islands (React Bits-inspired):
   RotatingText, ShinyText, CircularBadge.
   All degrade: reduced-motion or no-JS leaves the server-rendered
   first word / CSS aurora exactly as designed. */

function prefersReduced(): boolean {
  try {
    return window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  } catch {
    return false;
  }
}

export function RotatingText({ words }: { words: string[] }) {
  const [idx, setIdx] = useState(0);
  const [playing, setPlaying] = useState(false);
  const ref = useRef<HTMLSpanElement>(null);

  useEffect(() => {
    if (prefersReduced() || !ref.current) return;
    const io = new IntersectionObserver(
      (es) => setPlaying(es.some((e) => e.isIntersecting)),
      { threshold: 0.2 },
    );
    io.observe(ref.current);
    return () => io.disconnect();
  }, []);

  useEffect(() => {
    if (!playing) return;
    const id = setInterval(() => setIdx((i) => (i + 1) % words.length), 2300);
    return () => clearInterval(id);
  }, [playing, words.length]);

  return (
    <span className="rot-word" ref={ref}>
      <span key={idx} className="rot-in">
        {words[idx]}
      </span>
    </span>
  );
}

export function ShinyText({ text }: { text: string }) {
  return <em className="shiny-em">{text}</em>;
}

export function CircularBadge() {
  return (
    <span className="circ-badge" aria-hidden="true">
      <svg viewBox="0 0 120 120">
        <defs>
          <path
            id="circ-path"
            d="M60,60 m-46,0 a46,46 0 1,1 92,0 a46,46 0 1,1 -92,0"
          />
        </defs>
        <text className="circ-text">
          <textPath href="#circ-path">FREE • OPEN SOURCE • NO ADS • NO ACCOUNT • </textPath>
        </text>
        <text x="60" y="65" textAnchor="middle" className="circ-core">
          DIZZY
        </text>
      </svg>
    </span>
  );
}
