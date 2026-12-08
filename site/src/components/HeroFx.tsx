import { useEffect, useRef, useState } from "react";

/* Hero islands (React Bits-inspired):
   RotatingText, ShinyText, AuroraCanvas, CircularBadge.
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

type Blob = {
  x: number;
  y: number;
  r: number;
  c: string;
  a: number;
  sp: number;
  ph: number;
  amp: number;
};

const BLOBS: Blob[] = [
  { x: 0.8, y: 0.16, r: 0.62, c: "125,92,255", a: 0.3, sp: 0.00042, ph: 0, amp: 26 },
  { x: 0.88, y: 0.05, r: 0.42, c: "255,47,78", a: 0.22, sp: 0.00031, ph: 2.1, amp: 20 },
  { x: 0.1, y: 0.92, r: 0.55, c: "255,47,78", a: 0.16, sp: 0.00027, ph: 4.2, amp: 16 },
  { x: 0.42, y: 0.38, r: 0.36, c: "255,178,122", a: 0.1, sp: 0.00036, ph: 1.2, amp: 12 },
];

export function AuroraCanvas() {
  const ref = useRef<HTMLCanvasElement>(null);

  useEffect(() => {
    const canvas = ref.current;
    if (!canvas) return;
    // Desktop-only, motion-safe, data-saver-safe. Mobile keeps the CSS aurora.
    try {
      const fine = window.matchMedia("(pointer: fine)").matches;
      const wide = window.matchMedia("(min-width: 1024px)").matches;
      const conn = (navigator as { connection?: { saveData?: boolean } }).connection;
      if (!fine || !wide || prefersReduced() || conn?.saveData) return;
    } catch {
      return;
    }

    const ctx = canvas.getContext("2d");
    if (!ctx) return;
    const dpr = Math.min(window.devicePixelRatio || 1, 1.5);
    let raf = 0;
    let running = false;
    let lastDraw = 0;
    let mx = 0;
    let my = 0;
    let tx = 0;
    let ty = 0;

    const resize = () => {
      const w = canvas.clientWidth;
      const h = canvas.clientHeight;
      if (!w || !h) return;
      canvas.width = Math.round(w * dpr);
      canvas.height = Math.round(h * dpr);
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    };
    resize();

    const draw = (t: number) => {
      raf = requestAnimationFrame(draw);
      if (!running || t - lastDraw < 33) return; // ~30fps is plenty for aurora
      lastDraw = t;
      const w = canvas.clientWidth;
      const h = canvas.clientHeight;
      if (!w || !h) return;
      mx += (tx - mx) * 0.045;
      my += (ty - my) * 0.045;
      ctx.clearRect(0, 0, w, h);
      ctx.globalCompositeOperation = "lighter";
      const base = Math.max(w, h);
      for (const b of BLOBS) {
        const bx = b.x * w + Math.sin(t * b.sp + b.ph) * b.amp + mx * b.amp * 0.9;
        const by = b.y * h + Math.cos(t * b.sp * 1.3 + b.ph) * b.amp * 0.7 + my * b.amp * 0.6;
        const r = b.r * base;
        const g = ctx.createRadialGradient(bx, by, 0, bx, by, r);
        g.addColorStop(0, `rgba(${b.c},${b.a})`);
        g.addColorStop(1, `rgba(${b.c},0)`);
        ctx.fillStyle = g;
        ctx.beginPath();
        ctx.arc(bx, by, r, 0, Math.PI * 2);
        ctx.fill();
      }
    };
    raf = requestAnimationFrame(draw);

    const io = new IntersectionObserver((es) => {
      running = es.some((e) => e.isIntersecting);
    });
    io.observe(canvas);

    const onMove = (e: PointerEvent) => {
      tx = e.clientX / window.innerWidth - 0.5;
      ty = e.clientY / window.innerHeight - 0.5;
    };
    const onResize = () => resize();
    window.addEventListener("pointermove", onMove, { passive: true });
    window.addEventListener("resize", onResize);

    return () => {
      cancelAnimationFrame(raf);
      io.disconnect();
      window.removeEventListener("pointermove", onMove);
      window.removeEventListener("resize", onResize);
    };
  }, []);

  return <canvas ref={ref} className="aurora-canvas" aria-hidden="true" />;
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
