// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import type { Child } from "hono/jsx";
import { baseSlotDeviceId } from "antgrid-wire";
import {
  ActionLink,
  Button,
  Checkbox,
  Code,
  Disclosure,
  Facts,
  Metric,
  Metrics,
  Muted,
  PageHead,
  Panel,
  Section as PageSection,
  Select,
  Stack,
  Tag,
  TextField,
  TextLink,
  WideTable,
} from "./carbon.js";
import { Layout, type LayoutUser } from "./layout.js";
import { OperatorNav } from "./operator-nav.js";
import { Notice } from "./notice.js";
import { Origin, Timestamp } from "./operator-values.js";
import { CellMeter } from "./cell-meter.js";
import type { ConnectionSummary } from "../relay/push.js";
import { isMobilePlatform } from "../models/device.js";
import type {
  UsersQuery, AccountsQuery, OperatorUserRow, OperatorAccountRow,
  OperatorUserDetail, OperatorAccountDetail, OperatorSubscription, OperatorDevice,
} from "../models/operator.js";

const ACTIVITY_NOTE = "Last observed activity is the latest retained device heartbeat or sign-in session update. Session observations can lag by a day or longer. Unknown means no retained observation. All timestamps are UTC.";
const HISTORY_NOTE = "Only retained records are shown. Repeated joins and billing updates can overwrite earlier states.";

/** A fact under its own small label, inside a cell that holds several. */
function Labelled({ label, children }: { label: string; children: Child }) {
  return (
    <div>
      <div class="ab-metric__label">{label}</div>
      {children}
    </div>
  );
}

function Section({ title, note, children }: { title: string; note?: string; children: Child }) {
  return (
    <PageSection title={title}>
      {note && (
        <Disclosure summary="How to read this section">
          <p>{note}</p>
        </Disclosure>
      )}
      {children}
    </PageSection>
  );
}

function UserLink({ user }: { user: { id: string; name: string; email: string } }) {
  return (
    <Stack>
      <TextLink href={`/internal/users/${encodeURIComponent(user.id)}`}>{user.name || user.email}</TextLink>
      {user.name && <Muted>{user.email}</Muted>}
    </Stack>
  );
}

function AccountLink({ id }: { id: string | null | undefined }) {
  if (!id) return <Muted>None</Muted>;
  return (
    <TextLink href={`/internal/accounts/${encodeURIComponent(id)}`}>
      <Code>{id}</Code>
    </TextLink>
  );
}

function Plan({ subscription }: { subscription: OperatorSubscription | null }) {
  if (!subscription) return <Muted>No active subscription</Muted>;
  return (
    <Stack>
      <span>{subscription.plan.label}</span>
      <div class="ab-tags">
        <Tag>{subscription.status}</Tag>
        <Tag>{subscription.tier}</Tag>
      </div>
    </Stack>
  );
}

function Source({ subscription }: { subscription: OperatorSubscription | null }) {
  if (!subscription) return <Muted>None</Muted>;
  const trial = subscription.plan.trial || subscription.tier === "trial" || subscription.trialStartedAt !== null || subscription.trialEndsAt !== null;
  return <span>{subscription.provider ?? "No provider"}{subscription.promotional ? " · Promotional" : ""}{trial ? " · Trial" : ""}</span>;
}

function Credentials({ credentials }: { credentials: OperatorUserRow["credentials"] }) {
  const providers = [...new Set(credentials.filter((c) => c.providerId !== "credential").map((c) => c.providerId))];
  const password = credentials.some((c) => c.providerId === "credential");
  return (
    <Stack>
      {(providers.length > 0 || password) && (
        <div class="ab-tags">
          {providers.map((provider) => <Tag>OAuth: {provider}</Tag>)}
          {password && <Tag>Password</Tag>}
        </div>
      )}
      {!providers.length && !password && <Muted>No linked credentials</Muted>}
      <Muted>Email link available</Muted>
    </Stack>
  );
}

