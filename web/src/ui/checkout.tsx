// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { Layout, type LayoutUser } from "./layout.js";
import { asset } from "./asset.js";
import {
  Button,
  Code,
  Facts,
  InlineNotification,
  Metric,
  Metrics,
  Modal,
  NumberField,
  PageHead,
  Panel,
  Section,
  Select,
  TextLink,
} from "./carbon.js";
import { formatUsd, TRIAL_DAYS } from "../billing/plans.js";
import {
  MAX_CHECKOUT_SEATS,
  type CheckoutReadiness,
  type CheckoutSession,
  type CheckoutTotal,
} from "../billing/checkout.js";

export type CheckoutPlan = {
  id: string;
  label: string;
  recurring: boolean;
  trial: boolean;
  workerLimit: number;
  displayPrice: number;
  chargePrice: number;
  discountLabel?: string;
};

/**
 * The transaction the buyer is looking at, exactly as the gateway call that
 * created it reported back.
 *
 * This is the only source of a total on this page. Multiplying `chargePrice` by
 * a seat count would put a number in front of the buyer that no gateway ever
 * agreed to — discounts, tax and the gateway's own rounding all live on the far
 * side of that arithmetic — and the two would then be settled against one
 * invoice. No order, no total.
 */
export type CheckoutOrder = {
  /** Seats this session was created for. Kept beside the total so a stepper
   *  moved afterwards can be recognized as having invalidated it. */
  seats: number;
  total: CheckoutTotal | null;
  session: CheckoutSession;
};

export type CheckoutPageProps = {
  user: LayoutUser;
  plan: CheckoutPlan;
  detectedCountry: string | null;
  gateway: "paddle" | "razorpay";
  readiness: CheckoutReadiness;
  checkoutAvailable: boolean;
  isDev: boolean;
  /** Seats in the stepper — echoed back on a refusal so a buyer does not have
   *  to retype the count that was just rejected. */
  seats: number;
  /** `plans.max_seats`. NULL is unlimited, leaving only the request bound. */
  maxSeats: number | null;
  order: CheckoutOrder | null;
  /** Why the last submission produced no order. */
  notice: string | null;
};

const BILLING_COUNTRIES: { code: string; name: string }[] = [
  { code: "US", name: "United States" },
  { code: "IN", name: "India" },
  { code: "GB", name: "United Kingdom" },
  { code: "CA", name: "Canada" },
  { code: "AU", name: "Australia" },
  { code: "DE", name: "Germany" },
  { code: "FR", name: "France" },
  { code: "NL", name: "Netherlands" },
  { code: "SG", name: "Singapore" },
  { code: "JP", name: "Japan" },
  { code: "BR", name: "Brazil" },
  { code: "MX", name: "Mexico" },
  { code: "AE", name: "United Arab Emirates" },
  { code: "NZ", name: "New Zealand" },
  { code: "SE", name: "Sweden" },
  { code: "CH", name: "Switzerland" },
  { code: "IE", name: "Ireland" },
  { code: "PL", name: "Poland" },
  { code: "IT", name: "Italy" },
  { code: "ES", name: "Spain" },
];

/** Stands in for a total nobody has quoted yet. Deliberately not a currency
 *  amount: a placeholder that reads as money is a number the buyer will believe. */
const NO_TOTAL = "—";

function formatDate(d: Date): string {
  return d.toISOString().slice(0, 10);
}

function trialFirstChargeDate(): string {
  const d = new Date();
  d.setUTCDate(d.getUTCDate() + TRIAL_DAYS);
  return formatDate(d);
}

/** The catalog price of ONE seat. Safe to render from our own constants because
 *  it is not a charge — it is the sticker the gateway prices against. */
function unitPriceLabel(plan: CheckoutPlan): string {
  return `${formatUsd(plan.chargePrice)}/seat/year`;
}

function totalLabel(order: CheckoutOrder | null): string {
  return order?.total?.display ?? NO_TOTAL;
}

function gatewayLabel(provider: "paddle" | "razorpay"): string {
  return provider === "razorpay" ? "Razorpay" : "Paddle";
}

/** The highest count the stepper will offer: the plan's cap, or the request
 *  sanity bound when the plan is unlimited. */
