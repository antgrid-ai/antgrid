// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { tryGetContext } from "hono/context-storage";
import type { Child } from "hono/jsx";
import { asset } from "./asset.js";
import { ButtonLink, Icon } from "./carbon.js";
import { Wordmark } from "./wordmark.js";
import { Mark } from "./mark.js";
import { absoluteUrl } from "./origin.js";
import { SALESIQ_CONTROLLER_SCRIPT, salesIqSupportLauncher } from "./salesiq.js";
import { Analytics } from "./analytics.js";
import { pricingHidden } from "./pricing-visibility.js";
import {
  THEME_CHOICES,
  THEME_TOGGLE_SCRIPT,
  currentTheme,
  themeColorMedia,
  type Theme,
} from "./theme.js";

/** Which nav entry the current page IS, so it can be marked. Pages without an
 *  entry of their own (account, sign-in, checkout) pass nothing. */
export type NavSection = "dashboard" | "devices" | "team" | "pricing";

export type LayoutUser = {
  id: string;
  email?: string | null;
};

export type LayoutProps = {
  title: string;
  user?: LayoutUser | null;
  section?: NavSection;
  analytics?: boolean;
  /** `page` and `wide` frame everything built from carbon.tsx, `wide` where
   *  tables have many columns; `standard` serves pages not yet rebuilt and the
   *  single-column ones. */
  contentWidth?: keyof typeof MAIN_CLASS;
  children: Child;
};

/** One line for the whole service — see the og: block in <head>. */
const OG_DESCRIPTION =
  "Account, devices and billing for Antgrid, the command centre for your coding agents.";

const NAV: { section: NavSection; href: string; label: string }[] = [
  { section: "dashboard", href: "/dashboard", label: "Dashboard" },
  { section: "devices", href: "/devices", label: "Devices" },
  // Shown to everyone: /team is a real page for a member too — it is where they
  // find out whose account they bill against.
  { section: "team", href: "/team", label: "Team" },
  { section: "pricing", href: "/pricing", label: "Pricing" },
];

const MAIN_CLASS = {
  page: "ab-page",
  standard: "max-w-5xl p-6 mx-auto",
  wide: "ab-page ab-page--wide",
} as const;

export function Layout({ title, user, section, children, analytics = true, contentWidth = "standard" }: LayoutProps) {
  // Rendered into the markup rather than applied by a script: the first frame
  // is then already the reader's scheme, with nothing to flash. Absent when
  // there is no override, and hono/jsx omits an undefined attribute, so the
  // page follows the OS through `color-scheme: light dark`.
  const theme = currentTheme();
  const path = tryGetContext()?.req.path ?? "";
  if (/^\/(?:login|signup|oauth|api\/auth|reset-password|forgot-password|invite)/.test(path)) analytics = false;
  return (
    <html lang="en" data-theme={theme}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        {/* The two halves of --color-page in styles.css; tests/ui/layout.test.ts
            holds them together. The browser paints this around and behind the
            document before any CSS lands, so a value that is not the page's
            own is a visible band on mobile. Light FIRST: Chrome takes the first
            meta whose `media` matches. */}
        <meta name="theme-color" media={themeColorMedia("light", theme)} content="#ffffff" data-scheme="light" />
        <meta name="theme-color" media={themeColorMedia("dark", theme)} content="#161616" data-scheme="dark" />
        <title>{title} · Antgrid</title>
        <link rel="icon" href="/logo/favicon.ico" sizes="any" />
        <link rel="icon" type="image/svg+xml" href="/logo/antgrid-favicon.svg" />
        <link rel="apple-touch-icon" href="/logo/apple-touch-icon-180.png" />
        {/* Link previews. Every page here is behind a session or a sign-in
            door, so a scraper only ever sees the shell — there is nothing
            page-specific worth describing, and one card for the service is
            honest rather than lazy. The image must be absolute: a scraper
            fetches it with no page to resolve a relative path against. */}
        <meta property="og:type" content="website" />
        <meta property="og:site_name" content="Antgrid" />
        <meta property="og:title" content={`${title} · Antgrid`} />
        <meta property="og:description" content={OG_DESCRIPTION} />
        <meta property="og:image" content={absoluteUrl("/og/antgrid-card.png")} />
        <meta property="og:image:width" content="1200" />
        <meta property="og:image:height" content="630" />
        <meta name="twitter:card" content="summary_large_image" />
        <meta name="twitter:title" content={`${title} · Antgrid`} />
        <meta name="twitter:description" content={OG_DESCRIPTION} />
        <meta name="twitter:image" content={absoluteUrl("/og/antgrid-card.png")} />
        {/* Without a preload the face is not even requested until the
            render-blocking CSS has parsed: HTML, then CSS, then woff2, three
            serial round trips. Mono is deliberately not preloaded: it carries
            values further down the page. */}
        <link rel="preload" as="font" type="font/woff2" href={asset("fontSans")} crossorigin="anonymous" />
        {/* In this order: the Carbon sheet declares the cascade layers both use. */}
        <link href={asset("carbon")} rel="stylesheet" />
        <link href={asset("styles")} rel="stylesheet" />
        <script src={asset("htmx")} defer></script>
      </head>
      <body class="min-h-screen bg-page font-sans text-ink">
        <a href="#main-content" class="ab-skip-link">
          Skip to main content
        </a>
        <header class="cds--header ab-header">
          {user && <NavMenu section={section} />}
          <a href="/" class="ab-header__home">
            <Mark />
            <Wordmark />
          </a>
          {user && (
            <nav class="ab-header__nav" aria-label="Main">
              <ul class="cds--header__menu-bar">
                {navItems().map((item) => (
                  <li key={item.section}>
                    <a
                      href={item.href}
                      aria-current={item.section === section ? "page" : undefined}
                      class="cds--header__menu-item"
                    >
                      {item.label}
                    </a>
                  </li>
                ))}
              </ul>
            </nav>
          )}
          <div class="ab-header__spacer" />
          {user ? (
            <AccountMenu user={user} theme={theme} />
          ) : user === null ? (
            // `null` = a product page being read signed out, where this is the
            // way in. `undefined` = an auth page, which IS the way in: there it
            // would compete with the form's own primary action.
            <ButtonLink href="/login" kind="ghost">
              Sign in
            </ButtonLink>
          ) : null}
        </header>
        <main id="main-content" tabindex={-1} class={MAIN_CLASS[contentWidth]}>{children}</main>
        {salesIqSupportLauncher(user ?? undefined)}
        <script dangerouslySetInnerHTML={{ __html: SALESIQ_CONTROLLER_SCRIPT }} />
        {user && (
          <>
            <script dangerouslySetInnerHTML={{ __html: MENU_DISMISS_SCRIPT }} />
            <script dangerouslySetInnerHTML={{ __html: THEME_TOGGLE_SCRIPT }} />
          </>
        )}
        {analytics && <Analytics />}
      </body>
    </html>
  );
}