function DeviceCounts({ row }: { row: OperatorUserRow }) {
  return (
    <Stack>
      <span>{row.machines} <Muted>machines</Muted></span>
      <span>{row.phones} <Muted>phones</Muted></span>
      <span>{row.desktopControllers} <Muted>desktop controllers</Muted></span>
    </Stack>
  );
}

function Observations({ row }: { row: { activeSessions: number; lastObservedActivityIso: string | null } }) {
  return (
    <Stack>
      <span>{row.activeSessions} <Muted>active sign-in sessions</Muted></span>
      <Labelled label="Last observed activity"><Timestamp value={row.lastObservedActivityIso} /></Labelled>
    </Stack>
  );
}

function DeletedTag() {
  return <Tag tone="red">Retained deleted record</Tag>;
}

function Deleted({ deletedAt }: { deletedAt: Date | null }) {
  return deletedAt ? <Stack><DeletedTag /><Timestamp value={deletedAt} /></Stack> : <span>Not deleted</span>;
}

function pageHref(path: string, query: UsersQuery | AccountsQuery, page: number) {
  const params = new URLSearchParams({ page: String(page) });
  if (query.search) params.set("search", query.search);
  if (query.includeDeleted) params.set("includeDeleted", "true");
  if ("sort" in query) params.set("sort", query.sort);
  if ("teamsOnly" in query && query.teamsOnly) params.set("teamsOnly", "true");
  if ("paidOnly" in query && query.paidOnly) params.set("paidOnly", "true");
  return `${path}?${params}`;
}

function Pagination({ path, query, total }: { path: string; query: UsersQuery | AccountsQuery; total: number }) {
  if (total === 0) return null;
  const n = (value: number) => value.toLocaleString("en-US");
  const first = (query.page - 1) * 50 + 1;
  const shown = first > total ? "None" : `${n(first)}–${n(Math.min(query.page * 50, total))}`;
  return (
    <nav aria-label="Pagination" class="ab-pagination">
      <span>{shown} of {n(total)} records · Page {n(query.page)} of {n(Math.ceil(total / 50))}</span>
      <div>
        {query.page > 1 && <ActionLink href={pageHref(path, query, query.page - 1)}>Previous</ActionLink>}
        {query.page * 50 < total && <ActionLink href={pageHref(path, query, query.page + 1)}>Next</ActionLink>}
      </div>
    </nav>
  );
}

function Filters({ query, accounts = false }: { query: UsersQuery | AccountsQuery; accounts?: boolean }) {
  const path = accounts ? "/internal/accounts" : "/internal/users";
  const filtered =
    query.search !== "" ||
    query.includeDeleted ||
    ("sort" in query && query.sort !== "newest") ||
    ("teamsOnly" in query && (query.teamsOnly || query.paidOnly));
  return (
    <form action={path} method="get" class="ab-filters">
      <TextField id="filter-search" label="Search name or email" type="search" name="search" value={query.search} />
      {"sort" in query && (
        <Select
          id="filter-sort"
          label="Sort"
          name="sort"
          options={[
            { value: "newest", label: "Newest signup", selected: query.sort === "newest" },
            { value: "activity", label: "Latest observed activity", selected: query.sort === "activity" },
          ]}
        />
      )}
      <Checkbox id="filter-deleted" label="Include deleted" name="includeDeleted" value="true" checked={query.includeDeleted} />
      {"teamsOnly" in query && <Checkbox id="filter-teams" label="Teams only" name="teamsOnly" value="true" checked={query.teamsOnly} />}
      {"paidOnly" in query && <Checkbox id="filter-paid" label="Paid only" name="paidOnly" value="true" checked={query.paidOnly} />}
      <Button>Apply filters</Button>
      {filtered && <ActionLink href={path}>Clear filters</ActionLink>}
    </form>
  );
}

