// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import type { Child } from "hono/jsx";
import {
  Button,
  Cell,
  DataTable,
  InlineNotification,
  Metric,
  MetricsPanel,
  Modal,
  Notice,
  PageHead,
  RowActions,
  RowHead,
  Section,
  TableRow,
  Tag,
  TextField,
  busyOnSubmit,
} from "./carbon.js";
import { Layout, type LayoutUser } from "./layout.js";
import { PageScript } from "./page-script.js";
import { formatDate } from "./format.js";
import { CellMeter } from "./cell-meter.js";
import type { AccountMemberRole } from "../models/account-member.js";
import type { TeamNotice } from "./team-notice.js";
import { pricingHidden } from "./pricing-visibility.js";

export type TeamMemberRow = {
  userId: string;
  email: string;
  role: AccountMemberRole | null;
  joinedAt: Date;
  isSelf: boolean;
  /** False for the account holder, for the last owner, and for the reader's own
   *  row — the three cases `POST /ui/team/members/:userId/remove` refuses. The
   *  server refuses again regardless; this only keeps the page from offering a
   *  button whose answer is already known. */
  removable: boolean;
};

export type TeamInviteRow = {
  id: string;
  email: string;
  role: AccountMemberRole | null;
  expiresAt: Date;
  /** The address hard-bounced. Only a bounce is ever recorded — ZeptoMail sends
   *  no delivered event, so silence is the success case and must not be shown
   *  as one. */
  bounced: boolean;
};

/**
 * Owner and member are separate shapes rather than one shape with the owner's
 * fields nulled out. A member's props have nowhere to put seats purchased, the
 * member list or the invite form, so a forgotten guard in the markup cannot
 * show someone else's contract — the compiler refuses it instead.
 */
export type TeamView =
  | {
      kind: "owner";
      /** Null when the account holds no live contract: there is no seat count to
       *  show, and the invite form says so rather than implying a cap of zero. */
      seatsPurchased: number | null;
      seatsUsed: number;
      members: TeamMemberRow[];
      invites: TeamInviteRow[];
      /** An owner can be a SECOND owner on someone else's account, and that one
       *  may walk out. The account holder cannot, which is why this is not
       *  implied by `kind`. */
      canLeave: boolean;
    }
  | {
      kind: "member";
      ownerEmail: string | null;
      role: AccountMemberRole | null;
      canLeave: boolean;
    };

export type TeamPageProps = {
  user: LayoutUser;
  notice: TeamNotice | null;
  /** Other people still on the account the reader OWNS, when the page is
   *  showing a different team. Zero when there is nothing hidden. */
  hiddenTeamMembers: number;
  view: TeamView;
  /** The address typed into the invite form, to put back in its field. */
  inviteEmail?: string | null;
  /** The notice came from the invite form. A resend can be refused for the same
   *  reasons, and has no field to point at. */
  inviteAddressRefused?: boolean;
};

/** Refusals that are about the address typed into the invite form. */
export const INVITE_EMAIL_NOTICES: ReadonlySet<TeamNotice> = new Set([
  "already_member",
  "already_invited",
  "undeliverable",
  "invalid_email",
]);

/** Every outcome the invite verbs redirect back with, in the words the person
 *  reading them can act on. Wording lives here rather than in the query string
 *  so nobody can hand a signed-in owner a page that says whatever they like.
 *
 *  `noPurchaseText` replaces `text` in the iOS app's sheet, which must not point
 *  at buying anything (App Store guideline 3.1.1, see pricing-visibility.ts). */
const NOTICE: Record<
  TeamNotice,
  { tone: "success" | "warning" | "error"; text: string; noPurchaseText?: string }
