// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { describe, expect, test } from "bun:test";
import { AccountPage } from "../../src/ui/account.js";
import { CURRENT_PASSWORD_WRONG, PASSWORDS_DIFFER } from "../../src/ui/password-errors.js";

function invalidFields(passwordError: string | null): string[] {
  const html = String(
    AccountPage({
      user: { email: "reader@example.com" },
      blockedBySubscription: false,
      blockedByTeam: false,
      hasPassword: true,
      minPasswordLength: 12,
      maxPasswordLength: 128,
      passwordNotice: null,
      passwordError,
    } as Parameters<typeof AccountPage>[0])
  );
  return (html.match(/<input[^>]*>/g) ?? [])
    .filter((input) => input.includes('aria-invalid="true"'))
    .map((input) => /\bid="([^"]+)"/.exec(input)?.[1] ?? "");
}

describe("a refused password marks the field it belongs to", () => {
  test("wrong current password", () => {
    expect(invalidFields(CURRENT_PASSWORD_WRONG)).toEqual(["account-current-password"]);
  });

  test("mismatched confirmation", () => {
    expect(invalidFields(PASSWORDS_DIFFER)).toEqual(["account-confirm-password"]);
  });

  test("a refusal about no field in particular marks none", () => {
    expect(invalidFields("Could not update your password")).toEqual([]);
    expect(invalidFields(null)).toEqual([]);
  });
});
