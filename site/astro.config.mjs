import { defineConfig } from "astro/config";
import react from "@astrojs/react";
import sitemap from "@astrojs/sitemap";
import tailwindcss from "@tailwindcss/vite";

const base = process.env.SITE_BASE_PATH || "/";

export default defineConfig({
  // Static output for GitHub Pages (no server at runtime).
  output: "static",
  // Keep the existing Pages artifact path (site/out).
  outDir: "out",
  publicDir: "public",
  // Project Pages live under /odin-gpu; CI sets SITE_BASE_PATH=/odin-gpu.
  base,
  trailingSlash: "always",
  site: "https://capati.github.io",
  integrations: [react(), sitemap()],
  vite: {
    plugins: [tailwindcss()],
  },
});
