import { defineConfig } from "astro/config";
import react from "@astrojs/react";

// Static output (default). The page ships as plain HTML like before;
// React Bits-style effects join as isolated islands (see ASTRO-PLAN.md).
// Islands hydrate lazily (client:visible) and heavy ones are desktop-gated
// inside the components; mobile always gets the CSS fallback design.
export default defineConfig({
  site: "https://dizzy-by-sirius.netlify.app",
  integrations: [react()],
});