export function OperatorUsersPage({ user, data, query }: {
  user: LayoutUser; data: { rows: OperatorUserRow[]; total: number }; query: UsersQuery;
}) {
  return (
    <Layout title="Operator users" user={user} analytics={false} contentWidth="wide">
      <OperatorNav section="users" />
      <PageHead title="Users">{data.total.toLocaleString("en-US")} matching users</PageHead>
      <Filters query={query} />
      <Disclosure summary="Definitions and limits">
        <p>{ACTIVITY_NOTE} Active sign-in sessions are unexpired Better-Auth sessions. Active devices are unrevoked registrations.</p>
      </Disclosure>
      <WideTable
        label="Users"
        columns={["User / signup", "Registration / activation origin", "Effective plan", "Active devices", "Sign-in methods", "Sessions / activity"]}
        rows={data.rows.map((row) => [
          <Stack>
            <UserLink user={row} />
            <div class="ab-tags">
              <Tag tone={row.emailVerified ? "gray" : "red"}>{row.emailVerified ? "Email verified" : "Email unverified"}</Tag>
              {row.deletedAt && <DeletedTag />}
            </div>
            <Labelled label="Signed up"><Timestamp value={row.createdAt} /></Labelled>
            {row.deletedAt && <Labelled label="Deleted"><Timestamp value={row.deletedAt} /></Labelled>}
          </Stack>,
          <Stack>
            <Labelled label="Registration"><Origin value={row.registrationOrigin} /></Labelled>
            <Labelled label="Activation">{!row.emailVerified && !row.activationOrigin && !row.deletedAt ? <Muted>Not activated</Muted> : <Origin value={row.activationOrigin} />}</Labelled>
          </Stack>,
          <Stack>
            <Plan subscription={row.subscription} />
            {row.billingAccountId && (
              <TextLink href={`/internal/accounts/${encodeURIComponent(row.billingAccountId)}`}>Billing account</TextLink>
            )}
          </Stack>,
          <DeviceCounts row={row} />,
          <Credentials credentials={row.credentials} />,
          <Observations row={row} />,
        ])}
        empty="No users match these filters on this page."
      />
      <Pagination path="/internal/users" query={query} total={data.total} />
    </Layout>
  );
}

export function OperatorAccountsPage({ user, data, query }: {
  user: LayoutUser; data: { rows: OperatorAccountRow[]; total: number }; query: AccountsQuery;
}) {
  return (
    <Layout title="Operator accounts" user={user} analytics={false} contentWidth="wide">
      <OperatorNav section="accounts" />
      <PageHead title="Accounts">
        {data.total.toLocaleString("en-US")} matching accounts. Device totals cover current billers. Limits apply per user.
      </PageHead>
      <Filters query={query} accounts />
      <Disclosure summary="Definitions and limits">
        <p>Newest creation first. Teams have more than one purchased seat on their effective active subscription. Paid excludes free, trial, promotional and dev grants; provider must be Paddle, Razorpay or manual. Device totals are informational; worker and app-device limits apply per user. Activity totals include only users currently billing against each account.</p>
        <p>{ACTIVITY_NOTE}</p>
      </Disclosure>
      <WideTable
        label="Accounts"
        columns={["Account / owner", "Subscription / billing", "Account seats", "Active machines", "Sessions / activity", "Created"]}
        rows={data.rows.map((row) => [
          <Stack>
            <TextLink href={`/internal/accounts/${encodeURIComponent(row.id)}`}>{row.owner.name || row.owner.email}</TextLink>
            <TextLink href={`/internal/users/${encodeURIComponent(row.owner.id)}`}>{row.owner.email}</TextLink>
            {row.deletedAt && <DeletedTag />}
          </Stack>,
          <Stack>
            <Plan subscription={row.subscription} />
            <Source subscription={row.subscription} />
            <span><Muted>Country:</Muted> {row.country ?? "Unknown"}</span>
            <span><Muted>Billing provider:</Muted> {row.billingProvider ?? "None"}</span>
          </Stack>,
          <Stack>
            <span>{row.occupiedSeats} / {row.subscription?.seats ?? "Unknown"}</span>
            <Muted>Occupied / purchased seats</Muted>
            <span>{row.pendingInvites} <Muted>outstanding invites</Muted></span>
          </Stack>,
          <Stack>
            <span>{row.machines}</span>
            <Muted>Informational total</Muted>
            <span><Muted>Worker limit per user:</Muted> {row.subscription?.workerLimit ?? "No active subscription"}</span>
          </Stack>,
          <Observations row={row} />,
          <Stack>
            <Timestamp value={row.createdAt} />
            {row.deletedAt && <Labelled label="Deleted"><Timestamp value={row.deletedAt} /></Labelled>}
          </Stack>,
        ])}
        empty="No accounts match these filters on this page."
      />
      <Pagination path="/internal/accounts" query={query} total={data.total} />
    </Layout>
  );
}

