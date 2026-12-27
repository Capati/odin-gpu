import { defineConfig } from "astro/config";
import react from "@astrojs/react";
import sitemap from "@astrojs/sitemap";
import starlight from "@astrojs/starlight";
import tailwindcss from "@tailwindcss/vite";

const base = process.env.SITE_BASE_PATH || "/";

const apiCategories = [
  { label: "Overview", link: "/docs/api/" },
  { label: "Procedures", link: "/docs/api/procedures/" },
  { label: "Structs", link: "/docs/api/structs/" },
  { label: "Enums", link: "/docs/api/enums/" },
  { label: "Unions", link: "/docs/api/unions/" },
  { label: "Types", link: "/docs/api/types/" },
  { label: "Constants", link: "/docs/api/constants/" },
];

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
  integrations: [
    react(),
    sitemap(),
    starlight({
      title: "odin-gpu",
      description: "Odin GPU API reference",
      disable404Route: true,
      customCss: ["./src/styles/starlight.css"],
      components: {
        Header: "./src/components/StarlightHeader.astro",
        PageFrame: "./src/components/StarlightPageFrame.astro",
        Footer: "./src/components/StarlightFooter.astro",
      },
      sidebar: [
        {
          label: "API Reference",
          items: apiCategories,
        },
        {
          label: "Site",
          items: [
            { label: "Home", link: "/" },
            { label: "Docs", link: "/docs/" },
            { label: "Examples", link: "/examples/" },
          ],
        },
      ],
    }),
  ],
  vite: {
    plugins: [tailwindcss()],
  },
});
