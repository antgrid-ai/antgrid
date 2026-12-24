// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { describe, test, expect } from "bun:test";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { CheckoutPage, type CheckoutPageProps } from "../../src/ui/checkout.js";
import { PricingPage } from "../../src/ui/pricing.js";
import type { PlanRow } from "../../src/models/plan.js";

const user = { id: "u", email: "gita@example.com" };

function checkout(over: Partial<CheckoutPageProps> = {}): string {
  const total = { amount: 20331, currency: "USD", display: "$203.31" };
  return (
    <CheckoutPage
      user={user}
      plan={{
        id: "pro_yearly",
        label: "Pro",
        recurring: true,
        trial: false,
        workerLimit: 5,
        displayPrice: 4900,
        chargePrice: 4900,
      }}
      detectedCountry="DE"
      gateway="paddle"
      readiness={{ paddle: { pro_yearly: true }, razorpay: {} } as unknown as CheckoutPageProps["readiness"]}
      checkoutAvailable
      isDev={false}
      seats={4}
      maxSeats={5}
      order={{ seats: 4, total, session: { provider: "paddle", seats: 4, total } as never }}
      notice={null}
      {...over}
    />
  ).toString();
}

const tag = (html: string, id: string) => html.match(new RegExp(`<[a-z]+[^>]*\\sid="${id}"[^>]*>`))?.[0];

describe("checkout page", () => {
  test("renders every element its script looks up", () => {
    const script = readFileSync(resolve(import.meta.dir, "../../src/ui/entries/checkout.ts"), "utf8");
    const ids = [...script.matchAll(/(?:getElementById|readJson(?:<\w+>)?)\("([^"]+)"\)/g)].map((m) => m[1]!);
    expect(ids.length).toBeGreaterThan(10);
    // Looked up through a template literal.
    ids.push("checkout-closed-text", "checkout-failed-text", "billing-country-problem");
    const html = checkout();
    expect(ids.filter((id) => !tag(html, id))).toEqual([]);
  });

  test("cannot be paid without an order, or without a gateway", () => {
    expect(tag(checkout(), "btn-pay")).not.toContain("disabled");
    expect(tag(checkout({ order: null }), "btn-pay")).toContain("disabled");
    expect(tag(checkout({ checkoutAvailable: false }), "btn-pay")).toContain("disabled");
  });

  test("arrives open, and steps seats without submitting", () => {
    const html = checkout();
    expect(tag(html, "checkout-modal")).toMatch(/\sopen/);
    for (const id of ["seats-dec", "seats-inc"]) expect(tag(html, id)).toContain('type="button"');
  });
});

test("the waitlist button ships disabled, so no script means no raw form post", () => {
  const plan = { slug: "pro_yearly", label: "Pro", workerLimit: 5, maxSeats: 5 } as PlanRow;
  const html = (<PricingPage user={user} plans={[plan]} />).toString();
  expect(html.match(/<button[^>]*data-waitlist-submit[^>]*>/)?.[0]).toContain("disabled");
});