function Usage({ data }: { data: OperatorUserRow }) {
  if (!data.subscription) return <Notice text="No active subscription. No entitlement limits are available." />;
  return (
    <Panel>
      <Metrics>
        <CellMeter label="Active machines · per user" used={data.machines} limit={data.subscription.workerLimit} unit="machines" />
        <CellMeter label="Active app devices · per user" used={data.phones + data.desktopControllers} limit={data.subscription.appDeviceLimit} unit="app devices" />
      </Metrics>
    </Panel>
  );
}

function DeviceTable({ label = "Retained devices", devices, connections }: { label?: string; devices: OperatorDevice[]; connections?: ConnectionSummary[] | null }) {
  const relay = (device: OperatorDevice) => {
    if (!connections) return "Unavailable";
    return connections.some((c) => baseSlotDeviceId(c.deviceId) === device.deviceId && c.deviceType === device.kind)
      ? "Connected to relay"
      : "No relay connections";
  };
  return (
    <WideTable
      label={label}
      columns={["Device", "Class", "Platform", "Registered", "Last heartbeat", "Revoked", "Phone access · machine setting", ...(connections !== undefined ? ["Relay"] : [])]}
      rows={devices.map((device) => [
        <Stack>
          <span>{device.displayName}</span>
          <Code>{device.deviceId}</Code>
          {device.machineName && <Muted>{device.machineName}</Muted>}
        </Stack>,
        device.kind === "agent" ? "Machine" : isMobilePlatform(device.platform) ? "Phone" : "Desktop controller",
        device.platform,
        <Timestamp value={device.activatedAt} />,
        <Timestamp value={device.lastSeenAt} />,
        device.revokedAt ? <Timestamp value={device.revokedAt} /> : "Active",
        device.kind === "agent" ? (device.mobileAccessEnabled ? "Enabled" : "Disabled") : "—",
        ...(connections !== undefined ? [relay(device)] : []),
      ])}
      empty="No retained devices."
    />
  );
}

function connectedDevices(connections: ConnectionSummary[]) {
  const devices = new Map<string, ConnectionSummary>();
  for (const connection of connections) {
    const deviceId = baseSlotDeviceId(connection.deviceId);
    const key = `${connection.deviceType}:${deviceId}`;
    const previous = devices.get(key);
    devices.set(key, { ...connection, deviceId,
      connectedAt: Math.min(previous?.connectedAt ?? connection.connectedAt, connection.connectedAt),
      lastSeen: Math.max(previous?.lastSeen ?? connection.lastSeen, connection.lastSeen),
    });
  }
  return [...devices.values()];
}

