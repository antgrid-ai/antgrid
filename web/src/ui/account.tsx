// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import {
  Button,
  ButtonRow,
  Column,
  InlineNotification,
  PageHead,
  Section,
  TextField,
  TextLink,
} from "./carbon.js";
import { CURRENT_PASSWORD_WRONG, PASSWORDS_DIFFER } from "./password-errors.js";
import { Layout, type LayoutUser } from "./layout.js";
import { AUTH_MEMORY_SCRIPT } from "./auth-memory.js";
import { TEAM_HAS_MEMBERS_MESSAGE } from "../services/account.js";

export type AccountPageProps = {
  user: LayoutUser;
  blockedBySubscription: boolean;
  /** Owner of a team that still has members. Unlike the subscription block, the
   *  user cannot clear this one themselves — v1 has no ownership transfer. */
  blockedByTeam: boolean;
  /** False for an account created by magic link or GitHub/Google that has
   *  never had a password — the page offers "set" instead of "change". */
  hasPassword: boolean;
  minPasswordLength: number;
  maxPasswordLength: number;
  passwordNotice?: string | null;
  passwordError?: string | null;
};

export function AccountPage(props: AccountPageProps) {
  return (
    <Layout title="Account" user={props.user} contentWidth="page">
      <PageHead title="Account">Signed in as {props.user.email}.</PageHead>

      <PasswordSection {...props} />

      <Section
        title="Delete account"
        lead="This permanently deletes your account, sessions, connected devices, and sign-in credentials. This cannot be undone. Billing records required for tax compliance are retained but detached from your identity."
      >
        {props.blockedByTeam ? (
          <InlineNotification kind="warning" standing>
            {TEAM_HAS_MEMBERS_MESSAGE}{" "}
            <TextLink href="/team">Open the Team page</TextLink>
          </InlineNotification>
        ) : props.blockedBySubscription ? (
          <InlineNotification kind="warning" standing>
            You have an active subscription. Cancel it on your{" "}
            <TextLink href="/dashboard">dashboard</TextLink> before deleting
            your account.
          </InlineNotification>
        ) : (
          <form method="post" action="/ui/account/delete" class="ab-form">
            <TextField
              type="text"
              id="confirm-input"
              name="confirm"
              autocomplete="off"
              placeholder="DELETE"
              label={
                <>
                  Type <strong>DELETE</strong> to confirm:
                </>
              }
            />
            <ButtonRow>
              <Button kind="danger--tertiary" id="delete-submit" disabled>
                Delete my account
              </Button>
            </ButtonRow>
          </form>
        )}
      </Section>
      <script
        dangerouslySetInnerHTML={{
          __html:
            `const i=document.getElementById('confirm-input');` +
            `const b=document.getElementById('delete-submit');` +
            `if(i&&b){i.addEventListener('input',()=>{b.disabled=i.value.trim()!=='DELETE';});}`,
        }}
      />
      <script dangerouslySetInnerHTML={{ __html: AUTH_MEMORY_SCRIPT }} />
    </Layout>
  );
}

function PasswordSection(props: AccountPageProps) {
  const {
    hasPassword,
    minPasswordLength,
    maxPasswordLength,
    passwordNotice,
    passwordError,
  } = props;
  return (
    <Section
      title={hasPassword ? "Change password" : "Set a password"}
      lead={
        hasPassword
          ? "Your account can sign in with a password. Changing it signs you out of your other browser sessions."
          : "Your account signs in with a magic link or GitHub/Google. Adding a password gives you a second way in — the existing ones keep working. Saving signs you out of your other browser sessions."
      }
    >
      {passwordNotice && (
        // The one place a password is acquired without ever visiting the
        // sign-in flow, which is why the hint has to be written here: step 1
        // routes on what the browser has WATCHED this address do, and a
        // password set on this page is otherwise something it never sees. Left
        // out, the password step stays unreachable for the very user who just
        // asked for one — nothing else writes this hint but a password
        // sign-in, which needs the hint to be reachable at all.
        <InlineNotification
          kind="success"
          data-ab-remember-now="password"
          data-ab-email={props.user.email ?? ""}
        >
          {passwordNotice}
        </InlineNotification>
      )}
      {passwordError && <InlineNotification kind="error">{passwordError}</InlineNotification>}

      <form
        method="post"
        action="/ui/account/password"
        class="ab-form"
        onsubmit="this.querySelector('button[type=submit]').disabled=true;this.querySelector('button[type=submit]').textContent='Saving…';"
      >
        {/* Password managers key a change on an accompanying username field
            and will not update an existing entry without one — they'd save a
            second, blank-username credential and keep autofilling the old
            password at /login. Hidden and unsubmittable; the server takes the
            user from the session. */}
        <input
          type="email"
          name="username"
          value={props.user.email ?? ""}
          autocomplete="username"
          readonly
          hidden
          aria-hidden="true"
          tabindex={-1}
        />
        {hasPassword && (
          <TextField
            type="password"
            id="account-current-password"
            label="Current password"
            name="currentPassword"
            required
            autocomplete="current-password"
            error={passwordError === CURRENT_PASSWORD_WRONG ? passwordError : null}
            autofocus={passwordError === CURRENT_PASSWORD_WRONG}
          />
        )}
        <TextField
          type="password"
          id="account-new-password"
          label={hasPassword ? "New password" : "Password"}
          name="password"
          required
          minlength={minPasswordLength}
          maxlength={maxPasswordLength}
          autocomplete="new-password"
          helper={
            <>
              Between {minPasswordLength} and {maxPasswordLength} characters.
            </>
          }
        />
        <TextField
          type="password"
          id="account-confirm-password"
          label="Confirm password"
          name="confirmPassword"
          required
          minlength={minPasswordLength}
          maxlength={maxPasswordLength}
          autocomplete="new-password"
          error={passwordError === PASSWORDS_DIFFER ? passwordError : null}
          autofocus={passwordError === PASSWORDS_DIFFER}
        />
        <ButtonRow>
          <Button>{hasPassword ? "Change password" : "Set password"}</Button>
        </ButtonRow>
      </form>
    </Section>
  );
}

export function AccountDeletedPage() {
  return (
    <Layout title="Account deleted">
      <Column
        title="Account deleted"
        lead="Your account has been permanently deleted. You can close this tab."
      />
    </Layout>
  );
}
