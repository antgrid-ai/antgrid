// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import type { Child } from "hono/jsx";
import { Layout, type LayoutUser } from "./layout.js";
import { PageScript } from "./page-script.js";
import { Button, ButtonLink, PageHead, Tag, TextField } from "./carbon.js";
import { FREE_WORKER_LIMIT } from "../billing/plans.js";
import type { PlanRow } from "../models/plan.js";

export type PricingPageProps = {
  user: LayoutUser;
  plans: PlanRow[];
};

/** The public waitlist endpoint (web/src/routes/waitlist.ts), which the
 *  marketing site posts to as well — same origin as this page, so a relative
 *  action reaches it. `source` is the bounded slug its schema expects, naming
 *  the surface that captured the signup; the marketing site's own card sends
 *  "pricing", so this one has to differ or the two surfaces are one row. */
const WAITLIST_ACTION = "/api/waitlist";
const WAITLIST_SOURCE = "app_pricing";

/** Sales address for the contract-only plan. */
const ENTERPRISE_MAILTO = "mailto:contact@radhaai.com";

const FREE_FEATURES = [
  "Run agents on {workers}",
  "1 seat — just you",
  "Remote control from your phone",
  "Unlimited terminal sessions",
  "File explorer & git viewer",
  "Browser preview tunneling",
  "End-to-end encrypted · zero-knowledge relay",
] as const;

const PRO_YEARLY_FEATURES = [
  "Run agents on up to {workers} — per person",
  "Invite your team, {seats}",
  "Unlimited terminal sessions",
  "File explorer & git viewer",
  "Browser preview tunneling",
  "End-to-end encrypted · zero-knowledge relay",
  "Priority support",
] as const;

const ENTERPRISE_FEATURES = [
  "Unlimited seats",
  "Run agents on up to {workers} — per person",
  // Roadmap, not shipped: the capability flags exist on the plan model but
  // nothing reads them yet. Keep in lockstep with the Enterprise strip on the
  // marketing site (antgrid-site's src/pages/pricing.astro) and support.md.
  "SSO, audit log & IP allowlist — on the roadmap",
  "Invoiced annually",
] as const;

/** The machine cap reads as a count in the middle of a sentence, so it has to
 *  agree with its noun — Free is 1, and "1 machines" is the kind of thing a
 *  buyer notices. */
function machines(n: number): string {
  return `${n} machine${n === 1 ? "" : "s"}`;
}

/** `maxSeats` is NULL for a plan sold by contract, which is how the catalog
 *  says unlimited. */
function seatCeilingLabel(maxSeats: number | null): string {
  if (maxSeats === null) return "unlimited seats";
  return `up to ${maxSeats} seat${maxSeats === 1 ? "" : "s"}`;
}

function FeatureList({
  items,
  workers,
  maxSeats,
}: {
  items: readonly string[];
  workers: number;
  maxSeats?: number | null;
}) {
  return (
    <ul class="ab-checks">
      {items.map((item) => (
        <li>
          {item
            .replace("{workers}", machines(workers))
            .replace("{seats}", seatCeilingLabel(maxSeats ?? null))}
        </li>
      ))}
    </ul>
  );
}

/** The founding-price capture, in the slot a plan's buy button will take back.
 *
 *  Every element the script touches is found by data attribute from the form
 *  outwards, so a second copy of this card binds its own controls rather than
 *  driving the first one's. */
function WaitlistCta({ email, id }: { email?: string | null; id: string }) {
  // Ids are per instance for the same reason the script's lookups are scoped to
  // the form: a second card on the page would otherwise duplicate them, and a
  // duplicate `for` focuses the FIRST card's input from the second card's label.
  const inputId = `${id}-email`;
  const statusId = `${id}-status`;
  return (
    <div class="ab-plan__action" data-waitlist-card>
      {/* `action` names the real endpoint, but the submit button ships DISABLED
          and the script enables it. Without that, a page whose script failed to
          load would do a native urlencoded POST, and the endpoint reads JSON —
          so the reader would be navigated off /pricing onto a raw error body. */}
      <form
        method="post"
        action={WAITLIST_ACTION}
        data-waitlist={WAITLIST_SOURCE}
        class="ab-form"
      >
        {/* Prefilled with the signed-in address: /pricing is behind the session
            gate, so asking for an address the page already knows reads as a
            form that wasn't paying attention. Still editable — a personal
            address is a fair answer to "tell me when this launches". */}
        <TextField
          id={inputId}
          label="Email"
          type="email"
          name="email"
          required
          autocomplete="email"
          aria-describedby={statusId}
          scriptedError
          value={email ?? ""}
          placeholder="you@example.com"
        />
        <Button full data-waitlist-submit disabled>
          Join the waitlist
        </Button>
      </form>
      {/* Idle note, error and confirmation all land here, in a height reserved
          for the longest of them, so none of the three resizes the card. */}
      <p id={statusId} data-waitlist-status class="ab-plan__note" role="status">
        Founding pricing at launch.
      </p>
      <noscript>
        <p class="ab-plan__note">
          Joining needs JavaScript. Turn it on, or email contact@radhaai.com with the
          subject “Founding pricing” and we will add you.
        </p>
      </noscript>
    </div>
  );
}