> = {
  sent: { tone: "success", text: "Invitation sent." },
  resent: {
    tone: "success",
    text: "Invitation sent again. The link from the earlier email no longer works.",
  },
  revoked: { tone: "success", text: "Invitation withdrawn." },
  accepted: { tone: "success", text: "You have joined the team." },
  send_failed: {
    tone: "warning",
    text: "The invitation was created but the email could not be sent. Use Resend to try again.",
  },
  seat_cap: {
    tone: "error",
    text: "Every seat is taken or promised to an invitation. Buy another seat, or withdraw one.",
    noPurchaseText: "Every seat is taken or promised to an invitation. Withdraw one first.",
  },
  over_subscribed: {
    tone: "error",
    text: "This account has more members than seats. Buy seats or remove someone before inviting.",
    noPurchaseText: "This account has more members than seats. Remove someone before inviting.",
  },
  already_member: { tone: "error", text: "That address is already on this team." },
  already_invited: {
    tone: "error",
    text: "That address already has an invitation waiting. Resend it, or withdraw it first.",
  },
  invalid_email: { tone: "error", text: "That is not a valid email address." },
  no_subscription: {
    tone: "error",
    text: "This account has no active subscription, so it has no seat to give.",
  },
  removed: {
    tone: "success",
    text: "Removed. Their seat is free — the subscription is unchanged, so buying fewer seats is a separate decision.",
    noPurchaseText: "Removed. Their seat is free, and the subscription is unchanged.",
  },
  left: {
    tone: "success",
    text: "You have left the team and are back on your own account.",
  },
  last_owner: {
    tone: "error",
    text: "This is the account's last owner. Make someone else an owner first — an account with none cannot be managed by anyone.",
  },
  account_owner: {
    tone: "error",
    text: "The account belongs to that person, so they cannot be removed from it or leave it. Cancel the subscription instead.",
  },
  not_a_member: { tone: "error", text: "That person is not on this team." },
  forbidden: { tone: "error", text: "Only the account owner can manage the team." },
  undeliverable: { tone: "error", text: "Email to that address can't be delivered. Check the spelling." },
  throttled: { tone: "error", text: "Too many invitations just now. Wait a moment, then try again." },
  failed: { tone: "error", text: "That did not work. Try again." },
};

function plural(n: number, word: string): string {
  return n === 1 ? word : `${word}s`;
}

/** Only the owner is tinted. Every other row is `member`, and a table where
 *  every pill shouts marks nothing. */
function RoleBadge({ role }: { role: AccountMemberRole | null }) {
  return <Tag tone={role === "owner" ? "blue" : "gray"}>{role ?? "unknown"}</Tag>;
}

export function TeamPage(props: TeamPageProps) {
  const notice = props.notice ? NOTICE[props.notice] : null;
  const noticeText = notice && pricingHidden() ? (notice.noPurchaseText ?? notice.text) : notice?.text;
  const inviteEmail = props.inviteEmail ?? null;
  const aboutField =
    props.notice !== null &&
    INVITE_EMAIL_NOTICES.has(props.notice) &&
    (props.inviteAddressRefused || props.notice === "invalid_email");
  return (
    // Off while the form carries the invitee's address.
    <Layout title="Team" user={props.user} section="team" contentWidth="page" analytics={inviteEmail === null}>
      <PageHead title="Team">
        Everyone on one account shares its plan and limits. Devices and
        machines stay with the person who registered them.
      </PageHead>

      {props.hiddenTeamMembers > 0 && (
        <HiddenTeamNotice members={props.hiddenTeamMembers} canLeave={props.view.canLeave} />
      )}

      {notice && (
        <InlineNotification kind={notice.tone}>{noticeText}</InlineNotification>
      )}

      {props.view.kind === "owner" ? (
        <OwnerView view={props.view} email={inviteEmail} emailError={aboutField ? noticeText : null} />
      ) : (
        <MemberView view={props.view} />
      )}
      <PageScript name="team" />
    </Layout>
  );
}

/** One question for both kinds of departure: entries/team.ts opens it over the
 *  form that names it. */
function ConfirmModal({
  id,
  title,
  accept,
  busy,
  children,
}: {
  id: string;
  title: string;
  accept: string;
  /** Said on the accept button once pressed. */
  busy: string;
  children: Child;
}) {
  return (
    <Modal
      id={id}
      title={title}
      actions={
        <>
          <Button type="button" kind="secondary" data-dialog-close autofocus>
            Cancel
          </Button>
          <Button type="button" kind="danger" data-confirm-accept data-busy={busy}>
            {accept}
          </Button>
        </>
      }
    >
      <p>{children}</p>
    </Modal>
  );
}