export function seatCeiling(maxSeats: number | null): number {
  return maxSeats === null ? MAX_CHECKOUT_SEATS : Math.min(maxSeats, MAX_CHECKOUT_SEATS);
}

function billingCadence(plan: CheckoutPlan): string {
  if (plan.trial) {
    return `${TRIAL_DAYS}-day free trial, then ${unitPriceLabel(plan)}`;
  }
  return `Billed yearly · ${unitPriceLabel(plan)}`;
}

function billingDisclosure(plan: CheckoutPlan): string {
  if (plan.trial) {
    return `Your card won't be charged until ${trialFirstChargeDate()}. Cancel anytime before then to avoid the ${unitPriceLabel(plan)} charge. Subscription renews automatically unless canceled.`;
  }
  return `Renews automatically at ${unitPriceLabel(plan)}. Cancel anytime before your renewal date.`;
}

function checkoutCtaLabel(plan: CheckoutPlan): string {
  if (plan.trial) return `Start ${TRIAL_DAYS}-day free trial`;
  return "Confirm & checkout";
}

function totalNote(props: CheckoutPageProps): string {
  if (!props.order) return "Your total is quoted when you review the order.";
  const seats = props.order.seats;
  return `Quoted by ${gatewayLabel(props.order.session.provider)} for ${seats} seat${seats === 1 ? "" : "s"}.`;
}

/** Inline JSON for a `<script type="application/json">` block. `<` is escaped
 *  because the HTML parser ends that block at the first `</script`, wherever it
 *  appears — including inside a string the gateway chose. */
function jsonScript(value: unknown): string {
  return JSON.stringify(value).replace(/</g, "\\u003c");
}

/** What shows behind the dialog, and alone while the gateway's own overlay is up. */
function SelectedPlan({ plan }: { plan: CheckoutPlan }) {
  return (
    <>
      <PageHead title="Subscription">
        Upgrade to {plan.label} to give everyone on your team full remote access and up to{" "}
        {plan.workerLimit} machines of their own.
      </PageHead>
      <Section title="Selected plan" lead={billingCadence(plan)}>
        <Panel>
          <Metrics>
            <Metric label="Plan" value={plan.label} minor />
            <Metric label="Machines per seat" value={`up to ${plan.workerLimit}`} minor />
            <Metric label="Per seat" value={formatUsd(plan.chargePrice)} minor />
          </Metrics>
        </Panel>
      </Section>
    </>
  );
}

