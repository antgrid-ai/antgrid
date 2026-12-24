// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import type { Child } from "hono/jsx";
import {
  Button,
  ButtonLink,
  Icon,
  InlineNotification,
  Metric,
  Metrics,
  Modal,
  PageHead,
  Panel,
  PanelAction,
  Tag,
} from "./carbon.js";
import { Layout, type LayoutUser } from "./layout.js";
import { asset } from "./asset.js";
import { CellMeter } from "./cell-meter.js";
import { ActiveSessionsCard } from "./active-sessions.js";
import { DownloadCard } from "./download-card.js";
import type { UserSession } from "../services/sessions.js";
import type { SubscriptionRow } from "../models/subscription.js";
import type { PlanRow } from "../models/plan.js";
import { FREE_TIER } from "../billing/plans.js";
import { isPendingCancellation } from "../models/subscription.js";
import { pricingHidden } from "./pricing-visibility.js";

export type DashboardPageProps = {
  user: LayoutUser;
  subscription: SubscriptionRow;
  plan: PlanRow;
  tier: string;
  appDeviceLimit: number;
  activeAppDevices: number;
  workerLimit: number;
  activeWorkers: number;
  sessions: UserSession[] | null;
  now: number;
  purchaseSuccess?: boolean;
  cancelNotice?: "immediate" | "pending" | "failed" | null;
  resumeNotice?: "success" | "failed" | null;
};

function formatDate(d: Date): string {
  return d.toISOString().slice(0, 10);
}

const STATUS_TONE: Record<SubscriptionRow["status"], "green" | "red" | "gray"> = {
  active: "green",
  past_due: "red",
  canceled: "gray",
  expired: "red",
};

const FREE_LABEL = FREE_TIER.charAt(0).toUpperCase() + FREE_TIER.slice(1);

export function DashboardPage(props: DashboardPageProps) {
  const pageData = JSON.stringify({
    // Rendering this page means the session gate passed, so it is the honest
    // place to announce a sign-in to any tab still waiting on one — see
    // auth-signal.ts for why the address travels with it.
    email: props.user.email ?? null,
    tier: props.tier,
    purchaseSuccess: props.purchaseSuccess === true,
    cancelNotice: props.cancelNotice ?? null,
    resumeNotice: props.resumeNotice ?? null,
  });

  return (
    <Layout title="Dashboard" user={props.user} section="dashboard" contentWidth="page">
      <PageHead title="Dashboard">
        Your plan, how much of it you are using, and which machines are
        connected right now.
      </PageHead>

      <InlineNotification
        kind="success"
        id="purchase-status-banner"
        hidden={!props.purchaseSuccess}
        action={
          <button
            type="button"
            id="purchase-status-dismiss"
            class="cds--inline-notification__close-button"
            aria-label="Dismiss"
          >
            <Icon name="close" class="cds--inline-notification__close-icon" />
          </button>
        }
      >
        <span
          id="purchase-status-spinner"
          class="ab-spinner"
          hidden={props.tier !== FREE_TIER}
          aria-hidden="true"
        />
        <span id="purchase-status-message">
          {props.tier === FREE_TIER
            ? "Payment successful — activating your subscription…"
            : "Payment successful — your subscription is active."}
        </span>
      </InlineNotification>

      {props.cancelNotice === "immediate" ? (
        <InlineNotification kind="info">
          Subscription canceled — you are back on the free plan.
        </InlineNotification>
      ) : null}
      {props.cancelNotice === "pending" ? (
        <InlineNotification kind="info">
          Subscription will end on{" "}
          {formatDate(
            new Date(
              props.subscription.cancelledAt ?? props.subscription.currentPeriodEnd ?? Date.now()
            )
          )}
          . You keep Pro until then — use Resume subscription to undo.
        </InlineNotification>
      ) : null}
      {props.cancelNotice === "failed" ? (
        <InlineNotification kind="error">
          Could not cancel subscription. Try again or contact support.
        </InlineNotification>
      ) : null}
      {props.resumeNotice === "success" ? (
        <InlineNotification kind="success">
          Subscription resumed — your plan will renew as normal.
        </InlineNotification>
      ) : null}
      {props.resumeNotice === "failed" ? (
        <InlineNotification kind="error">
          Could not resume subscription. Try again or contact support.
        </InlineNotification>
      ) : null}

      <div id="subscription-card">
        <SubscriptionCard {...props} />
      </div>
      {/* Gate on the worker axis, not tier/promotional — during the beta every
          account is promotional, and the card must show there too. */}
      {props.activeWorkers === 0 ? <DownloadCard /> : null}
      <ActiveSessionsCard sessions={props.sessions} now={props.now} />

      <script
        type="application/json"
        id="dashboard-data"
        dangerouslySetInnerHTML={{ __html: pageData }}
      />
      {/* A module, because the bundle imports the chunk it shares with other pages. */}
      <script type="module" src={asset("dashboard")} />
    </Layout>
  );
}

/**
 * `Machines` is the paid axis (machines running an agent, `kind:"agent"` device
 * rows), counted per person rather than pooled across the account; `App devices`
 * is the flat fair-use registration ceiling across every device kind. They are
 * counted separately and only the first can be raised.
 */
function CapacityRow({
  plan,
  activeWorkers,
  workerLimit,
  activeAppDevices,
  appDeviceLimit,
  children,
}: {
  plan: Child;
  activeWorkers: number;
  workerLimit: number;
  activeAppDevices: number;
  appDeviceLimit: number;
  children?: Child;
}) {
  return (
    <Metrics>
      {plan}
      <CellMeter label="Machines" used={activeWorkers} limit={workerLimit} unit="machines" />
      <CellMeter
        label="App devices"
        used={activeAppDevices}
        limit={appDeviceLimit}
        unit="app devices"
      />
      {children}
    </Metrics>
  );
}

