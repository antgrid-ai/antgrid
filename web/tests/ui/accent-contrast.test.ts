// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { describe, test, expect } from "bun:test";
import { realpathSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { compileString } from "sass";
import { SITE_REPO, siteFile } from "../helpers/site-checkout.js";

// Parsed out of the shipped stylesheets rather than restated here: a test
// carrying its own copy of the palette passes while the real colours drift.
//
// The marketing site's sheet is held to the same floors from here, read out of
// an antgrid-site checkout; without one only web's is held. The two palettes are
// separate on purpose: the site is the brand's, this service is the app's Carbon.
const siteCss = SITE_REPO ? siteFile("src/styles/global.css") : "";

/** Carbon's two themes, compiled the way _carbon-components.scss emits them. */
const styles = resolve(import.meta.dir, "../../node_modules/@carbon/styles");
const carbonCss = compileString(
  `@use '@carbon/styles/scss/theme'; @use '@carbon/styles/scss/themes';
   @use '@carbon/styles/scss/components/button/tokens' as button;
   @include theme.add-component-tokens(button.$button-tokens);
   light { @include theme.theme(themes.$white); } dark { @include theme.theme(themes.$g100); }`,
  { loadPaths: [resolve(styles, "../.."), dirname(dirname(realpathSync(styles)))] },
).css;

const SCHEMES = ["light", "dark"] as const;
type Scheme = (typeof SCHEMES)[number];

const HEX = "#[0-9a-fA-F]{6}";

/** A site token is either a `light-dark(#hex, #hex)` pair or one hex for both. */
function token(name: string): Record<Scheme, string> {
  const m = siteCss.match(
    new RegExp(
      `--color-${name}:\\s*(?:light-dark\\(\\s*(${HEX})\\s*,\\s*(${HEX})\\s*\\)|(${HEX}))\\s*;`,
    ),
  );
  if (!m) {
    throw new Error(`site: --color-${name} is missing, or not a hex / light-dark(hex, hex) pair`);
  }
  return m[3] ? { light: m[3], dark: m[3] } : { light: m[1], dark: m[2] };
}

function carbon(scheme: Scheme, name: string): string {
  const block = carbonCss.slice(carbonCss.indexOf(`${scheme} {`));
  const m = block.slice(0, block.indexOf("}")).match(new RegExp(`--cds-${name}:\\s*(${HEX})\\s*;`));
  if (!m) throw new Error(`carbon: --cds-${name} is missing, or not a hex`);
  return m[1];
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

/** Contrast of two of the site's tokens in one scheme. */
function ratio(scheme: Scheme, a: string, b: string): number {
  return contrast(token(a)[scheme], token(b)[scheme]);
}

// The pairings carbon.scss makes itself. Carbon answers for the ones inside its
// own components.
describe("Carbon palette", () => {
  for (const scheme of SCHEMES) {
    const on = (a: string, b: string) => contrast(carbon(scheme, a), carbon(scheme, b));

    test(`${scheme}: every text tier reads on the page, a tile and a field`, () => {
      for (const text of ["text-primary", "text-secondary", "text-helper", "text-error", "link-primary"]) {
        for (const surface of ["background", "layer-01"]) {
          expect({ text, surface, ok: on(text, surface) >= 4.5 }).toEqual({ text, surface, ok: true });
        }
      }
    });

    test(`${scheme}: text a hover fill lands behind still reads`, () => {
      for (const text of ["text-primary", "text-secondary"]) {
        expect(on(text, "layer-hover-01")).toBeGreaterThanOrEqual(4.5);
      }
    });

    test(`${scheme}: the primary button's label reads, and the focus ring shows`, () => {
      expect(on("text-on-color", "button-primary")).toBeGreaterThanOrEqual(4.5);
      expect(on("focus", "background")).toBeGreaterThanOrEqual(3);
      expect(on("focus", "layer-01")).toBeGreaterThanOrEqual(3);
    });
  }
});

describe.skipIf(!SITE_REPO)("site: Signal accent ramp", () => {
  for (const scheme of SCHEMES) {
    // `signal` carries text (links, counts), so it owes the 4.5:1 body floor
    // on every surface it can land on, not the 3:1 non-text one.
    for (const surface of ["page", "panel", "chrome"]) {
      test(`${scheme}: signal reads as text on ${surface}`, () => {
        expect(ratio(scheme, "signal", surface)).toBeGreaterThanOrEqual(4.5);
      });
    }

    // The label on a button fill is `signalink`, and the lighter `signal` is
    // the hover fill.
    test(`${scheme}: signalink reads on the button fill`, () => {
      for (const fill of ["signalbtn", "signal"]) {
        expect(ratio(scheme, "signalink", fill)).toBeGreaterThanOrEqual(4.5);
      }
    });

    // signal2 is the focus-ring colour on page and text on the deep tint, so it
    // owes the non-text floor on one surface and the text floor on the other.
    test(`${scheme}: signal2 clears the focus-ring and on-deep floors`, () => {
      expect(ratio(scheme, "signal2", "page")).toBeGreaterThanOrEqual(3);
      expect(ratio(scheme, "signal2", "signaldeep")).toBeGreaterThanOrEqual(4.5);
      expect(ratio(scheme, "signal", "signaldeep")).toBeGreaterThanOrEqual(4.5);
    });

    // Every tier below `muted` carries words somewhere -- footnotes, kickers,
    // ordinals, timestamps -- at 11-13px, so each owes the AA body floor on
    // the DARKEST surface it can land on, not merely on page.
    for (const tier of ["muted", "muted2", "faint"]) {
      test(`${scheme}: ${tier} reads as text on every surface it lands on`, () => {
        for (const surface of ["page", "panel", "chrome", "group", "well"]) {
          expect(ratio(scheme, tier, surface)).toBeGreaterThanOrEqual(4.5);
        }
      });
    }

    test(`${scheme}: the text ramp is strictly ordered`, () => {
      const steps = ["ink", "ink2", "muted", "muted2", "faint"].map((n) => ratio(scheme, n, "page"));
      for (let i = 1; i < steps.length; i++) {
        expect(steps[i - 1]).toBeGreaterThan(steps[i]);
      }
    });

    // Semantic hues are used as TEXT on page, so they owe the body floor.
    for (const hue of ["ok", "amber"]) {
      test(`${scheme}: ${hue} reads as text on page`, () => {
        expect(ratio(scheme, hue, "page")).toBeGreaterThanOrEqual(4.5);
      });
    }
  }

  // In the dark half white is 4.16:1 on the brand orange, under AA — which is
  // why the site's dark signalink is page ink rather than white.
  test("dark: white would fail on signalbtn", () => {
    expect(contrast("#ffffff", token("signalbtn").dark)).toBeLessThan(4.5);
  });

  // The Readout marks sit on chrome, the tightest site surface.
  for (const scheme of SCHEMES) {
    test(`${scheme}: ok reads as text on chrome`, () => {
      expect(ratio(scheme, "ok", "chrome")).toBeGreaterThanOrEqual(4.5);
    });

    // The two status hues that carry words inside an app window get a text
    // tier on the window's surface; the dot/chip hues themselves are the
    // app's and are not held to it.
    test(`${scheme}: status ink tiers read on ab-surface`, () => {
      for (const ink of ["ab-attn-ink", "ab-run-ink"]) {
        expect(ratio(scheme, ink, "ab-surface")).toBeGreaterThanOrEqual(4.5);
      }
    });

    // The mock window's own quiet tiers. These are the entries LIFTED off the
    // app palette in antgrid-site's tests/unit/ab-ramp.test.ts; that file proves
    // they no longer match the app, and this one says what they were lifted TO.
    test(`${scheme}: the mock's quiet tiers read on its surfaces`, () => {
      for (const tier of ["ab-mute", "ab-dim", "ab-err"]) {
        for (const surface of ["ab-surface", "ab-deep", "ab-deepest"]) {
          expect(ratio(scheme, tier, surface)).toBeGreaterThanOrEqual(4.5);
        }
      }
    });

    test(`${scheme}: the mock's text ramp is strictly ordered`, () => {
      const steps = ["ab-text", "ab-text2", "ab-mute", "ab-dim"]
        .map((n) => ratio(scheme, n, "ab-deep"));
      for (let i = 1; i < steps.length; i++) {
        expect(steps[i - 1]).toBeGreaterThan(steps[i]);
      }
    });
  }
});
