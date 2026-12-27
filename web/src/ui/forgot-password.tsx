// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { ActionLink, Button, Column, InlineNotification, TextField, busyOnSubmit } from "./carbon.js";
import { Layout } from "./layout.js";

export type ForgotPasswordPageProps = {
  error?: string | null;
  /** The refusal, when it is about the address. */
  emailError?: string | null;
  /** Carried by step 2's "Forgot your password?" link so arriving here never
   *  costs the user the address they just typed. */
  email?: string | null;
};

export function ForgotPasswordPage({ error, emailError, email }: ForgotPasswordPageProps) {
  return (
    <Layout title="Reset password">
      <Column
        title="Reset your password"
        lead="Enter your email and we'll send a reset link. This also works if you signed up with a magic link or GitHub/Google and never had a password — it sets one."
      >
        {error && <InlineNotification kind="error">{error}</InlineNotification>}

        <form
          method="post"
          action="/ui/forgot-password"
          class="ab-form"
          onsubmit={busyOnSubmit("Sending…")}
        >
          <TextField
            id="forgot-email"
            label="Email"
            type="email"
            name="email"
            required
            autofocus
            autocomplete="email"
            error={emailError}
            value={email ?? ""}
            placeholder="you@example.com"
          />
          <Button full>Send reset link</Button>
        </form>

        <ActionLink href="/login">Back to sign in</ActionLink>
      </Column>
    </Layout>
  );
}
