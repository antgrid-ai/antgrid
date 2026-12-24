// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { ActionLink, Button, InlineNotification, Metric, Metrics, PageHead, Panel, Section, Select, TextField, WideTable } from "./carbon.js";
import { Layout, type LayoutUser } from "./layout.js";
import { Origin, Timestamp } from "./operator-values.js";
import { OperatorNav } from "./operator-nav.js";
import {
  AUTH_PLATFORMS,
  AUTH_SURFACES,
  AuthReportQuery,
  type AuthReportFilter,
  type loadAuthReport,
} from "../models/auth-report.js";
import { OriginSchema } from "../auth/contracts.js";

function funnel(row: Awaited<ReturnType<typeof loadAuthReport>>["rows"][number]) {
  const origin = OriginSchema.parse(JSON.parse(row.origin));
  const stages = [`Accepted ${row.accepted}`];
  const mail = [`Queued ${row.queued}`, `Mail accepted ${row.mailAccepted}`, `Approval ${row.approved}`];
  if (origin.method === "magic_link") {
    stages.push(...mail);
    if (row.category === "signup") stages.push(`Created ${row.created}`);
  } else if (origin.method === "password" && row.category === "signup") {
    stages.push(`Created ${row.created}`, ...mail);
  } else if (["reset", "verification"].includes(origin.method)) {
    stages.push(...mail);
  } else if (row.category === "signup") {
    stages.push(`Created ${row.created}`);
  }
  stages.push(`Verified ${row.verified}`, `Session ${row.sessions}`, `Client use ${row.completed}`);
  return stages.join(" → ");
}

export function AuthReportPage({ user, filter, data }: { user: LayoutUser; filter: AuthReportFilter; data: Awaited<ReturnType<typeof loadAuthReport>> }) {
  const defaults = Object.entries(AuthReportQuery.parse({}));
  const filtered = defaults.some(([name, value]) => filter[name as keyof AuthReportFilter] !== value);
  const n = (value: number) => value.toLocaleString("en-US");
  return (
    <Layout title="Authentication funnels" user={user} analytics={false} contentWidth="wide">
      <OperatorNav section="auth" />
      <PageHead title="Authentication funnels">
        Server-confirmed requests. Completion means first authenticated client use within 24 hours. Screen views and email previews are excluded.
      </PageHead>
      <Panel>
        <Metrics>
          <Metric label="Verified users" value={n(data.verifiedUsers)} />
          <Metric label="Pending registrations" value={n(data.pendingUsers)} />
          <Metric label="Stale unverified" value={n(data.staleUsers)} />
          <Metric label="Unknown registration origin" value={n(data.unknownUsers)} />
        </Metrics>
      </Panel>
      <Section title="Email execution">
        {data.sendingPaused && (
          <InlineNotification kind="warning" standing>
            Paused: configuration requires attention
          </InlineNotification>
        )}
        <WideTable
          label="Email queue"
          columns={["State", "Emails", "Oldest", "Earliest expiry"]}
          rows={data.queue.map((queue) => [
            queue.state,
            queue._count,
            queue._min.createdAt ? <Timestamp value={queue._min.createdAt} /> : "—",
            queue._min.expiresAt ? <Timestamp value={queue._min.expiresAt} /> : "—",
          ])}
          empty="No queued email."
        />
        {data.recipientOutcomes.length > 0 && (
          <WideTable
            label="Recipient outcomes"
            columns={["Recipient outcome", "Count"]}
            rows={data.recipientOutcomes.map((event) => [event.kind, event._count])}
            empty=""
          />
        )}
      </Section>
      <Section title="Funnels">
        <form method="get" class="ab-filters">
          {Object.entries(filter).map(([name, value]) => {
            const field = { id: `filter-${name}`, name, label: name[0]!.toUpperCase() + name.slice(1) };
            const choices = name === "surface" ? AUTH_SURFACES : name === "platform" ? AUTH_PLATFORMS : null;
            return choices ? (
              <Select {...field} options={choices.map((c) => ({ value: c, label: c, selected: c === value }))} />
            ) : (
              <TextField {...field} value={value} type={name === "from" || name === "to" ? "date" : "text"} />
            );
          })}
          <Button>Filter</Button>
          {filtered && <ActionLink href="/internal/auth">Clear filters</ActionLink>}
        </form>
        <WideTable
          label="Funnels"
          columns={["Origin", "Journey", "Stage order", "Accepted", "Created", "Mail queued", "Mail accepted", "Approval", "Verified", "Session", "Complete / conversion", "Pending", "Stalled", "Later recovered", "Bounced", "Failed", "Mean completion"]}
          rows={data.rows.map((row) => [
            <Origin value={JSON.parse(row.origin)} />,
            row.category,
            <div class="ab-table__prose">{funnel(row)}</div>,
            row.accepted,
            row.created,
            row.queued,
            row.mailAccepted,
            row.approved,
            row.verified,
            row.sessions,
            `${row.completed} / ${Math.round((row.completed / row.accepted) * 100)}%`,
            row.pending,
            row.stalled,
            row.recovered,
            row.bounced,
            `${row.failures} ${Object.entries(row.failureCategories).map(([kind, count]) => `${kind}: ${count}`).join(", ")}`,
            row.seconds == null ? "—" : `${Math.round(row.seconds)}s`,
          ])}
          empty="No journeys match these filters."
        />
      </Section>
    </Layout>
  );
}