export function OperatorUserPage({ user, data, connections, now = new Date() }: {
  user: LayoutUser; data: OperatorUserDetail; connections: ConnectionSummary[] | null; now?: Date;
}) {
  const slots = connections === null ? null : connectedDevices(connections);
  return (
    <Layout title={`User · ${data.email}`} user={user} analytics={false} contentWidth="wide">
      <OperatorNav section="users" />
      <BackLink href="/internal/users">All users</BackLink>
      <PageHead title={data.name || data.email}>{data.email}</PageHead>
      <Panel>
        <Metrics>
          <Metric label="Active machines" value={data.machines} />
          <Metric label="Phones" value={data.phones} />
          <Metric label="Desktop controllers" value={data.desktopControllers} />
          <Metric label="Active sign-in sessions" value={data.activeSessions} />
        </Metrics>
      </Panel>
      <Section title="Identity">
        <Facts
          rows={[
            ["User ID", <Code>{data.id}</Code>],
            ["Signup", <Timestamp value={data.createdAt} />],
            ["Verification", data.emailVerified ? "Email verified" : "Email unverified"],
            ["Deletion", <Deleted deletedAt={data.deletedAt} />],
          ]}
        />
      </Section>
      <Section title="Accounts">
        <WideTable
          label="Accounts"
          columns={["Relationship", "Account", "Owner"]}
          rows={[
            ["Owned personal account", <AccountLink id={data.ownedAccount?.id} />, data.ownedAccount ? <UserLink user={data.ownedAccount.user} /> : "None"],
            ["Current billing account", <AccountLink id={data.billingAccount?.id} />, data.billingAccount ? <UserLink user={data.billingAccount.user} /> : "None"],
          ]}
          empty=""
        />
      </Section>
      <Section title="Entitlement limits" note="Limits are the effective subscription snapshot and apply per user. Seats are account-wide.">
        <Stack>
          <Plan subscription={data.subscription} />
          {data.subscription && <span><Source subscription={data.subscription} /> · Purchased account seats: {data.subscription.seats}</span>}
        </Stack>
        <Usage data={data} />
      </Section>
      <Section title="Retained memberships" note={HISTORY_NOTE}>
        <WideTable
          label="Retained memberships"
          columns={["Account", "Owner", "Role", "Status", "Joined", "Ended"]}
          rows={data.memberships.map((m) => [
            <AccountLink id={m.accountId} />,
            <UserLink user={m.account.user} />,
            m.role,
            m.status,
            <Timestamp value={m.joinedAt} />,
            m.endedAt ? <Timestamp value={m.endedAt} /> : "—",
          ])}
          empty="No retained memberships."
        />
      </Section>
      <Section title="Retained devices" note="Revoked rows are included. Phone access is a setting on each machine, not a phone permission.">
        <DeviceTable devices={data.devices} connections={connections} />
      </Section>
      <Section title="Sign-in sessions and observed activity" note={ACTIVITY_NOTE}>
        <Observations row={data} />
        <WideTable
          label="Sign-in sessions"
          columns={["Session ID", "Created", "Last session update", "Expires", "Status"]}
          rows={data.sessions.map((s) => [
            <Code>{s.id}</Code>,
            <Timestamp value={s.createdAt} />,
            <Timestamp value={s.updatedAt} />,
            <Timestamp value={s.expiresAt} />,
            s.expiresAt.getTime() > now.getTime() ? "Active" : "Expired",
          ])}
          empty="No retained sign-in sessions."
        />
      </Section>
      <Section title="Relay connections">
        {slots === null ? (
          <Notice text="Unavailable" />
        ) : slots.length === 0 ? (
          <Notice text="No relay connections" />
        ) : (
          <>
            <p>Connected to relay</p>
            <p>{slots.length} unique connected devices · {slots.filter((c) => c.deviceType === "agent").length} machines · {slots.filter((c) => c.deviceType === "app").length} app devices. Duplicate connection slots count once.</p>
            <WideTable
              label="Relay connections"
              columns={["Device ID", "Type", "Connected", "Last relay observation"]}
              rows={slots.map((c) => [
                <Code>{c.deviceId}</Code>,
                c.deviceType,
                <Timestamp value={new Date(c.connectedAt)} />,
                <Timestamp value={new Date(c.lastSeen)} />,
              ])}
              empty=""
            />
          </>
        )}
      </Section>
      <Section title="Linked sign-in credentials" note="Provider rows describe linked credentials. Email-link sign-in is available independently of linked OAuth or password credentials.">
        <Credentials credentials={data.credentials} />
        <WideTable
          label="Linked sign-in credentials"
          columns={["Credential ID", "Method", "Linked", "Updated"]}
          rows={data.credentials.map((c) => [
            <Code>{c.id}</Code>,
            c.providerId === "credential" ? "Password" : `OAuth · ${c.providerId}`,
            <Timestamp value={c.createdAt} />,
            <Timestamp value={c.updatedAt} />,
          ])}
          empty="No linked OAuth or password credentials. Email-link sign-in remains available."
        />
      </Section>
      <Section title="Pending unexpired invitations matching email">
        <InviteTable invites={data.invites} now={now} />
      </Section>
      <Section title="Waitlist">
        <WideTable
          label="Waitlist"
          columns={["Email", "Source", "Joined"]}
          rows={data.waitlist ? [[data.waitlist.email, data.waitlist.source, <Timestamp value={data.waitlist.createdAt} />]] : []}
          empty="No waitlist entry."
        />
      </Section>
    </Layout>
  );
}

