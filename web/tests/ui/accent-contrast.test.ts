// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { describe, test, expect } from "bun:test";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { SITE_REPO, siteFile } from "../helpers/site-checkout.js";

// Parsed out of the shipped stylesheets rather than restated here: a test
// carrying its own copy of the palette passes while the real colours drift.
//
// The marketing site's sheet is held to the same floors from here, read out of
// an antgrid-site checkout; without one only web's is held. The two palettes are
// separate on purpose: the site is the brand's, this service is the app's Carbon.
const css = {
  web: readFileSync(resolve(import.meta.dir, "../../src/ui/styles.css"), "utf8"),
  site: SITE_REPO ? siteFile("src/styles/global.css") : "",
};
type Sheet = keyof typeof css;
const SHEETS: Sheet[] = SITE_REPO ? ["web", "site"] : ["web"];

const SCHEMES = ["light", "dark"] as const;
type Scheme = (typeof SCHEMES)[number];

const HEX = "#[0-9a-fA-F]{6}";

/** A token is either a `light-dark(#hex, #hex)` pair or one hex for both. */
function token(sheet: Sheet, name: string): Record<Scheme, string> {
  const m = css[sheet].match(
    new RegExp(
      `--color-${name}:\\s*(?:light-dark\\(\\s*(${HEX})\\s*,\\s*(${HEX})\\s*\\)|(${HEX}))\\s*;`,
    ),
  );
  if (!m) {
    throw new Error(
      `${sheet}: --color-${name} is missing, or not a hex / light-dark(hex, hex) pair`,
    );
  }
  return m[3] ? { light: m[3], dark: m[3] } : { light: m[1], dark: m[2] };
}

/** WCAG 2.x relative luminance of a #rrggbb literal. */
function luminance(hex: string): number {
  const lin = [1, 3, 5]
    .map((i) => parseInt(hex.slice(i, i + 2), 16) / 255)
    .map((c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4));
  return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2];
}

function contrast(a: string, b: string): number {
  const la = luminance(a) + 0.05;
  const lb = luminance(b) + 0.05;
  return la > lb ? la / lb : lb / la;
}

/** Contrast of two tokens in one scheme. */
function ratio(sheet: Sheet, scheme: Scheme, a: string, b: string): number {
  return contrast(token(sheet, a)[scheme], token(sheet, b)[scheme]);
}

