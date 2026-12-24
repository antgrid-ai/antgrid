// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { Layout } from "./layout.js";
import { AUTH_MEMORY_SCRIPT } from "./auth-memory.js";
import {
  ActionLink,
  Button,
  Checkbox,
  Column,
  InlineNotification,
  Note,
  TextField,
  TextLink,
} from "./carbon.js";

export type LoginPasswordPageProps = {
  email: string;
  error?: string | null;
};

/** Step 2 for a browser that remembers signing this address in with a password.
 *
 *  Reached only from that client-side hint — the server never decides an address
 *  "has a password", which is the enumeration answer the rest of the auth
 *  surface withholds. So this page must never be a dead end for someone the hint
 *  is wrong about: "Email me a link instead" is the standing escape hatch and
 *  resolves every case a wrong hint can produce (no password on the account, no
 *  account at all, or a provider sign-up), because cross-device approve signs in
 *  and signs up with the same link. */
export function LoginPasswordPage({ email, error }: LoginPasswordPageProps) {
  return (
    <Layout title="Sign in">
      <Column
        title="Enter your password"
        lead={
          <>
            {email} <TextLink href={`/login?email=${encodeURIComponent(email)}`}>change</TextLink>
          </>
        }
      >
        {error && <InlineNotification kind="error">{error}</InlineNotification>}

        <form
          method="post"
          action="/ui/login/password"
          class="ab-form"
          data-ab-remember="password"
          data-ab-email={email}
        >
          <input type="hidden" name="email" value={email} />
          <TextField
            type="password"
            id="login-password"
            name="password"
            label="Password"
            required
            autofocus
            autocomplete="current-password"
          />
          <div class="ab-row">
            {/* Unchecked checkboxes are simply absent from the body, which
                is what the route reads as "do not remember". */}
            <Checkbox id="login-remember" label="Keep me signed in" name="rememberMe" value="1" checked />
            <ActionLink href={`/forgot-password?email=${encodeURIComponent(email)}`}>
              Forgot your password?
            </ActionLink>
          </div>
          <Button full arrow data-ab-once="Signing in…">
            Sign in
          </Button>
        </form>

        <form
          method="post"
          action="/ui/login/start"
          data-ab-remember="link"
          data-ab-email={email}
        >
          <input type="hidden" name="email" value={email} />
          <Button kind="tertiary" full data-ab-once="Sending…">
            Email me a link instead
          </Button>
        </form>

        <Note>
          No password on this account? The link above signs you in — and
          creates the account if you don't have one yet.
        </Note>

        {/* The only door to a password account, and this is where it belongs:
            reaching this page at all means the user asked for a password, and
            for someone who has never had one the form above is a dead end.
            Step 1 deliberately does not carry it — a sign-up link there would
            re-open the sign-in/sign-up decision that step exists to remove. */}
        <Note>
          No account yet?{" "}
          <TextLink href={`/signup?email=${encodeURIComponent(email)}`}>
            Create one with a password
          </TextLink>
          .
        </Note>
      </Column>
      <script dangerouslySetInnerHTML={{ __html: AUTH_MEMORY_SCRIPT }} />
    </Layout>
  );
}