function BackLink({ href, children }: { href: string; children: Child }) {
  return (
    <div>
      <ActionLink href={href}>← {children}</ActionLink>
    </div>
  );
}

function InviteTable({ invites, now }: { invites: OperatorAccountDetail["invites"]; now: Date }) {
  return (
    <WideTable
      label="Invitations"
      columns={["Account", "Email", "Role", "Status", "Delivery / bounce", "Created", "Expires", "Resolved"]}
      rows={invites.map((i) => [
        <AccountLink id={i.accountId} />,
        i.email,
        i.role,
        i.status === "pending" && i.expiresAt <= now ? "Expired (retained pending record)" : i.status,
        i.deliveryStatus ?? "No bounce reported",
        <Timestamp value={i.createdAt} />,
        <Timestamp value={i.expiresAt} />,
        i.resolvedAt ? <Timestamp value={i.resolvedAt} /> : "—",
      ])}
      empty="No retained invitations."
    />
  );
}

function Members({ members, former = false }: { members: OperatorAccountDetail["members"]; former?: boolean }) {
  if (!members.length) return <Notice text={former ? "No retained former members." : "No users currently billing against this account."} />;
  return (
    <div>
      {members.map((member) => (
        <div class="ab-record">
          <div class="ab-record__head">
            <Stack>
              <h3>
                <TextLink href={`/internal/users/${encodeURIComponent(member.user.id)}`}>{member.user.name || member.user.email}</TextLink>
              </h3>
              {member.user.name && <Muted>{member.user.email}</Muted>}
            </Stack>
            <div class="ab-tags">
              <Tag>{member.role}</Tag>
              <Tag>{member.status}</Tag>
              {member.user.deletedAt && <DeletedTag />}
            </div>
          </div>
          <div class="ab-record__facts">
            {member.retainedMembership ? (
              <>
                <Labelled label="Joined"><Timestamp value={member.joinedAt} /></Labelled>
                {member.endedAt && <Labelled label="Ended"><Timestamp value={member.endedAt} /></Labelled>}
              </>
            ) : (
              <Muted>No retained membership; bills through account ownership</Muted>
            )}
            <Labelled label="Current billing account"><AccountLink id={member.user.billingAccountId} /></Labelled>
            <Observations row={member.user} />
            {member.user.deletedAt && <Labelled label="Deleted"><Timestamp value={member.user.deletedAt} /></Labelled>}
          </div>
          <Usage data={member.user} />
          <DeviceTable label={`Retained devices of ${member.user.email}`} devices={member.user.devices} />
        </div>
      ))}
    </div>
  );
}