describe("Signal accent ramp", () => {
  for (const sheet of SHEETS) {
    for (const scheme of SCHEMES) {
      const t = `${sheet}/${scheme}`;

      // `signal` carries text (links, counts), so it owes the 4.5:1 body floor
      // on every surface it can land on, not the 3:1 non-text one. On web that
      // excludes chrome, which is a hover fill: Carbon's link blue is under
      // 4.5:1 there, and Carbon darkens a link that is hovered.
      const accentSurfaces = sheet === "web" ? ["page", "panel"] : ["page", "panel", "chrome"];
      for (const surface of accentSurfaces) {
        test(`${t}: signal reads as text on ${surface}`, () => {
          expect(ratio(sheet, scheme, "signal", surface)).toBeGreaterThanOrEqual(4.5);
        });
      }

      // The label on a button fill is `signalink`. The site also uses the
      // lighter `signal` as its hover fill; web's hover darkens the fill.
      test(`${t}: signalink reads on the button fill`, () => {
        for (const fill of sheet === "web" ? ["signalbtn"] : ["signalbtn", "signal"]) {
          expect(ratio(sheet, scheme, "signalink", fill)).toBeGreaterThanOrEqual(4.5);
        }
      });

      // signal2 is the focus-ring colour on page, and the text daisyUI puts on
      // `secondary` (= signaldeep) — so it owes the non-text floor on one
      // surface and the text floor on the other. signal itself also lands on
      // the deep tint (badges, the pricing "current" chip).
      test(`${t}: signal2 clears the focus-ring and on-deep floors`, () => {
        expect(ratio(sheet, scheme, "signal2", "page")).toBeGreaterThanOrEqual(3);
        expect(ratio(sheet, scheme, "signal2", "signaldeep")).toBeGreaterThanOrEqual(4.5);
        expect(ratio(sheet, scheme, "signal", "signaldeep")).toBeGreaterThanOrEqual(4.5);
      });

      // Every tier below `muted` carries words somewhere -- footnotes, kickers,
      // ordinals, timestamps -- at 11-13px, so each owes the AA body floor on
      // the DARKEST surface it can land on, not merely on page. `faint` used to
      // be held to 3:1 here, which is the non-text floor, and that is exactly
      // how a full sentence on /pricing ended up at 3.22:1.
      const quietest = sheet === "web" ? ["page", "panel", "chrome", "group"]
                                       : ["page", "panel", "chrome", "group", "well"];
      for (const tier of ["muted", "muted2", "faint"]) {
        test(`${t}: ${tier} reads as text on every surface it lands on`, () => {
          for (const surface of quietest) {
            expect(ratio(sheet, scheme, tier, surface)).toBeGreaterThanOrEqual(4.5);
          }
        });
      }

      // The ramp still has to be ordered. The site's five tiers are all
      // distinct; web's are Carbon's three, so there a neighbour may repeat but
      // must never come out louder than the tier above it.
      test(`${t}: the text ramp is ordered`, () => {
        const steps = ["ink", "ink2", "muted", "muted2", "faint"]
          .map((n) => ratio(sheet, scheme, n, "page"));
        for (let i = 1; i < steps.length; i++) {
          if (sheet === "web") expect(steps[i - 1]).toBeGreaterThanOrEqual(steps[i]);
          else expect(steps[i - 1]).toBeGreaterThan(steps[i]);
        }
      });

      // Semantic hues are used as TEXT on page (a green "connected", an amber
      // timestamp, a red error line), so they owe the body floor.
      const semantic = sheet === "web" ? ["ok", "amber", "danger"] : ["ok", "amber"];
      for (const hue of semantic) {
        test(`${t}: ${hue} reads as text on page`, () => {
          expect(ratio(sheet, scheme, hue, "page")).toBeGreaterThanOrEqual(4.5);
        });
      }
    }

  }

  // In the dark half white is 4.16:1 on the brand orange, under AA — which is
  // why the site's dark signalink is page ink rather than white.
  test.skipIf(!SITE_REPO)("site/dark: white would fail on signalbtn", () => {
    expect(contrast("#ffffff", token("site", "signalbtn").dark)).toBeLessThan(4.5);
  });

  // The Readout marks sit on chrome, the tightest site surface.
  for (const scheme of SCHEMES) {
    test.skipIf(!SITE_REPO)(`site/${scheme}: ok reads as text on chrome`, () => {
      expect(ratio("site", scheme, "ok", "chrome")).toBeGreaterThanOrEqual(4.5);
    });

    // The two status hues that carry words inside an app window get a text
    // tier on the window's surface; the dot/chip hues themselves are the
    // app's and are not held to it.
    test.skipIf(!SITE_REPO)(`site/${scheme}: status ink tiers read on ab-surface`, () => {
      for (const ink of ["ab-attn-ink", "ab-run-ink"]) {
        expect(ratio("site", scheme, ink, "ab-surface")).toBeGreaterThanOrEqual(4.5);
      }
    });

    // The mock window's own quiet tiers. These are the entries LIFTED off the
    // app palette in antgrid-site's tests/unit/ab-ramp.test.ts; that file proves
    // they no longer match the app, and this one says what they were lifted TO.
    test.skipIf(!SITE_REPO)(`site/${scheme}: the mock's quiet tiers read on its surfaces`, () => {
      for (const tier of ["ab-mute", "ab-dim", "ab-err"]) {
        for (const surface of ["ab-surface", "ab-deep", "ab-deepest"]) {
          expect(ratio("site", scheme, tier, surface)).toBeGreaterThanOrEqual(4.5);
        }
      }
    });

    test.skipIf(!SITE_REPO)(`site/${scheme}: the mock's text ramp is strictly ordered`, () => {
      const steps = ["ab-text", "ab-text2", "ab-mute", "ab-dim"]
        .map((n) => ratio("site", scheme, n, "ab-deep"));
      for (let i = 1; i < steps.length; i++) {
        expect(steps[i - 1]).toBeGreaterThan(steps[i]);
      }
    });

    // Every daisyUI `*-content` colour but primary's points at statusink, so it
    // has to read on each of those fills.
    test(`web/${scheme}: statusink reads on every other daisyUI fill`, () => {
      for (const fill of ["signal", "ok", "amber", "danger"]) {
        expect(ratio("web", scheme, "statusink", fill)).toBeGreaterThanOrEqual(4.5);
      }
    });
  }

  test("daisyUI puts signalink on the primary fill, not its default white", () => {
    expect(css.web).toContain("--color-primary: var(--color-signalbtn)");
    expect(css.web).toContain("--color-primary-content: var(--color-signalink)");
  });

  // The override block used to be keyed on `[data-theme="dark"]`, which is
  // only present when a reader pinned a scheme: under the system default it
  // never matched and daisyUI's own indigo showed through. Anchored to the
  // line start so the `html[data-theme="dark"]` scheme pin stays allowed.
  test("the daisyUI override is not keyed on the override attribute", () => {
    expect(css.web).not.toMatch(/^\[data-theme="dark"\]\s*\{/m);
  });
});
