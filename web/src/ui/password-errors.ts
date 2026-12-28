// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

// The refusals that belong to one field. The routes send them as text in the
// redirect and the forms compare against them to mark that field.
export const PASSWORDS_DIFFER = "Passwords do not match";
export const CURRENT_PASSWORD_WRONG = "Current password is incorrect";
export const PASSWORD_REFUSED = "Choose a different password";
export const passwordTooShort = (min: number) => `Password must be at least ${min} characters`;
export const passwordTooLong = (max: number) => `Password must be at most ${max} characters`;

/** Whether a refusal is about the password as typed, not its repeat. */
export function refusesNewPassword(error: string | null | undefined, min: number, max: number): boolean {
  return error === PASSWORD_REFUSED || error === passwordTooShort(min) || error === passwordTooLong(max);
}
