// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { describe, test, expect, spyOn } from "bun:test";
import { NumberField } from "../../src/ui/carbon.js";
import { ForgotPasswordPage } from "../../src/ui/forgot-password.js";
import { LoginPage } from "../../src/ui/login.js";
import { SignUpPage } from "../../src/ui/signup.js";
import { TeamPage, type TeamPageProps } from "../../src/ui/team.js";
import { passwordTooShort } from "../../src/ui/password-errors.js";

const tag = (html: string, id: string) => html.match(new RegExp(`<[a-z]+[^>]*\\sid="${id}"[^>]*>`))?.[0];
const invalid = (html: string, id: string) => tag(html, id)?.includes('aria-invalid="true"') ?? false;
const limits = { minPasswordLength: 8, maxPasswordLength: 128 };

describe("a refused field says so on the field", () => {
  test("the address, on sign-in, sign-up and reset", () => {
    for (const [id, page] of [
      ["login-email", <LoginPage error="Nope" emailError="Nope" />],
      ["signup-email", <SignUpPage error="Nope" emailError="Nope" {...limits} />],
      ["forgot-email", <ForgotPasswordPage error="Nope" emailError="Nope" />],
    ] as const) {
      const html = page.toString();
      expect(invalid(html, id)).toBe(true);
      expect(html).toContain(`id="${id}-error"`);
    }
    expect(invalid((<LoginPage error="Nope" />).toString(), "login-email")).toBe(false);
  });

  test("a short password marks the password, not its repeat", () => {
    const html = (<SignUpPage error={passwordTooShort(8)} {...limits} />).toString();
    expect(invalid(html, "signup-password")).toBe(true);
    expect(invalid(html, "signup-confirm")).toBe(false);
    expect(tag(html, "signup-password")).not.toContain("value=");
  });

  test("a number field puts its error beside the input", () => {
    const html = (
      <NumberField id="n" label="Seats" helper="Up to 5." error="Choose 1 to 5."
        decrement={{ id: "d", label: "Fewer" }} increment={{ id: "i", label: "More" }} />
    ).toString();
    expect(invalid(html, "n")).toBe(true);
    expect(tag(html, "n")).toContain('aria-describedby="n-error"');
    expect(html).toContain('id="n-error"');
  });
});

function team(over: Partial<TeamPageProps>): string {
  return (
    <TeamPage
      user={{ id: "u", email: "gita@example.com" }}
      notice={null}
      hiddenTeamMembers={0}
      view={{ kind: "owner", seatsUsed: 1, seatsPurchased: 3, hasSubscription: true, members: [], canLeave: false, invites: [{ id: "i1", email: "a@b.co", role: null, expiresAt: new Date(0), bounced: false }] }}
      {...over}
    />
  ).toString();
}

describe("team page", () => {
  test("a refused address marks the invite field", () => {
    const html = team({ notice: "already_invited", inviteAddressRefused: true });
    expect(invalid(html, "invite-email")).toBe(true);
  });

  test("a throttled invite keeps the typed address and marks no field", () => {
    const html = team({ notice: "throttled", inviteEmail: "a@b.co" });
    expect(tag(html, "invite-email")).toContain('value="a@b.co"');
    expect(invalid(html, "invite-email")).toBe(false);
  });

  test("a refused resend marks no field", () => {
    expect(invalid(team({ notice: "undeliverable" }), "invite-email")).toBe(false);
  });

  test("a pending invitation's actions say what they are doing", () => {
    const html = team({});
    for (const label of ["Resending…", "Withdrawing…"]) {
      expect(html).toContain(label);
    }
  });
});

test("a status check that cannot reach the server keeps polling to its end", async () => {
  const replaced: string[] = [];
  const message = { textContent: "" };
  const scope = globalThis as unknown as Record<string, unknown>;
  const saved = { window: scope.window, document: scope.document, fetch: scope.fetch };
  const warn = spyOn(console, "warn").mockImplementation(() => {});
  let calls = 0;
  let clock = 0;
  const now = spyOn(Date, "now").mockImplementation(() => clock);
  try {
    scope.window = { setTimeout: (done: () => void) => { clock += 5000; queueMicrotask(done); return 0; }, location: { search: "?purchase=pending", pathname: "/dashboard" }, history: { replaceState: () => replaced.push("x") } };
    scope.document = { getElementById: (id: string) => {
      if (id === "purchase-status-message") return message;
      return id === "dashboard-data" ? { textContent: JSON.stringify({ email: null, tier: "free", purchaseSuccess: true }) } : null;
    } };
    scope.fetch = async () => { calls += 1; throw new TypeError("offline"); };
    await import("../../src/ui/entries/dashboard.js");
    await new Promise<void>((done) => setTimeout(done, 20));
    expect(calls).toBeGreaterThan(1);
    expect(message.textContent).toContain("Payment received");
  } finally {
    Object.assign(scope, saved);
    now.mockRestore();
    warn.mockRestore();
  }
});
