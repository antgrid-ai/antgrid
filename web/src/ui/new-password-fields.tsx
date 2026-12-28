// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { TextField } from "./carbon.js";
import { PASSWORDS_DIFFER, refusesNewPassword } from "./password-errors.js";

/** A new password and its repeat, wherever one is chosen. */
export function NewPasswordFields({
  id,
  confirmId,
  label,
  error,
  autofocus = false,
  minPasswordLength,
  maxPasswordLength,
}: {
  id: string;
  confirmId: string;
  label: string;
  /** The page's refusal, whatever it is about; a mismatch or a bad password marks its field. */
  error?: string | null;
  /** Start in the first field, unless the repeat is what needs fixing. */
  autofocus?: boolean;
  minPasswordLength: number;
  maxPasswordLength: number;
}) {
  const differ = error === PASSWORDS_DIFFER;
  const refused = refusesNewPassword(error, minPasswordLength, maxPasswordLength);
  const rules = {
    type: "password",
    required: true,
    minlength: minPasswordLength,
    maxlength: maxPasswordLength,
    autocomplete: "new-password",
  } as const;
  return (
    <>
      <TextField
        {...rules}
        id={id}
        name="password"
        label={label}
        autofocus={refused || (autofocus && !differ)}
        error={refused ? error : null}
        helper={
          <>
            Between {minPasswordLength} and {maxPasswordLength} characters.
          </>
        }
      />
      <TextField
        {...rules}
        id={confirmId}
        name="confirmPassword"
        label="Confirm password"
        error={differ ? error : null}
        autofocus={differ}
      />
    </>
  );
}
