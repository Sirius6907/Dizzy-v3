# Dizzy Landing — Astro + React Bits Cinematic Scroll Plan

Goal: page ko ek **film** ki tarah scroll karwana — har section ek "shot" hai,
scroll ek camera movement. React Bits (reactbits.dev) ke components ko
**Astro islands** ke roop mein isi static page par lagana hai: page static
hi rahega (fast, free hosting), React sirf wahan hoga jahan effect hai.

## Guardrails (har phase par lagu)

1. **Mobile pe heavy cheez band.** WebGL/canvas effects sirf desktop
   (`pointer:fine`, width ≥ 1024) par; mobile par hamesha CSS fallback
   (jo aaj hai wahi) dikhega.
2. **Reduced motion = sab band.** `prefers-reduced-motion` par koi island
   animate nahi karega — static text/content render hoga.
3. **Offscreen = paused.** Har canvas/loop `IntersectionObserver` se
   tabhi chalega jab dikh raha ho.
4. **Lazy hydration.** Islands `client:visible` (jab scroll mein aaye tab
   load) — pehle paint par zero React JS.
5. **JS budget.** Ek island ≈ 10–50KB. Page ka total extra JS 150KB gz se
   zyada nahi. Har phase ke baad Lighthouse mobile check.
6. **Content kabhi effect ke peeche nahi.** Koi bhi text canvas/WebGL par
   depend nahi karega — SEO aur slow phones dono safe.

## Scroll choreography — 5 Acts

### Act 1 — Hero (opening shot)
- **Aurora / Soft Aurora** (background): hero ke peeche shader aurora,
  desktop-only, maujooda CSS aurora ka replacement. Violet+red palette
  brand se match karega.
- **Shiny Text**: H1 ke italic word ("ridiculously") par light sweep —
  maujooda gradient ka living version.
- **Rotating Text**: lede ki first line ke words cycle honge
  (Films → Series → Music → Manga → Anime → Audiobooks) 3D flip ke saath.
- **Magnet + Click Spark**: download button par (Magnet pehle se vanilla mein
  hai — React version springs ke saath zyada smooth).
- **Blur Text**: H1 lines ka entrance — humare mask reveal ki jagah ya
  saath mein (dono ek saath nahi, ek choose hoga).
- **Scroll Velocity** ticker: maujooda marquee scroll speed se react karega —
  tez scroll = tez ticker. (Pattern/velocity ReactBits mein hai.)

### Act 2 — Showcase (dolly shot, sticky phones)
- **Scroll Float / Blur reveal**: section headings scroll par float/unblur.
- **Tilted Card**: sticky phones cursor ki taraf 3D tilt + glare — camera
  ghoomne jaisa feel. Har step badalne par phone badlega (existing logic).
- **Pixel Transition** (optional): step badalne par phone pixel-dissolve se
  switch — film cut jaisa.

### Act 3 — Party + Player (colour sequences)
- **Border Glow**: room card ke border par cursor-direction glow
  (maujooda hover glow ka interactive version).
- **Electric Border** (waitlist): sirf laal version, sparingly — CTA panel par.
- **Glare Hover**: player phones par glossy streak cursor ke saath.

### Act 4 — Screenshots (gallery walk)
- **Circular Gallery** (desktop): screenshots ek curved 3D ring mein —
  drag/scroll karke ghoomte hain. Mobile par existing rail hi rahegi.
- **Flex Carousel / Chroma Grid** (alternative): grayscale wall jahan
  spotlight color wapas lata hai — mood board jaisa.
- **Bounce Cards**: kabhi hero stack ki jagah? Existing 3-phone stack
  zyada "product" lagta hai — bounce cards sirf tab jab stack bore kare.

### Act 5 — Download Climax → Finale
- **Specular Button**: primary download button — glass edge cursor ki
  roshni pakadta hai.
- **Star Border**: download panel ke border par ek taara ghoomta hua.
- **Count Up**: stats section ke numbers scroll par gin kar aate hain;
  download count bhi.
- **Decrypted Text** (easter egg): footer ke DIZZY wordmark par hover —
  glyphs scramble hokar wapas DIZZY. Sirf hover, desktop.
- **Circular Text**: ek chhota rotating circular badge "free • open source •"
  hero corner mein (desktop).

## Phase-wise rollout

### Phase A — Lightweight, no WebGL (pehle ye)
1. `@astrojs/react` + react + react-dom install, ek test island se pipeline
   verify (Rotating Text in hero lede).
2. Shiny Text (H1 italic word), Count Up (stats), Spotlight Card (feat/news
   cards), Border Glow (room card), Click Spark (CTA buttons).
3. Har island `client:visible`. Lighthouse mobile ≥ 90 maintain.

### Phase B — Medium (desktop-gated, fallback CSS)
4. Aurora/Soft Aurora hero (desktop canvas, mobile CSS aurora fallback).
5. Tilted Card showcase phones + Glare Hover screenshots.
6. Scroll Velocity ticker, Specular Button download CTA, Star Border panel.
7. Circular Text badge (hero corner).

### Phase C — Heavy/optional (sirf desktop, agar Phase A/B ke baad bhi
### page "film jaisa" na lage)
8. Circular Gallery screenshots (desktop), Scroll Expand showcase phone.
9. Hyperspeed divider — kisi ek section transition par, desktop-only,
   offscreen pause ke saath.
10. Particles hero (bahut kam count, deep background layer).

## Explicitly NOT use karenge
- Splash/Blob/Ghost cursor trails — desktop cursor gimmick, mobile par
  bekaar, accessibility par bura.
- Warp Text / Particle Text H1 par — padhne mein mushkil, slow devices
  par atakta hai. H1 hamara hero hai, use safe rakhenge.
- Glitch/Scramble poshaak paragraphs par — sirf easter-egg jagah (footer).
- Ek page par ek se zyada WebGL canvas kabhi nahi.

## Astro notes
- Islands: `import` from `src/components/reactbits/...`, render with
  `client:visible` (neeche wale) / `client:load` (sirf hero).
- Kuch React Bits components ko `motion` (framer-motion) ya `ogl` chahiye —
  dep tabhi add hoga jab woh component Phase mein aayega.
- Build output `dist/` deploy hota hai; deploy script (`deploy_sites.ps1`)
  Astro build karke `dist/` publish karti hai (package.json detect karke).
- Har island ke liye reduced-motion + `pointer:fine` gate andar component
  mein hoga, fallback = plain HTML jo server-render hota hai.
