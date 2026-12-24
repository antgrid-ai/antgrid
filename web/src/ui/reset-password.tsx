// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { Button, ButtonLink, Column, InlineNotification, busyOnSubmit } from "./carbon.js";
import { NewPasswordFields } from "./new-password-fields.js";
import { Layout } from "./layout.js";

export type ResetPasswordPageProps = {
  /** Validated a moment ago by Better-Auth's `/reset-password/:token`
   *  callback, which is what redirected the browser here. */
  token: string;
  error?: string | null;
  minPasswordLength: number;
  maxPasswordLength: number;
};

export function ResetPasswordPage({
  token,
  error,
  minPasswordLength,
  maxPasswordLength,
}: ResetPasswordPageProps) {
  return (
    <Layout title="Choose a password">
      <Column
        title="Choose a new password"
        lead="Saving signs you out everywhere, including here — you'll sign back in with the new password."
      >
        {error && <InlineNotification kind="error">{error}</InlineNotification>}

        <form
          method="post"
          // Token in the query as well as the hidden field: the route
          // throttles before reading the body, and a throttled reply has to
          // hand the token back or the user loses a still-valid link.
          action={`/ui/reset-password?token=${encodeURIComponent(token)}`}
          class="ab-form"
          onsubmit={busyOnSubmit("Saving…")}
        >
          <input type="hidden" name="token" value={token} />
          <NewPasswordFields
            id="reset-password"
            confirmId="reset-confirm"
            label="New password"
            error={error}
            autofocus
            minPasswordLength={minPasswordLength}
            maxPasswordLength={maxPasswordLength}
          />
          <Button full>Save password</Button>
        </form>
      </Column>
    </Layout>
  );
}

/** Shown when the emailed reset link is expired, already used, or forged —
 *  the token never reaches a form in that case. */
export function ResetLinkInvalidPage() {
  return (
    <Layout title="Reset link expired">
      <Column
        title="Reset link expired"
        lead="That link is no longer valid. Reset links last one hour and can only be used once."
      >
        <ButtonLink full href="/forgot-password">
          Send a new link
        </ButtonLink>
      </Column>
    </Layout>
  );
}