function navItems() {
  return NAV.filter((item) => item.section !== "pricing" || !pricingHidden());
}

/** The same entries behind a menu button, for widths the header bar cannot fit
 *  them in. carbon.scss shows exactly one of the two. */
function NavMenu({ section }: { section?: NavSection }) {
  return (
    <details class="ab-menu ab-nav-menu" data-shell-menu>
      <summary aria-label="Menu" data-tooltip="Menu">
        <Icon name="menu" />
      </summary>
      <nav class="ab-nav-menu__panel" aria-label="Main">
        {navItems().map((item) => (
          <a
            key={item.section}
            href={item.href}
            aria-current={item.section === section ? "page" : undefined}
            class="ab-menu__item"
          >
            {item.label}
          </a>
        ))}
      </nav>
    </details>
  );
}

/** A native `<details>`: it announces its own expanded state, with no
 *  `aria-expanded` to maintain in script. */
function AccountMenu({ user, theme }: { user: LayoutUser; theme: Theme | undefined }) {
  return (
    <details class="ab-menu ab-account-menu" data-shell-menu>
      <summary aria-label="Account menu" data-tooltip="Account menu">
        <Icon name="user" />
      </summary>
      <div class="ab-account-menu__panel">
        <div class="ab-account-menu__group">
          <div class="ab-account-menu__label">Signed in as</div>
          <div class="ab-account-menu__email">{user.email}</div>
        </div>
        {/* The colour-scheme override, and the only place in this service it
            lives: the page follows the OS by itself, and a signed-out reader
            set theirs on the marketing site, whose cookie this reads. The
            pressed state is rendered from that cookie, so the menu opens
            already agreeing with the page. */}
        <div class="ab-account-menu__group">
          <div class="ab-account-menu__label">Colour scheme</div>
          <div role="group" aria-label="Colour scheme" data-theme-toggle class="ab-theme-switch">
            {THEME_CHOICES.map(([choice, label]) => (
              <button
                type="button"
                data-theme-choice={choice}
                aria-pressed={choice === (theme ?? "system") ? "true" : "false"}
              >
                {label}
              </button>
            ))}
          </div>
        </div>
        <div class="ab-account-menu__item-group">
          <a href="/account" class="ab-menu__item">
            Account
          </a>
          <form method="post" action="/logout" data-salesiq-logout="true">
            <button type="submit" class="ab-menu__item">
              Sign out
            </button>
          </form>
        </div>
      </div>
    </details>
  );
}

/**
 * A `<details>` closes on its own summary but not on a click elsewhere or on
 * Escape, which is what makes the difference between a disclosure and a menu.
 * A tap on the scrim lands on the `<details>` itself, so that counts as
 * elsewhere. Focus leaving counts too: the phone panel covers the page, so a
 * keyboard reader would otherwise be tabbing through controls hidden behind it.
 * Rendered only for signed-in pages, where the menus exist.
 */
const MENU_DISMISS_SCRIPT = `
document.addEventListener("click", function (e) {
  document.querySelectorAll("details[data-shell-menu][open]").forEach(function (d) {
    if (e.target === d || !d.contains(e.target)) d.open = false;
  });
});
document.addEventListener("focusin", function (e) {
  document.querySelectorAll("details[data-shell-menu][open]").forEach(function (d) {
    if (!d.contains(e.target)) d.open = false;
  });
});
document.addEventListener("keydown", function (e) {
  if (e.key !== "Escape") return;
  document.querySelectorAll("details[data-shell-menu][open]").forEach(function (d) {
    d.open = false;
    var s = d.querySelector("summary");
    if (s) s.focus();
  });
});
`;