/**
 * Leaving, for whoever is reading — a second owner or a plain member.
 *
 * The cost is on the page as well as in the dialog: what a departing member
 * loses is a subscription that does not come back, and they should know it
 * before they reach for the button.
 */
function LeaveCard() {
  return (
    <Section
      title="Leave this team"
      lead={
        <>
          You go back to your own account and its plan. The subscription
          cancelled when you joined does not come back, and your devices stay
          registered to you — but they sign out now and reconnect on your own
          entitlement.
        </>
      }
    >
      <form method="post" action="/ui/team/leave" data-confirm="leave-team-modal">
        <Button kind="danger--tertiary">Leave team</Button>
      </form>
      <ConfirmModal id="leave-team-modal" title="Leave this team?" accept="Leave team" busy="Leaving…">
        You go back to your own account and its plan. The subscription cancelled
        when you joined does not come back, and your devices sign out now.
      </ConfirmModal>
    </Section>
  );
}

/**
 * The team the reader owns, when this page is showing one they joined. Nothing
 * on the page can reach those members — every owner verb acts on the team shown
 * — and leaving is what brings the owner's view of their own team back.
 */
function HiddenTeamNotice({ members, canLeave }: { members: number; canLeave: boolean }) {
  return (
    <InlineNotification kind="warning" standing>
      You also own another team, which still has {members}{" "}
      {plural(members, "member")}. It can't be managed from here while you're on
      this one.{" "}
      {canLeave
        ? "Leave this team to manage it, or contact support to transfer its ownership."
        : "Contact support to transfer its ownership."}
    </InlineNotification>
  );
}