function FreePlan() {
  return (
    <Metric label="Plan">
      <Tag>{FREE_LABEL}</Tag>
    </Metric>
  );
}

function SubscriptionCard({
  subscription,
  plan,
  tier,
  appDeviceLimit,
  activeAppDevices,
  workerLimit,
  activeWorkers,
}: DashboardPageProps) {
  const pendingCancel = isPendingCancellation(subscription);
  const canCancel =
    plan.recurring &&
    subscription.status === "active" &&
    !pendingCancel &&
    (subscription.providerSubscriptionId !== null || subscription.provider === "dev");
  const canResume =
    pendingCancel &&
    plan.recurring &&
    (subscription.providerSubscriptionId !== null || subscription.provider === "dev");
  const periodEndDate = pendingCancel
    ? subscription.cancelledAt
    : subscription.currentPeriodEnd;

  // TEMP-PROMO: a temporary, unpurchased grant — surface it as the free tier
  // (no plan name, no cancel/resume, no pricing CTA) even though entitlement
  // matches pro under the hood (see ensureDefaultSubscription in
  // web/src/models/subscription.ts — grep "TEMP-PROMO" repo-wide for every
  // related spot). Delete this branch once payment integration ships and
  // `promotional` rows are reconciled.
  if (subscription.promotional) {
    return (
      <Panel>
        <CapacityRow
          plan={<FreePlan />}
          activeWorkers={activeWorkers}
          workerLimit={workerLimit}
          activeAppDevices={activeAppDevices}
          appDeviceLimit={appDeviceLimit}
        />
      </Panel>
    );
  }

  if (tier === FREE_TIER) {
    return (
      <Panel>
        <CapacityRow
          plan={<FreePlan />}
          activeWorkers={activeWorkers}
          workerLimit={workerLimit}
          activeAppDevices={activeAppDevices}
          appDeviceLimit={appDeviceLimit}
        />
        <PanelAction
          text={
            <>
              Remote control is included, capped at {workerLimit} worker
              {workerLimit === 1 ? " machine" : " machines"}.
              {!pricingHidden() &&
                " Pro raises the cap and is billed per seat, so you can bring your team along."}
            </>
          }
        >
          {!pricingHidden() ? (
            <ButtonLink kind="tertiary" href="/pricing">
              View pricing
            </ButtonLink>
          ) : (
            <></>
          )}
        </PanelAction>
      </Panel>
    );
  }
  return (
    <>
      <Panel>
        <CapacityRow
          plan={
            <Metric
              label="Plan"
              value={
                <>
                  {plan.label}
                  {pendingCancel ? (
                    <Tag>ending</Tag>
                  ) : (
                    <Tag tone={STATUS_TONE[subscription.status]}>{subscription.status}</Tag>
                  )}
                </>
              }
            />
          }
          activeWorkers={activeWorkers}
          workerLimit={workerLimit}
          activeAppDevices={activeAppDevices}
          appDeviceLimit={appDeviceLimit}
        >
          <Metric
            minor
            label="Started"
            value={formatDate(
              new Date(subscription.trialStartedAt ?? subscription.createdAt)
            )}
          />
          {plan.trial && subscription.trialEndsAt ? (
            <Metric minor label="First charge" value={formatDate(new Date(subscription.trialEndsAt))} />
          ) : plan.recurring && periodEndDate ? (
            <Metric
              minor
              label={pendingCancel ? "Ends" : "Renews"}
              value={formatDate(new Date(periodEndDate))}
            />
          ) : null}
        </CapacityRow>
        {canResume ? (
          <PanelAction
            text={
              <>
                Your subscription ends on{" "}
                {formatDate(new Date(subscription.cancelledAt ?? Date.now()))}. Resume to keep Pro
                and renew at period end.
              </>
            }
          >
            <Button type="button" kind="tertiary" id="resume-subscription-btn">
              Resume subscription
            </Button>
          </PanelAction>
        ) : null}
        {canCancel ? (
          <PanelAction
            text={
              plan.trial
                ? "Cancel before your first charge to avoid billing. Access ends immediately."
                : "Cancel at period end — you keep Pro until your renewal date, then revert to free."
            }
          >
            <Button type="button" kind="danger--tertiary" id="cancel-subscription-btn">
              Cancel subscription
            </Button>
          </PanelAction>
        ) : null}
      </Panel>
      {canResume ? (
        <Modal
          id="resume-subscription-modal"
          title="Resume subscription?"
          actions={
            <>
              <Button type="button" kind="secondary" data-resume-dismiss>
                Keep cancellation
              </Button>
              <form method="post" action="/ui/subscription/resume">
                <Button autofocus>Yes, resume</Button>
              </form>
            </>
          }
        >
          <p>
            Your plan will continue and renew on{" "}
            {formatDate(new Date(subscription.currentPeriodEnd ?? Date.now()))}.
          </p>
        </Modal>
      ) : null}
      {canCancel ? (
        <Modal
          id="cancel-subscription-modal"
          title="Cancel subscription?"
          actions={
            <>
              <Button type="button" kind="secondary" data-cancel-dismiss autofocus>
                Keep subscription
              </Button>
              <form method="post" action="/ui/subscription/cancel">
                <Button kind="danger">Yes, cancel</Button>
              </form>
            </>
          }
        >
          <p>
            {plan.trial
              ? "You will lose Pro access immediately and your card will not be charged."
              : "You keep Pro access until the end of your billing period, then revert to free."}
          </p>
        </Modal>
      ) : null}
    </>
  );
}