export function CheckoutPage(props: CheckoutPageProps) {
  const plan = props.plan;
  const due = totalLabel(props.order);
  const ceiling = seatCeiling(props.maxSeats);
  const wizardData = jsonScript({
    email: props.user.email ?? "",
    plan,
    detectedCountry: props.detectedCountry,
    gateway: props.gateway,
    readiness: props.readiness,
    seats: props.seats,
    maxSeats: ceiling,
    /** Null until an order exists; a stepper away from it means the total on
     *  screen belongs to a transaction the buyer no longer wants. */
    orderSeats: props.order?.seats ?? null,
  });

  return (
    <Layout title="Subscription" user={props.user} contentWidth="page">
      <SelectedPlan plan={plan} />

      <Modal
        id="checkout-modal"
        title="Billing"
        closeHref="/pricing"
        describedBy={props.notice ? "checkout-notice" : undefined}
        actions={
          <>
            <p id="checkout-due" class="ab-modal__total">
              Due today <strong id="footer-due">{due}</strong>
            </p>
            <Button
              type="button"
              id="btn-pay"
              aria-describedby="checkout-due"
              arrow
              autofocus={props.order !== null}
              // No order means no transaction to open and no quoted total. The
              // button that spends money stays shut until both exist.
              disabled={!props.checkoutAvailable || !props.order}
            >
              {checkoutCtaLabel(plan)}
            </Button>
          </>
        }
      >
        {props.notice && (
          <InlineNotification kind="warning" id="checkout-notice">
            {props.notice}
          </InlineNotification>
        )}

        {!props.checkoutAvailable && (
          <InlineNotification kind="warning" standing>
            {props.isDev ? (
              <>
                Payment providers are not configured. Set billing secrets in{" "}
                <Code>web/.env</Code> and plan/price IDs in{" "}
                <Code>web/src/config/billing.ts</Code>.
              </>
            ) : (
              <>
                Checkout is temporarily unavailable. Contact{" "}
                <TextLink href="mailto:support@antgrid.dev">support@antgrid.dev</TextLink>.
              </>
            )}
          </InlineNotification>
        )}

        <div class="ab-modal__columns">
          <section class="ab-modal__group" aria-labelledby="checkout-address">
            <h3 id="checkout-address" class="ab-modal__heading">
              Billing address
            </h3>
            <Select
              id="billing-country"
              label="Country"
              helper="Used for tax calculation and invoicing"
              problem="Select your country."
              autofocus={props.order === null}
              options={[
                { value: "", label: "Select your country…" },
                ...BILLING_COUNTRIES.map((c) => ({
                  value: c.code,
                  label: c.name,
                  selected: c.code === (props.detectedCountry ?? ""),
                })),
              ]}
            />
            <span id="gateway-label" hidden>
              {gatewayLabel(props.order?.session.provider ?? props.gateway)}
            </span>
          </section>

          <section class="ab-modal__group" aria-labelledby="checkout-order">
            <h3 id="checkout-order" class="ab-modal__heading">
              Your order
            </h3>
            <div>
              <p>{plan.label}</p>
              <p class="ab-modal__meta">{billingCadence(plan)}</p>
              {plan.discountLabel && <p class="ab-modal__meta">{plan.discountLabel}</p>}
            </div>

            {/* Submitting this form is what creates the transaction, and the
                total below is read off that same response. The +/- buttons
                are deliberately not submits: one gateway object per click
                would litter the merchant account with abandoned orders. The
                plan rides in the query string rather than a hidden field
                because the handler must know which page to re-render before
                it may read the body, and a throttled request never does. */}
            <form
              method="post"
              action={`/ui/checkout/seats?planId=${encodeURIComponent(plan.id)}`}
              id="seat-form"
              class="ab-form"
            >
              {/* The country control lives in the section beside this one, so
                  it is mirrored here — the form must still carry a country
                  with scripting off. */}
              <input
                type="hidden"
                name="country"
                id="seat-country"
                value={props.detectedCountry ?? ""}
              />
              <NumberField
                id="seats-input"
                label="Seats"
                helper={
                  props.maxSeats === null
                    ? "Add as many seats as you need."
                    : `Up to ${props.maxSeats} seat${props.maxSeats === 1 ? "" : "s"} on this plan.`
                }
                decrement={{ id: "seats-dec", label: "One fewer seat" }}
                increment={{ id: "seats-inc", label: "One more seat" }}
                name="seats"
                inputmode="numeric"
                min="1"
                max={String(ceiling)}
                step="1"
                value={String(props.seats)}
              />
              <Button id="btn-review" kind="tertiary" full disabled={!props.checkoutAvailable}>
                {props.order ? "Update total" : "Review order"}
              </Button>
            </form>

            <Facts
              rows={[
                ["Machines per seat", `up to ${plan.workerLimit}`],
                ["Due today", <strong id="summary-due">{due}</strong>],
              ]}
            />
            <div class="ab-modal__notes">
              {/* Announced, because changing the seats withdraws the total. */}
              <p id="summary-total-note" class="ab-modal__meta" role="status">
                {totalNote(props)}
              </p>
              <p class="ab-modal__meta">{billingDisclosure(plan)}</p>
            </div>
          </section>
        </div>

        {/* Two, since a closed window is not a failure. The script fills one. */}
        <InlineNotification kind="info" id="checkout-closed" hidden>
          <span id="checkout-closed-text" />
        </InlineNotification>
        <InlineNotification kind="error" id="checkout-failed" hidden>
          <span id="checkout-failed-text" />
        </InlineNotification>
        <Button type="button" id="checkout-retry" kind="tertiary" hidden>
          Retry payment
        </Button>
      </Modal>

      <script
        type="application/json"
        id="checkout-wizard-data"
        dangerouslySetInnerHTML={{ __html: wizardData }}
      />
      {props.order && (
        <script
          type="application/json"
          id="checkout-session-data"
          dangerouslySetInnerHTML={{ __html: jsonScript(props.order.session) }}
        />
      )}
      <script src={asset("checkout")} defer />
    </Layout>
  );
}
