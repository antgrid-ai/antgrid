// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { z } from "zod";
import { ActionLink, Button, ButtonLink, Column, InlineNotification } from "./carbon.js";
import { Layout, type LayoutUser } from "./layout.js";
import { pricingHidden } from "./pricing-visibility.js";

/** Refusals the accept POST can bounce back to this page. A dead link is not
 *  here — it renders `InviteInvalidPage` instead, since there is no form left to
 *  put an alert above. */
export const InviteNoticeSchema = z.enum([
  "seat_cap",
  "no_subscription",
  "has_paid_subscription",
  "throttled",
  "failed",
]);
export type InviteNotice = z.infer<typeof InviteNoticeSchema>;

export function parseInviteNotice(raw: string | null | undefined): InviteNotice | null {
  const parsed = InviteNoticeSchema.safeParse(raw);
  return parsed.success ? parsed.data : null;
}

const NOTICE_TEXT: Record<InviteNotice, string> = {
  seat_cap: "That team has no free seat right now. Ask the owner to buy one, then try again.",
  no_subscription: "That team has no active subscription, so it cannot take a member yet.",
  has_paid_subscription:
    "You are paying for a subscription of your own. Cancel it first — we will not cancel a subscription you bought.",
  throttled: "Too many attempts. Wait a moment, then try again.",
  failed: "Could not accept the invitation. Try again.",
};

const SEAT_CAP_NO_PURCHASE =
  "That team has no free seat right now. Ask the owner to free one, then try again.";

function noticeText(notice: InviteNotice): string {
  return notice === "seat_cap" && pricingHidden() ? SEAT_CAP_NO_PURCHASE : NOTICE_TEXT[notice];
}

export type InvitePageProps = {
  /** Null when signed out — `Layout` keys its nav and avatar off this. */
  user: LayoutUser | null;
  invitedEmail: string;
  invitedBy: string;
  inviteId: string;
  token: string;
  /** `ready` is the only state that renders the accept form. The refused
   *  control is left out entirely rather than disabled, the way /account
   *  handles a deletion it will not perform. */
  state: "ready" | "signed-out" | "mismatch";
  signedInAs: string | null;
  notice: InviteNotice | null;
};

/** The cost of accepting, in the two sentences a user must not be able to miss.
 *  Same words as the invitation email — this is the one place in the product
 *  where a user can lose a Pro grant without buying anything, and the grant they
 *  lose is usually one nobody charged them for. */
function CostWarning() {
  return (
    <InlineNotification kind="warning" standing>
      Accepting moves your account onto this team's subscription and cancels
      the subscription you hold today — including a free Pro grant you were
      never charged for. Leaving the team later does not bring it back.
    </InlineNotification>
  );
}

export function InvitePage(p: InvitePageProps) {
  return (
    <Layout title="Team invitation" user={p.user}>
      <Column
        wide
        title="Team invitation"
        lead={
          <>
            {p.invitedBy} invited {p.invitedEmail} to join their team on Antgrid.
          </>
        }
      >
        {p.notice && <InlineNotification kind="error">{noticeText(p.notice)}</InlineNotification>}
        {p.state === "mismatch" && (
          <InlineNotification kind="error">
            You are signed in as {p.signedInAs}. This invitation was sent to{" "}
            {p.invitedEmail} and only that account can accept it.
          </InlineNotification>
        )}

        <h2 class="ab-column__subtitle">Join this team</h2>
        <p class="ab-column__lead">
          {pricingHidden()
            ? "Your machines and devices stay yours. Your plan and limits move to the team owner."
            : "Your machines and devices stay yours. Your plan, limits and billing move to the team owner."}
        </p>

        <CostWarning />

        {p.state === "ready" ? (
          <form
            method="post"
            action="/ui/team/invite/accept"
            class="ab-form"
            onsubmit="this.querySelector('button[type=submit]').disabled=true;this.querySelector('button[type=submit]').textContent='Joining…';"
          >
            <input type="hidden" name="id" value={p.inviteId} />
            <input type="hidden" name="token" value={p.token} />
            <Button full>Accept and join</Button>
          </form>
        ) : p.state === "signed-out" ? (
          <>
            <InlineNotification kind="info" standing>
              Sign in as {p.invitedEmail}, then open this link again. Accepting
              an invitation never signs you in and never confirms an address on
              its own.
            </InlineNotification>
            <ButtonLink full href={`/login?returnPath=${encodeURIComponent(`/invite?id=${p.inviteId}&t=${p.token}`)}`}>
              Sign in
            </ButtonLink>
          </>
        ) : (
          <form method="post" action="/logout" class="ab-form">
            <Button full kind="tertiary">
              Sign out
            </Button>
          </form>
        )}
      </Column>
    </Layout>
  );
}

export function InviteInvalidPage(props: { user: LayoutUser | null }) {
  return (
    <Layout title="Team invitation" user={props.user}>
      <Column
        wide
        title="This invitation is no longer valid"
        lead="It may have expired, been withdrawn, or already been accepted. Ask the team owner to send a new one."
      >
        <ActionLink href="/dashboard">
          Back to dashboard
        </ActionLink>
      </Column>
    </Layout>
  );
}