function OwnerView({
  view,
  email,
  emailError,
}: {
  view: Extract<TeamView, { kind: "owner" }>;
  email: string | null;
  emailError?: string | null;
}) {
  const { seatsPurchased, seatsUsed, members, invites, canLeave } = view;
  // Legal and deliberately not repaired: a seat count can be lowered below the
  // headcount, and nobody is ever removed to make the number fit. It blocks new
  // invitations and nothing else.
  const overSubscribed = seatsPurchased !== null && seatsUsed > seatsPurchased;

  return (
    <>
      <Section
        title="Seats"
        lead={
          pricingHidden()
            ? "A seat is a person on this account. Removing someone frees their seat."
            : "A seat is a person on this account's bill. Removing someone frees their seat; it never lowers the invoice."
        }
      >
        <MetricsPanel>
          {/* No contract, no seat count to meter — the invite form below says
              so in words rather than implying a ceiling of zero. */}
          <CellMeter label="Seats used" used={seatsUsed} limit={seatsPurchased} unit="seats" />
          <Metric label="Pending invites" value={invites.length} />
        </MetricsPanel>
      </Section>

      <Section
        title="Invite someone"
        lead={
          <>
            They move onto this account's plan and limits when they accept, and
            the subscription they hold today is cancelled — including a free Pro
            grant they were never charged for.
          </>
        }
      >
        {overSubscribed && (
          <InlineNotification kind="warning" standing>
            This account has {seatsUsed} {plural(seatsUsed, "member")} on{" "}
            {seatsPurchased} {plural(seatsPurchased ?? 0, "seat")}.{" "}
            {pricingHidden()
              ? "Remove someone before inviting anyone else."
              : "Buy seats or remove someone before inviting anyone else."}
          </InlineNotification>
        )}
        {seatsPurchased === null && (
          <InlineNotification kind="warning" standing>
            This account has no active subscription, so it has no seat to give.
          </InlineNotification>
        )}

        <form
          method="post"
          action="/ui/team/invite"
          class="ab-form"
          onsubmit={busyOnSubmit("Sending…")}
        >
          {/* No role field: everyone is invited as a member. The route accepts
              one, but a second owner can cancel the contract, and there is no
              ownership transfer to undo it with. */}
          <fieldset class="ab-fieldset" disabled={overSubscribed || seatsPurchased === null}>
            <div class="ab-field-action">
              <TextField
                id="invite-email"
                label="Email address"
                type="email"
                name="email"
                required
                autocomplete="off"
                placeholder="teammate@example.com"
                value={email ?? ""}
                error={emailError}
                autofocus={!!emailError}
              />
              <Button>Send invitation</Button>
            </div>
          </fieldset>
        </form>
      </Section>

      <Section title="Members">
        <DataTable label="Members" columns={["Member", "Role", "Joined", ""]}>
          {members.map((m) => (
            <TableRow>
              <RowHead>
                {m.email}
                {m.isSelf && " (you)"}
              </RowHead>
              <Cell column="Role">
                <RoleBadge role={m.role} />
              </Cell>
              <Cell column="Joined">{formatDate(m.joinedAt)}</Cell>
              <RowActions>
                {m.removable && (
                  <form
                    method="post"
                    action={`/ui/team/members/${m.userId}/remove`}
                    data-confirm="remove-member-modal"
                    data-confirm-name={m.email}
                  >
                    <Button kind="danger--ghost" aria-label={`Remove ${m.email}`}>
                      Remove
                    </Button>
                  </form>
                )}
              </RowActions>
            </TableRow>
          ))}
        </DataTable>
      </Section>

      {members.some((m) => m.removable) && (
        <ConfirmModal id="remove-member-modal" title="Remove member?" accept="Remove" busy="Removing…">
          <span data-confirm-name>This person</span> loses this account's plan and
          goes back to their own. Their devices sign out now. They need a new
          invitation to return.
        </ConfirmModal>
      )}

      {canLeave && <LeaveCard />}

      <Section title="Pending invitations">
        {invites.length === 0 ? (
          <Notice text="Nobody is waiting on an invitation. A pending one holds a seat until it is accepted, withdrawn, or expires." />
        ) : (
          <DataTable label="Pending invitations" columns={["Invited", "Role", "Expires", "Delivery", ""]}>
            {invites.map((i) => (
              <TableRow>
                <RowHead>{i.email}</RowHead>
                <Cell column="Role">
                  <RoleBadge role={i.role} />
                </Cell>
                <Cell column="Expires">{formatDate(i.expiresAt)}</Cell>
                <Cell column="Delivery">{i.bounced ? <Tag tone="red">bounced</Tag> : "—"}</Cell>
                <RowActions>
                  <form
                    method="post"
                    action={`/ui/team/invite/${i.id}/resend`}
                    onsubmit={busyOnSubmit("Resending…")}
                  >
                    <Button kind="ghost" aria-label={`Resend invitation to ${i.email}`}>
                      Resend
                    </Button>
                  </form>
                  <form
                    method="post"
                    action={`/ui/team/invite/${i.id}/revoke`}
                    onsubmit={busyOnSubmit("Withdrawing…")}
                  >
                    <Button kind="danger--ghost" aria-label={`Withdraw invitation to ${i.email}`}>
                      Withdraw
                    </Button>
                  </form>
                </RowActions>
              </TableRow>
            ))}
          </DataTable>
        )}
      </Section>
    </>
  );
}

function MemberView({ view }: { view: Extract<TeamView, { kind: "member" }> }) {
  return (
    <>
      <Section
        title={pricingHidden() ? "Your plan" : "Your billing"}
        lead={
          <>
            {pricingHidden() ? "Your plan and limits" : "Your plan, limits and invoice"} come
            from the account owned by{" "}
            {view.ownerEmail ?? "the account owner"}
            . Your own subscription was cancelled when you joined, and leaving
            does not bring it back.
          </>
        }
      >
        <MetricsPanel>
          <Metric label="Your role" value={view.role ?? "unknown"} />
        </MetricsPanel>
        <p class="ab-section__lead">
          {pricingHidden()
            ? "Only the owner can change the subscription or invite people."
            : "Only the owner can change the subscription, buy seats, or invite people."}
        </p>
      </Section>

      {view.canLeave && <LeaveCard />}
    </>
  );
}
