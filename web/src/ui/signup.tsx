// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { Layout } from "./layout.js";
import { AUTH_MEMORY_SCRIPT } from "./auth-memory.js";
import { ProviderIcon } from "./login.js";
import { Button, Column, InlineNotification, Note, TextField, TextLink } from "./carbon.js";
import { PASSWORDS_DIFFER } from "./password-errors.js";

export type SignUpPageProps = {
  /** Carried in from step 2's "create one" link, so deciding to sign up never
   *  costs the user the address they already typed. */
  email?: string | null;
  error?: string | null;
  minPasswordLength: number;
  maxPasswordLength: number;
};

/** The only page that creates an account with a password.
 *
 *  It exists because a password is the one method a browser cannot reach on its
 *  own: step 1 routes on what this browser has WATCHED an address do, and the
 *  password step is a sign-in form, so a user who has never had a password had
 *  nowhere to make one. Every other door — magic link, GitHub, Google — signs
 *  up and signs in with the same click and needs no page of its own.
 *
 *  Nothing here reveals whether the address is already taken. Better-Auth
 *  answers a duplicate sign-up with a synthetic success and leaves the existing
 *  credential untouched; the route this posts to is written to keep that
 *  indistinguishable from a fresh one, and the page it lands on says what a
 *  user in that case should do instead. */
export function SignUpPage({
  email,
  error,
  minPasswordLength,
  maxPasswordLength,
}: SignUpPageProps) {
  return (
    <Layout title="Create an account">
      <Column
        title="Create an account"
        lead="We'll email you a link to confirm the address before you can sign in."
      >
        {error && <InlineNotification kind="error">{error}</InlineNotification>}

        {/* No `data-ab-prefill`: that fills from the last address this browser
            remembered, and the whole point of this page is an address it has
            never seen. The `email` prop is a deliberate hand-off from step 2. */}
        <form method="post" action="/ui/signup" class="ab-form">
          <TextField
            type="email"
            id="signup-email"
            name="email"
            label="Email"
            required
            autofocus={error !== PASSWORDS_DIFFER}
            autocomplete="email"
            value={email ?? ""}
            placeholder="you@example.com"
          />
          <TextField
            type="password"
            id="signup-password"
            name="password"
            label="Password"
            helper={
              <>
                Between {minPasswordLength} and {maxPasswordLength} characters.
              </>
            }
            required
            minlength={minPasswordLength}
            maxlength={maxPasswordLength}
            autocomplete="new-password"
          />
          {/* A typo here would otherwise only surface at the first sign-in,
              by which point the reset flow is the only way back in. */}
          <TextField
            type="password"
            id="signup-confirm"
            name="confirmPassword"
            label="Confirm password"
            required
            minlength={minPasswordLength}
            maxlength={maxPasswordLength}
            autocomplete="new-password"
            error={error === PASSWORDS_DIFFER ? error : null}
            autofocus={error === PASSWORDS_DIFFER}
          />
          {/* No `data-ab-remember`: this is a submit-time INTENT and would
              outlive a password the server rejects. The hint is written by
              the page the successful post lands on (check-email.tsx), which
              is the only place the write is a fact. */}
          <Button full arrow data-ab-once="Creating…">
            Create account
          </Button>
        </form>

        {/* Gmail addresses are refused by the form above, so the door they are
            sent to has to be on this page. */}
        <div class="ab-divider">or</div>
        <div class="ab-providers">
          <a
            href="/oauth/start?provider=google&callbackURL=/dashboard"
            class="ab-provider"
            data-ab-remember="google"
          >
            <ProviderIcon provider="google" />
            <span>Continue with Google</span>
          </a>
        </div>

        <Note>
          Already have an account?{" "}
          <TextLink href={email ? `/login?email=${encodeURIComponent(email)}` : "/login"}>
            Sign in
          </TextLink>
          .
        </Note>
      </Column>
      <script dangerouslySetInnerHTML={{ __html: AUTH_MEMORY_SCRIPT }} />
    </Layout>
  );
}
