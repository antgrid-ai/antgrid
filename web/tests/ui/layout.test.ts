// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { describe, test, expect } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { Hono } from "hono";
import { contextStorage } from "hono/context-storage";
import { Layout, type LayoutUser } from "../../src/ui/layout.js";
import { setPublicOrigin } from "../../src/ui/origin.js";
import { setSalesIqWidgetUrl } from "../../src/ui/salesiq.js";
import { carbon } from "../helpers/carbon-palette.js";

/** Renders Layout inside a request, the way a route does, so `currentTheme()`
 *  has a context to read the cookie from. */
async function renderWithCookie(cookie: string | undefined, user?: LayoutUser): Promise<string> {
  const app = new Hono();
  app.use(contextStorage());
  app.get("/", (c) => c.html(Layout({ title: "Test", user, children: "x" }).toString()));
  const res = await app.request("/", { headers: cookie ? { cookie } : {} });
  return res.text();
}

describe("Layout colour scheme", () => {
  const gita = { id: "user-1", email: "gita@example.com" };

  test("renders the stored override onto <html> before any script runs", async () => {
    expect(await renderWithCookie("antgrid-theme=light")).toContain('<html lang="en" data-theme="light">');
    expect(await renderWithCookie("antgrid-theme=dark")).toContain('<html lang="en" data-theme="dark">');
  });

  test("with no cookie the attribute is absent, so the OS decides", async () => {
    expect(await renderWithCookie(undefined)).toContain('<html lang="en">');
    // Rendered outside any request at all (as every other test here does).
    expect(Layout({ title: "Test", children: "x" }).toString()).toContain('<html lang="en">');
  });

  test("an unknown cookie value is ignored rather than rendered", async () => {
    const html = await renderWithCookie("antgrid-theme=blue");
    expect(html).toContain('<html lang="en">');
    expect(html).not.toContain("data-theme=");
  });

  test("an override flips the theme-color metas by media, not by order", async () => {
    const html = await renderWithCookie("antgrid-theme=dark");
    const light = html.indexOf('media="not all" content="#ffffff" data-scheme="light"');
    const dark = html.indexOf('media="all" content="#161616" data-scheme="dark"');
    expect(light).toBeGreaterThan(-1);
    expect(dark).toBeGreaterThan(-1);
    expect(light).toBeLessThan(dark);
  });

  test("the toggle lives in the account menu and nowhere else", async () => {
    const signedIn = await renderWithCookie("antgrid-theme=dark", gita);
    expect(signedIn.match(/data-theme-choice="/g)).toHaveLength(3);
    // The pressed state is rendered from the cookie, so the menu opens already
    // agreeing with the page.
    expect(signedIn).toContain('data-theme-choice="dark" aria-pressed="true"');
    expect(signedIn).toContain('data-theme-choice="system" aria-pressed="false"');
    expect(signedIn).toContain('var COOKIE = "antgrid-theme"');

    const signedOut = await renderWithCookie("antgrid-theme=dark");
    expect(signedOut).not.toContain("data-theme-choice");
    expect(signedOut).not.toContain('var COOKIE = "antgrid-theme"');
  });
});

describe("Layout", () => {
  test("theme-color metas are Carbon's page background", () => {
    // Literals in the markup: the browser paints them before any CSS lands,
    // so they cannot read the token and only this keeps them equal to it.
    const html = Layout({ title: "Test", children: "x" }).toString();
    const light = html.indexOf(
      `<meta name="theme-color" media="(prefers-color-scheme: light)" content="${carbon("light", "background")}" data-scheme="light"`,
    );
    const dark = html.indexOf(
      `<meta name="theme-color" media="(prefers-color-scheme: dark)" content="${carbon("dark", "background")}" data-scheme="dark"`,
    );
    expect(light).toBeGreaterThan(-1);
    expect(dark).toBeGreaterThan(-1);
    // Chrome takes the first meta whose media matches, so light must lead.
    expect(light).toBeLessThan(dark);
  });

  test("renders the wordmark in the header", () => {
    const html = Layout({ title: "Test", children: "x" }).toString();
    // The brand must be surfaced visibly in the header, not only as a
    // <link rel="icon"> in <head> — that's what brands the visible page.
    // Inline, not an <img>: an <img> sized by height alone reserves no width until
    // the file loads, and the nav is the only item in that row that gives up
    // width — so the lockup landing late scrolls Devices out of a phone header.
    expect(html).not.toContain("<img");
    // Byte-identical to the file public/logo/antgrid-wordmark.svg hands out for
    // external brand use — everything past the root tag, so the class the header
    // injects is the only permitted difference. Hand-copying the markup into
    // wordmark.tsx instead of importing it passes every other assertion here.
    const master = readFileSync(
      resolve(import.meta.dir, "../../public/logo/antgrid-wordmark.svg"),
      "utf8"
    );
    expect(html).toContain(master.slice(master.indexOf(">") + 1).trimEnd());
    // The label keeps the lockup readable to screen readers.
    expect(html).toContain('aria-label="Antgrid"');
  });

  test("signed-in users get an /account link so delete is discoverable", () => {
    // The whole delete-account flow is unreachable without this link — it's the
    // only entry point to /account, and its absence undercuts the App Store /
    // Play data-deletion compliance the page exists for.
    const html = Layout({
      title: "Test",
      user: { id: "user-1", email: "gita@example.com" },
      children: "x",
    }).toString();
    expect(html).toContain('href="/account"');
  });

  test("omits the account menu for signed-out visitors", () => {
    const html = Layout({ title: "Test", children: "x" }).toString();
    expect(html).not.toContain('href="/account"');
  });

  test("signed-in users get a /devices nav link", () => {
    const html = Layout({
      title: "Test",
      user: { id: "user-1", email: "gita@example.com" },
      children: "x",
    }).toString();
    expect(html).toContain('href="/devices"');
  });

  test("signed-in users get a /team nav link", () => {
    // Shown to members too, not only owners: it is the only place a member is
    // told whose account their plan and limits come from.
    const html = Layout({
      title: "Test",
      user: { id: "user-1", email: "gita@example.com" },
      children: "x",
    }).toString();
    expect(html).toContain('href="/team"');
  });
});

describe("Layout brand mark", () => {
  const html = () => Layout({ title: "Test", children: "x" }).toString();

  test("inlines the four-agent mark beside the wordmark", () => {
    // Byte-identical to the file /logo/* hands out, same rule as the wordmark.
    const master = readFileSync(
      resolve(import.meta.dir, "../../public/logo/antgrid-mark-full.svg"),
      "utf8"
    );
    expect(html()).toContain(master.slice(master.indexOf(">") + 1).trimEnd());
  });

  test("sets the mark at the size four agents need to separate", () => {
    // 36px is both the kit's lockup proportion against a 28px wordmark and the
    // measured floor for the full tier — the reduction cut exists for chrome
    // that cannot afford this, and a header that quietly shrank back to 28px
    // would put four thin chevrons on top of the target.
    const markup = html();
    const svg = markup.slice(markup.indexOf("<svg"));
    expect(svg.slice(0, svg.indexOf(">"))).toContain('class="ab-mark"');
    const css = readFileSync(resolve(import.meta.dir, "../../src/ui/carbon.scss"), "utf8");
    expect(css).toMatch(/\.ab-mark \{\s*block-size: 2\.25rem;/);
  });

  test("shows the mark at every width", () => {
    // On phones the nav is behind the menu button, so nothing competes for the
    // room the mark takes.
    const markup = html();
    const svg = markup.slice(markup.indexOf("<svg", markup.indexOf('<a href="/"')));
    expect(svg.slice(0, svg.indexOf(">"))).not.toMatch(/class="[^"]*hidden/);
  });

  test("keeps the home link announcing the brand once", () => {
    // Both cuts ship role="img" aria-label="Antgrid" for standalone use, so the
    // decorative one must be hidden or the link reads as "Antgrid Antgrid".
    const markup = html();
    const start = markup.indexOf('<a href="/"');
    const link = markup.slice(start, markup.indexOf("</a>", start));
    const labels = link.split('aria-label="Antgrid"').length - 1;
    const hidden = link.split('aria-hidden="true"').length - 1;
    expect(labels - hidden).toBe(1);
  });
});

describe("Single-column pages", () => {
  test("no text rule centres what the column already places", () => {
    const css = readFileSync(resolve(import.meta.dir, "../../src/ui/carbon.scss"), "utf8");
    for (const name of ["ab-column__title", "ab-column__lead", "ab-column__subtitle", "ab-note"]) {
      const rule = css.match(new RegExp(`\\n  \\.${name} \\{([^}]*)\\}`));
      expect(rule, name).not.toBeNull();
      expect(rule![1], name).not.toContain("center");
    }
    expect(css).toMatch(/\.ab-form > \.ab-action \{\s*align-self: flex-start;/);
  });
});

describe("Layout social card", () => {
  const html = () => Layout({ title: "Test", children: "x" }).toString();

  test("carries an image a scraper can actually fetch", () => {
    // og:image is fetched out of band, with no page to resolve a relative path
    // against, so this one must come out absolute once the origin is known.
    setPublicOrigin("https://accounts.antgrid.ai/");
    try {
      const markup = html();
      expect(markup).toContain(
        'content="https://accounts.antgrid.ai/og/antgrid-card.png"'
      );
      expect(markup).toContain('name="twitter:card" content="summary_large_image"');
      // Declared dimensions let a client reserve the card before the PNG lands.
      expect(markup).toContain('property="og:image:width" content="1200"');
      expect(markup).toContain('property="og:image:height" content="630"');
    } finally {
      setPublicOrigin(undefined);
    }
  });

  test("drops a path the deploy URL happens to carry", () => {
    // BETTER_AUTH_URL is only validated as a URL, so a deploy behind a subpath
    // can legitimately set one. Prefixing that path onto a root-relative asset
    // points the scraper at a 404, and nothing in the page would show it.
    setPublicOrigin("https://accounts.antgrid.ai/auth/");
    try {
      expect(html()).toContain(
        'content="https://accounts.antgrid.ai/og/antgrid-card.png"'
      );
    } finally {
      setPublicOrigin(undefined);
    }
  });

  test("a value that is not a URL degrades instead of throwing", () => {
    // Parsing happens at app boot, one import away from every route — a throw
    // here would be a startup crash, not a bad card.
    setPublicOrigin("not a url");
    try {
      expect(html()).toContain('content="/og/antgrid-card.png"');
    } finally {
      setPublicOrigin(undefined);
    }
  });

  test("degrades to a usable path rather than throwing when unset", () => {
    // Components are rendered in unit tests without an app to push the origin
    // in; a missing social image must never be able to take a page down.
    expect(html()).toContain('content="/og/antgrid-card.png"');
  });

  test("the card the tags point at is actually shipped", () => {
    // flutter_svg-style late failure: the tag is valid markup either way, so
    // nothing catches a card that was never generated.
    expect(
      existsSync(resolve(import.meta.dir, "../../public/og/antgrid-card.png"))
    ).toBe(true);
  });
});

describe("Layout account menu", () => {
  const html = () =>
    Layout({
      title: "Test",
      user: { id: "user-1", email: "gita@example.com" },
      children: "x",
    }).toString();

  test("prints the signed-in address exactly once", () => {
    // The trigger used to repeat the address the menu already shows, so the
    // same string appeared twice within ~40px of itself on desktop.
    const hits = html().split("gita@example.com").length - 1;
    expect(hits).toBe(1);
  });

  test("carries the address on phones, where the trigger is the avatar alone", () => {
    // Regression guard for moving identity into the menu: the address must not
    // be behind a `sm:` breakpoint, or a phone user cannot tell which account
    // they are about to sign out of.
    const markup = html();
    const block = markup.slice(markup.indexOf("Signed in as"));
    expect(block).toContain("gita@example.com");
    expect(block.slice(0, block.indexOf("gita@example.com"))).not.toContain("sm:");
  });

  test("offers the nav from a menu button too, behind the same current-page mark", () => {
    const markup = Layout({
      title: "Test",
      user: { id: "user-1", email: "gita@example.com" },
      section: "devices",
      children: "x",
    }).toString();
    expect(markup).toContain('<summary aria-label="Menu"');
    expect(markup.match(/href="\/devices" aria-current="page"/g)).toHaveLength(2);
    expect(markup.match(/aria-current="page"/g)).toHaveLength(2);
  });

  test("opens as a disclosure rather than a focus-within dropdown", () => {
    // A panel opened by :focus-within cannot be closed by clicking its trigger,
    // which only focuses it again.
    const markup = html();
    expect(markup).toContain("<details");
    expect(markup).toContain("<summary");
    expect(markup).not.toContain("dropdown");
  });

  test("does not ship the menus' dismiss script to signed-out pages", () => {
    expect(Layout({ title: "Test", children: "x" }).toString()).not.toContain(
      "data-shell-menu"
    );
  });
});

describe("Layout support chat", () => {
  test("renders the custom launcher on signed-out pages", () => {
    setSalesIqWidgetUrl("https://salesiq.zohopublic.com/widget");
    try {
      const html = Layout({ title: "Sign in", children: "x" }).toString();
      expect(html).toContain('aria-label="Chat with support"');
      expect(html).toContain('class="support-launcher-button"');
      expect(html).toContain('data-salesiq-user-id=""');
      expect(html).toContain('aria-expanded="false"');
      expect(html).toContain("support-launcher-icon-close");
      expect(html).not.toContain('<script src="https://salesiq.zohopublic.com');
    } finally {
      setSalesIqWidgetUrl(undefined);
    }
  });

  test("falls back to the public support page when SalesIQ is unconfigured", () => {
    setSalesIqWidgetUrl(undefined);
    const html = Layout({
      title: "Test",
      user: { id: "user-1", email: "gita@example.com" },
      children: "x",
    }).toString();
    expect(html).toContain("https://antgrid.ai/support?chat=1&amp;source=account");
    expect(html).not.toContain("data-salesiq-widget-url");
  });

  test("keeps the widget lazy and binds signed-in identity", () => {
    setSalesIqWidgetUrl("https://salesiq.zohopublic.com/widget");
    try {
      const html = Layout({
        title: "Test",
        user: { id: "user-1", email: "gita@example.com" },
        children: "x",
      }).toString();
      expect(html).toContain('data-salesiq-user-id="user-1"');
      expect(html).toContain('data-salesiq-user-email="gita@example.com"');
      expect(html).toContain('aria-label="Chat with support"');
      expect(html).not.toContain('<script src="https://salesiq.zohopublic.com');
      expect(html).toContain('data-salesiq-logout="true"');
      expect(html).toContain("salesiq?.reset");
      expect(html).toContain("salesiq.tracking");
    } finally {
      setSalesIqWidgetUrl(undefined);
    }
  });
});

describe("Layout analytics", () => {
  // Analytics is the rare surface that fails silently in BOTH directions, which
  // is why it is pinned rather than left to review: a tag dropped in a layout
  // refactor stops the numbers with no error anywhere, and a tag that loses its
  // domain gate quietly files every `bun run dev` session and the whole
  // app.staging.antgrid.ai deploy as real traffic — read back later as usage
  // that never happened.
  //
  // The gate is enforced by the tracker, not the server: s.js returns early
  // unless location.hostname is in data-domains. So the attribute IS the
  // mechanism, and asserting it is the whole test — deliberately without loading
  // s.js, since a third-party origin must never be able to fail this suite.
  //
  // Counted, not merely present: a second tag reaching the document — a nested
  // component picking up Analytics, or a partial layout later wrapping this one
  // — loads s.js twice and doubles every pageview, which reads as growth rather
  // than as a bug.
  const expectTag = (html: string) => {
    expect(html.split('src="https://wa.radhaai.com/s.js"')).toHaveLength(2);
    expect(html).toContain('data-website-id="bfb955b0-5839-4106-8856-b17106233619"');
    expect(html).toContain('data-domains="app.antgrid.ai"');
  };

  test("signed-out pages carry the tag", () => {
    // Login, signup, invite and reset all render this shape, and they are the
    // whole top of the funnel — the pages whose numbers answer whether anyone
    // is arriving at all.
    expectTag(Layout({ title: "Test", children: "x" }).toString());
  });

  test("signed-in pages carry the tag", () => {
    expectTag(
      Layout({
        title: "Test",
        user: { id: "user-1", email: "gita@example.com" },
        children: "x",
      }).toString()
    );
  });

  test("loads deferred, below the assets that actually paint", () => {
    // Without `defer` this is a parser-blocking third-party fetch sitting in
    // front of the rest of the document — an outage at the analytics host would
    // become an outage of the sign-in page.
    const markup = Layout({ title: "Test", children: "x" }).toString();
    const at = markup.indexOf("wa.radhaai.com");
    const tag = markup.slice(markup.lastIndexOf("<script", at), markup.indexOf(">", at));
    expect(tag).toContain("defer");
  });
});
