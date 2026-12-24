// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import type { Child } from "hono/jsx";
import {
  Disclosure,
  Metric,
  Metrics,
  PageHead,
  Panel,
  Section as PageSection,
  TextLink,
  WideTable,
} from "./carbon.js";
import { Layout, type LayoutUser } from "./layout.js";
import type { LiveRelaySummary, UsageStats } from "../usage/stats.js";
import { RelayUnreachable } from "./notice.js";
import { OperatorNav } from "./operator-nav.js";

const n = (v: number) => v.toLocaleString("en-US");

function Kpi({ label, value, sub }: { label: string; value: number; sub?: string }) {
  return (
    <Metric label={label} value={n(value)}>
      {sub && <p class="ab-metric__note">{sub}</p>}
    </Metric>
  );
}

function KpiRow({ children }: { children: Child }) {
  return (
    <Panel>
      <Metrics>{children}</Metrics>
    </Panel>
  );
}

function Section({ title, note, definition, children }: { title: string; note?: string; definition?: string; children: Child }) {
  return (
    <PageSection title={title} lead={note}>
      {definition && (
        <Disclosure summary="How these counts work">
          <p>{definition}</p>
        </Disclosure>
      )}
      {children}
    </PageSection>
  );
}

export function StatsPage(props: { user: LayoutUser; stats: UsageStats; live: LiveRelaySummary | null }) {
  const { user, stats, live } = props;
  return (
    <Layout title="Usage" user={user} analytics={false} contentWidth="wide">
      <OperatorNav section="stats" />
      <PageHead title="Usage">
        Current relay presence, registered devices and retained usage history.{" "}
        <TextLink href="/internal/connections">Live connections</TextLink>
      </PageHead>

      <Section title="Relay now" note="Connected devices in the latest relay snapshot. Socket totals include individual connection slots.">
        {live === null ? (
          <RelayUnreachable />
        ) : (
          <KpiRow>
            <Kpi label="Machines" value={live.machines} />
            <Kpi label="Phones" value={live.phones} />
            <Kpi label="Desktop controllers" value={live.controllers} />
            <Kpi
              label="Sockets"
              value={live.sockets}
              sub={live.unknown ? `${n(live.unknown)} unregistered or revoked devices` : undefined}
            />
          </KpiRow>
        )}
      </Section>

      <Section title="User accounts" note="Signup totals and registered device reach.">
        <KpiRow>
          <Kpi label="Users" value={stats.users.total} sub={`${n(stats.waitlist)} on waitlist`} />
          <Kpi label="New · 24h" value={stats.users.new1d} />
          <Kpi label="New · 7d" value={stats.users.new7d} />
          <Kpi label="New · 30d" value={stats.users.new30d} />
          <Kpi label="With a phone" value={stats.reach.phone} />
          <Kpi label="With a machine" value={stats.reach.machine} />
          <Kpi label="Machine + phone" value={stats.reach.machineAndPhone} />
          <Kpi label="With a desktop controller" value={stats.reach.controller} />
        </KpiRow>
      </Section>

      <Section
        title="Daily activity"
        note="Daily active users and devices, plus peak and distinct relay presence. Days are UTC."
        definition="Active = heartbeated that UTC day or held by the relay at a 5-minute sample. Phones and machines heartbeat while running; desktop controllers never do, so they count only while the relay holds them. Apps are phones plus desktop controllers. Peak = most devices connected at one sample; Seen = distinct devices the relay held that day. History starts when the sampler was first deployed."
      >
        <WideTable
          label="Daily activity"
          columns={["Day", "Users", "Phones", "Machines", "Controllers", "Peak", "Peak apps", "Peak machines", "Seen apps", "Seen machines"]}
          rows={stats.history.map((h) => [
            h.day,
            h.activeUsers,
            h.activeMobileApps,
            h.activeAgents,
            h.activeDesktopApps,
            h.relayPeakTotal,
            h.relayPeakApps,
            h.relayPeakAgents,
            h.relaySeenApps,
            h.relaySeenAgents,
          ])}
          empty="No samples yet."
        />
      </Section>

      <Section
        title="Registered devices"
        note="Current unrevoked registrations, grouped by device class and platform."
        definition="Heartbeat columns never count desktop controllers, which do not heartbeat; use Daily activity for activity."
      >
        <WideTable
          label="Registered devices"
          columns={["Class", "Platform", "Devices", "Users", "Heartbeat 7d", "Heartbeat 30d"]}
          rows={stats.devices.map((d) => [d.class, d.platform, d.devices, d.users, d.heartbeat7d, d.heartbeat30d])}
          empty="No devices registered."
        />
      </Section>

      <Section title="Subscriptions" note="Retained subscription records grouped by tier, status and promotional grant.">
        <WideTable
          label="Subscriptions"
          columns={["Tier", "Status", "Grant", "Count"]}
          rows={stats.subscriptions.map((s) => [s.tier, s.status, s.promotional ? "promo" : "paid", s.count])}
          empty="No subscriptions."
        />
      </Section>

      <Section
        title="App installs"
        note="Anonymous app install counts by platform."
        definition="Client-reported, unauthenticated, install-scoped. Telemetry is opt-out and off in demo mode."
      >
        <WideTable
          label="App installs"
          columns={["Platform", "24h", "7d", "30d"]}
          rows={stats.installs.map((i) => [i.platform, i.d1, i.d7, i.d30])}
          empty="No analytics events in the last 30 days."
        />
      </Section>

      <Section title="App events · 7d">
        <WideTable
          label="App events · 7d"
          columns={["Event", "Events", "Installs"]}
          rows={stats.events7d.map((e) => [e.name, e.events, e.installs])}
          empty="No analytics events in the last 7 days."
        />
      </Section>

      <Section title="Signups by week">
        <WideTable
          label="Signups by week"
          columns={["Week of", "Signups"]}
          rows={stats.signupsByWeek.map((w) => [w.week, w.count])}
          empty="No signups in the last 12 weeks."
        />
      </Section>
    </Layout>
  );
}