export function OperatorAccountPage({ user, data, now = new Date() }: { user: LayoutUser; data: OperatorAccountDetail; now?: Date }) {
  const current = data.members.filter((m) => m.currentBilling);
  const former = data.members.filter((m) => m.retainedMembership && (!m.currentBilling || m.status !== "active"));
  return (
    <Layout title={`Account · ${data.id}`} user={user} analytics={false} contentWidth="wide">
      <OperatorNav section="accounts" />
      <BackLink href="/internal/accounts">All accounts</BackLink>
      <PageHead title={data.owner.name || data.owner.email}>
        Account · <Code>{data.id}</Code>
      </PageHead>
      <Section title="Account and owner">
        <Facts
          rows={[
            ["Owner", <UserLink user={data.owner} />],
            ["Created", <Timestamp value={data.createdAt} />],
            ["Country", data.country ?? "Unknown"],
            ["Country source", data.countrySource ?? "Unknown"],
            ["Billing provider", data.billingProvider ?? "None"],
            ["Deletion", <Deleted deletedAt={data.deletedAt} />],
          ]}
        />
      </Section>
      <Section title="Current subscription and seat usage" note="Seats are account-wide. Occupied seats and outstanding unexpired invitations are shown separately. Worker and app-device limits apply to each user; account device totals are informational.">
        <Stack>
          <Plan subscription={data.subscription} />
          <Source subscription={data.subscription} />
        </Stack>
        <Panel>
          <Metrics>
            {data.subscription ? (
              <CellMeter label="Occupied seats" used={data.occupiedSeats} limit={data.subscription.seats} unit="seats" />
            ) : (
              <Metric label="Occupied seats" value={data.occupiedSeats}>
                <p class="ab-metric__note">Purchased seats: Unknown</p>
              </Metric>
            )}
            <Metric label="Outstanding unexpired invitations" value={data.pendingInvites} />
            <Metric label="Active machines · informational total" value={data.machines} />
            <Metric label="Phones" value={data.phones} />
            <Metric label="Desktop controllers" value={data.desktopControllers} />
            <Metric label="Active sign-in sessions" value={data.activeSessions} />
            <Metric label="Last observed activity" minor value={<Timestamp value={data.lastObservedActivityIso} />} />
          </Metrics>
        </Panel>
      </Section>
      <Section title="Current billing members" note={`Only these users contribute to the account's device, session and activity totals. ${ACTIVITY_NOTE}`}>
        <Members members={current} />
      </Section>
      <Section title="Retained former members" note={`Devices and activity below are current observations of these users, not activity attributable to their former membership. Only users also listed under current billing members contribute to current account totals. ${HISTORY_NOTE}`}>
        <Members members={former} former />
      </Section>
      <Section title="Retained invitations" note="Expired pending invitations are displayed as expired without changing the stored record. A missing bounce report is not delivery confirmation.">
        <InviteTable invites={data.invites} now={now} />
      </Section>
      <Section title="Retained subscriptions" note={HISTORY_NOTE}>
        <WideTable
          label="Retained subscriptions"
          columns={["Subscription / plan", "Status", "Source", "Seats", "Workers per user", "App devices per user", "Created", "Updated", "Period end", "Trial start / end", "Cancelled"]}
          rows={data.subscriptions.map((s) => [
            <Stack>
              <Code>{s.id}</Code>
              <span>{s.plan.label} · {s.tier}{data.subscription?.id === s.id ? " · Effective" : ""}</span>
            </Stack>,
            s.status,
            <Source subscription={s} />,
            s.seats,
            s.workerLimit,
            s.appDeviceLimit,
            <Timestamp value={s.createdAt} />,
            <Timestamp value={s.updatedAt} />,
            <Timestamp value={s.currentPeriodEnd} />,
            <Stack><Timestamp value={s.trialStartedAt} /><Timestamp value={s.trialEndsAt} /></Stack>,
            <Timestamp value={s.cancelledAt} />,
          ])}
          empty="No retained subscriptions."
        />
      </Section>
      <Section title="Billing customer IDs">
        <WideTable
          label="Billing customer IDs"
          columns={["Provider", "Customer ID"]}
          rows={data.billingCustomers.map((customer) => [customer.provider, <Code>{customer.providerCustomerId}</Code>])}
          empty="No billing customer records."
        />
      </Section>
    </Layout>
  );
}