export function PricingPage(props: PricingPageProps) {
  const yearlyPlan = props.plans.find((p) => p.slug === "pro_yearly");
  const enterprisePlan = props.plans.find((p) => p.slug === "enterprise");

  return (
    <Layout title="Pricing" user={props.user} section="pricing" contentWidth="page">
      {/* Headline and lede match PricingHeader.astro on the marketing site —
          this is the same three plans for the same reader. Keep them in
          lockstep. */}
      <PageHead title="Priced per person. Bring your own machines.">
        Every plan includes encrypted remote control from your phone. Pro is
        billed per seat — one per person on your team — and every seat runs
        agents on machines of its own. No cloud sandboxes, no per-run
        metering.
      </PageHead>

      <div class="ab-plans">
        {/* The free plan row is excluded from listActivePlans, so its worker
            count comes from the same constant that seeds it. */}
        <FreeCard workers={FREE_WORKER_LIMIT} />
        {yearlyPlan && <ProYearlyCard plan={yearlyPlan} email={props.user.email} />}
        {enterprisePlan && <EnterpriseCard plan={enterprisePlan} />}
      </div>
      <PageScript name="waitlist" />
    </Layout>
  );
}

function Plan({
  title,
  tag,
  full,
  children,
}: {
  title: string;
  tag?: Child;
  /** Takes the whole row instead of standing beside another plan. */
  full?: boolean;
  children: Child;
}) {
  return (
    <section class={full ? "ab-plan ab-plan--full" : "ab-plan"}>
      <div class="ab-plan__head">
        <h2 class="ab-plan__title">{title}</h2>
        {tag}
      </div>
      {children}
    </section>
  );
}

function Price({ amount, term, note }: { amount: string; term?: string; note: string }) {
  return (
    <div class="ab-plan__price">
      <p>
        <strong>{amount}</strong>
        {term && <span> {term}</span>}
      </p>
      <p class="ab-plan__note">{note}</p>
    </div>
  );
}

function FreeCard({ workers }: { workers: number }) {
  return (
    <Plan title="Free" tag={<Tag>Your plan</Tag>}>
      <Price amount="$0" note="No card required." />
      <FeatureList items={FREE_FEATURES} workers={workers} />
      <p class="ab-plan__note">Included with every account.</p>
    </Plan>
  );
}

function ProYearlyCard({ plan, email }: { plan: PlanRow; email?: string | null }) {
  return (
    <Plan title={plan.label}>
      {/* No figure in this slot. Every account already holds the promotional
          Pro grant (ensureDefaultSubscription), so "free" is the true state
          today — and a number printed before the price is set is one launch
          would have to honour. */}
      <Price
        amount="Free"
        term="while in beta"
        note="No card and no charge while the beta runs."
      />
      <FeatureList
        items={PRO_YEARLY_FEATURES}
        workers={plan.workerLimit}
        maxSeats={plan.maxSeats}
      />
      <WaitlistCta email={email} id="waitlist-pro" />
    </Plan>
  );
}

function EnterpriseCard({ plan }: { plan: PlanRow }) {
  return (
    <Plan title={plan.label} full>
      <p class="ab-plan__lead">
        For teams that outgrow Pro's seat ceiling, or that need their own answers on
        sign-in and access. Sold by contract.
      </p>
      <FeatureList items={ENTERPRISE_FEATURES} workers={plan.workerLimit} />
      <div class="ab-plan__action">
        <ButtonLink href={ENTERPRISE_MAILTO} kind="tertiary">
          Talk to us
        </ButtonLink>
      </div>
    </Plan>
  );
}
