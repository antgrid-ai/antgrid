// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { defineConfig, type Plugin } from "vite";
import { readFileSync, realpathSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { brotliCompressSync, gzipSync } from "node:zlib";

// Bun links packages into node_modules out of a store, and Sass resolves
// `@carbon/styles`' own imports of its sibling packages against the link rather
// than the store directory they actually sit in.
const carbonSiblings = dirname(
  dirname(realpathSync(resolve(import.meta.dirname, "node_modules/@carbon/styles")))
);

/** Writes the .br and .gz copies app.ts serves `/build/*` from. */
const precompress: Plugin = {
  name: "precompress",
  writeBundle({ dir }, bundle) {
    for (const name of Object.keys(bundle)) {
      if (!/\.(css|js)$/.test(name)) continue;
      const file = resolve(dir!, name);
      const bytes = readFileSync(file);
      writeFileSync(`${file}.br`, brotliCompressSync(bytes));
      writeFileSync(`${file}.gz`, gzipSync(bytes));
    }
  },
};

// Assets only — Hono SSR runs under Bun and serves the build output.
// `outDir` is `public/build/` (not `public/`) because Vite refuses to
// build when `outDir` overlaps `publicDir`; `publicDir: false` disables
// the copy-through behavior we don't need.
export default defineConfig({
  publicDir: false,
  plugins: [precompress],
  // Only affects URLs Vite writes INTO the bundles — the `url()` a stylesheet
  // uses to reach a font it pulled in. Those resolve against the site root, not
  // the stylesheet, so without this a font emitted to `public/build/` is asked
  // for at `/`. `asset()` builds its own hrefs off the manifest and is unaffected.
  base: "/build/",
  css: { preprocessorOptions: { scss: { loadPaths: [carbonSiblings] } } },
  build: {
    outDir: "public/build",
    emptyOutDir: true,
    manifest: true,
    rollupOptions: {
      input: {
        carbon: resolve(import.meta.dirname, "src/ui/carbon.scss"),
        styles: resolve(import.meta.dirname, "src/ui/styles.css"),
        htmx: resolve(import.meta.dirname, "src/ui/entries/htmx.ts"),
        checkout: resolve(import.meta.dirname, "src/ui/entries/checkout.ts"),
        dashboard: resolve(import.meta.dirname, "src/ui/entries/dashboard.ts"),
        devices: resolve(import.meta.dirname, "src/ui/entries/devices.ts"),
        team: resolve(import.meta.dirname, "src/ui/entries/team.ts"),
        waitlist: resolve(import.meta.dirname, "src/ui/entries/waitlist.ts"),
      },
      output: {
        entryFileNames: "[name].[hash].js",
        chunkFileNames: "[name].[hash].js",
        assetFileNames: "[name].[hash][extname]",
      },
    },
  },
});
