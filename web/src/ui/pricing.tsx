// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { Layout, type LayoutUser } from "./layout.js";
import { asset } from "./asset.js";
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

function CheckIcon() {
  return (
    <svg
      class="w-4 h-4 shrink-0 text-primary mt-0.5"
      viewBox="0 0 16 16"
      fill="none"
      xmlns="http://www.w3.org/2000/svg"
    >
      <path
        d="M3 8.5l3 3 7-7"
        stroke="currentColor"
        stroke-width="1.5"
        stroke-linecap="round"
        stroke-linejoin="round"
      />
    </svg>
  );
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
    <ul class="mt-5 space-y-2.5">
      {items.map((item) => (
        <li class="flex items-start gap-2.5 text-sm text-muted">
          <CheckIcon />
          <span>
            {item
              .replace("{workers}", machines(workers))
              .replace("{seats}", seatCeilingLabel(maxSeats ?? null))}
          </span>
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
    <div class="mt-auto pt-6" data-waitlist-card>
      {/* `action` names the real endpoint, but the submit button ships DISABLED
          and the script enables it. Without that, a page whose script failed to
          load would do a native urlencoded POST, and the endpoint reads JSON —
          so the reader would be navigated off /pricing onto a raw error body. */}
      <form
        method="post"
        action={WAITLIST_ACTION}
        data-waitlist={WAITLIST_SOURCE}
        class="space-y-2"
      >
        <label class="sr-only" for={inputId}>
          Email
        </label>
        {/* Prefilled with the signed-in address: /pricing is behind the session
            gate, so asking for an address the page already knows reads as a
            form that wasn't paying attention. Still editable — a personal
            address is a fair answer to "tell me when this launches". */}
        <input
          type="email"
          id={inputId}
          name="email"
          required
          autocomplete="email"
          aria-describedby={statusId}
          value={email ?? ""}
          placeholder="you@example.com"
          class="input input-bordered font-mono w-full"
        />
        <button
          type="submit"
          data-waitlist-submit
          disabled
          class="btn btn-primary w-full"
        >
          Join the waitlist
        </button>
      </form>
      {/* Idle note, error and confirmation all land here, on the `min-h-10` the
          plan footers already reserve — so none of the three resizes the card. */}
      <p
        id={statusId}
        data-waitlist-status
        class="text-xs text-center mt-3 min-h-10 text-faint"
        role="status"
      >
        Founding pricing at launch.
      </p>
      <noscript>
        <p class="text-xs text-center text-faint">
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
    <Layout title="Pricing" user={props.user} section="pricing">
      {/* Headline and lede match PricingHeader.astro on the marketing site —
          this is the same three plans for the same reader, and "Simple, honest
          pricing" said nothing that the site's line does not say better. Keep
          them in lockstep. */}
      <div class="text-center mb-10">
        <h1 class="font-display text-3xl font-semibold tracking-[-0.026em]">
          Priced per person. Bring your own machines.
        </h1>
        <p class="text-sm text-muted mt-3 max-w-xl mx-auto leading-relaxed">
          Every plan includes encrypted remote control from your phone. Pro is
          billed per seat — one per person on your team — and every seat runs
          agents on machines of its own. No cloud sandboxes, no per-run
          metering.
        </p>
      </div>

      <div class="grid gap-6 md:grid-cols-2 mt-6">
        {/* The free plan row is excluded from listActivePlans, so its worker
            count comes from the same constant that seeds it. */}
        <FreeCard workers={FREE_WORKER_LIMIT} />
        {yearlyPlan && <ProYearlyCard plan={yearlyPlan} email={props.user.email} />}
      </div>

      {enterprisePlan && <EnterpriseCard plan={enterprisePlan} />}
      <script src={asset("waitlist")} defer />
    </Layout>
  );
}

function FreeCard({ workers }: { workers: number }) {
  return (
    <div class="card bg-panel h-full border border-edge">
      <div class="card-body flex flex-col h-full">
        <h2 class="font-display text-xl font-semibold tracking-[-0.02em]">Free</h2>

        <div class="mt-3 font-mono min-h-19">
          <span class="text-4xl font-bold">$0</span>
          <p class="text-xs text-muted2 mt-1.5">No card required.</p>
        </div>

        <FeatureList items={FREE_FEATURES} workers={workers} />

        <div class="mt-auto pt-6">
          <button type="button" class="btn btn-disabled w-full" disabled>
            Your plan
          </button>
          <p class="text-xs text-faint text-center mt-3 min-h-10">
            Included with every account.
          </p>
        </div>
      </div>
    </div>
  );
}

function ProYearlyCard({ plan, email }: { plan: PlanRow; email?: string | null }) {
  return (
    <div class="card bg-panel h-full border border-edge">
      <div class="card-body flex flex-col h-full">
        <h2 class="font-display text-xl font-semibold tracking-[-0.02em]">{plan.label}</h2>

        {/* No figure in this slot. Every account already holds the promotional
            Pro grant (ensureDefaultSubscription), so "free" is the true state
            today — and a number printed before the price is set is one launch
            would have to honour. */}
        <div class="mt-3 font-mono min-h-19">
          <span class="text-4xl font-bold">Free</span>
          <span class="text-sm text-muted2 ml-1">while in beta</span>
          <p class="text-xs text-muted2 mt-1.5">No card and no charge while the beta runs.</p>
        </div>

        <FeatureList
          items={PRO_YEARLY_FEATURES}
          workers={plan.workerLimit}
          maxSeats={plan.maxSeats}
        />

        <WaitlistCta email={email} id="waitlist-pro" />
      </div>
    </div>
  );
}

function EnterpriseCard({ plan }: { plan: PlanRow }) {
  return (
    <div class="card bg-panel border border-edge mt-6">
      <div class="card-body">
        <h2 class="font-display text-xl font-semibold tracking-[-0.02em]">{plan.label}</h2>
        <p class="text-sm text-muted mt-1.5">
          For teams that outgrow Pro's seat ceiling, or that need their own answers on
          sign-in and access. Sold by contract.
        </p>

        <FeatureList items={ENTERPRISE_FEATURES} workers={plan.workerLimit} />

        <div class="pt-6">
          {/* Not `w-full` like the Free/Pro buttons: those sit in a narrow
              column, this card is a full-width row and the same class made one
              mailto the widest object on the page. */}
          <a href={ENTERPRISE_MAILTO} class="btn btn-quiet">
            Talk to us
          </a>
        </div>
      </div>
    </div>
  );
}
