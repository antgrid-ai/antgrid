// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { describe, test, expect, beforeAll, afterAll, beforeEach } from "bun:test";
import { startTestPg, type PgHandle } from "../helpers/pg.js";
import { buildTestApp } from "../helpers/app.js";
import {
  createTestUser,
  createTestSession,
  createTestSubscription,
} from "../helpers/fixtures.js";
import { testBillingEnv } from "../helpers/billing-env.js";
import { provisionProductAccountForUser } from "../../src/models/subscription.js";

let pg: PgHandle;
beforeAll(async () => {
  pg = await startTestPg();
});
afterAll(async () => {
  await pg.stop();
});
beforeEach(async () => {
  await pg.truncate();
});

async function signedIn(email: string) {
  const user = await createTestUser(pg.db, email);
  await provisionProductAccountForUser(pg.db, user.id);
  return (await createTestSession(pg.db, user.id)).cookie;
}

describe("pricing paused", () => {
  test("no checkout can start, even with the gateways configured", async () => {
    const { app } = buildTestApp(pg.db, pg.url, {
      envOverrides: { ...testBillingEnv(), PRICING_PAUSED: true },
    });
    const cookie = await signedIn("checkout@example.com");
    const res = await app.request("/billing/checkout-session", {
      method: "POST",
      headers: { cookie, "content-type": "application/json" },
      body: JSON.stringify({ planId: "pro_yearly", country: "DE" }),
    });
    expect(res.status).toBe(409);
    expect(((await res.json()) as { error: string }).error).toBe("PRICING_PAUSED");
  });

  test("the built app sends a signed-in reader off every purchase page", async () => {
    const { app } = buildTestApp(pg.db, pg.url, { envOverrides: { PRICING_PAUSED: true } });
    const cookie = await signedIn("pages@example.com");
    for (const path of ["/pricing", "/upgrade", "/checkout?planId=pro_yearly"]) {
      const res = await app.request(path, { headers: { cookie } });
      expect(res.status).toBe(302);
      expect(res.headers.get("location")).toBe("/dashboard");
    }
  });

  test("the checkout form post renders no price and starts nothing", async () => {
    const { app } = buildTestApp(pg.db, pg.url, {
      envOverrides: { ...testBillingEnv(), PRICING_PAUSED: true },
    });
    const user = await createTestUser(pg.db, "seats@example.com");
    await provisionProductAccountForUser(pg.db, user.id);
    const { cookie } = await createTestSession(pg.db, user.id);
    const res = await app.request("/ui/checkout/seats?planId=pro_yearly", {
      method: "POST",
      headers: { cookie, "content-type": "application/x-www-form-urlencoded" },
      body: "seats=2&country=DE",
    });
    expect(res.status).toBe(302);
    expect(res.headers.get("location")).toBe("/dashboard");
    // A started checkout's first durable write locks the account's gateway.
    const account = await pg.db.productAccount.findFirstOrThrow({ where: { userId: user.id } });
    expect(account.billingProvider).toBeNull();
  });
  test("an existing subscriber cannot buy seats but can still drop them", async () => {
    const { app } = buildTestApp(pg.db, pg.url, {
      envOverrides: { ...testBillingEnv(), PRICING_PAUSED: true },
    });
    const user = await createTestUser(pg.db, "owner@example.com");
    const { cookie } = await createTestSession(pg.db, user.id);
    await createTestSubscription(pg.db, user.id, { tier: "pro", seats: 2 });
    const resize = (seats: number) =>
      app.request("/billing/seats", {
        method: "POST",
        headers: { cookie, "content-type": "application/json" },
        body: JSON.stringify({ seats }),
      });

    const up = await resize(3);
    expect(up.status).toBe(409);
    expect(((await up.json()) as { error: string }).error).toBe("PRICING_PAUSED");
    // Past the pause and on to the gateway step, which this fixture has no
    // provider subscription for.
    const down = await resize(1);
    expect(((await down.json()) as { error: string }).error).not.toBe("PRICING_PAUSED");
  });
});
