// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { Code, Metric, Metrics, Muted, PageHead, Panel, Section, WideTable } from "./carbon.js";
import { Layout, type LayoutUser } from "./layout.js";
import type { ConnectionSummary } from "../relay/push.js";
import { fmtAge } from "./format.js";
import { Notice, RelayUnreachable } from "./notice.js";
import { OperatorNav } from "./operator-nav.js";
import { baseSlotDeviceId } from "antgrid-wire";

function RelativeTime({ timestamp, now }: { timestamp: number; now: number }) {
  const iso = new Date(timestamp).toISOString();
  return (
    <time datetime={iso} class="ab-time">
      <span>{fmtAge(timestamp, now)} ago</span>
      <Muted>{iso.slice(0, 10)} {iso.slice(11, -1)} UTC</Muted>
    </time>
  );
}

export function ConnectionsPage(props: {
  user: LayoutUser;
  connections: ConnectionSummary[] | null;
  now: number;
}) {
  const { user, connections, now } = props;
  const devices = new Map(connections?.map((connection) => [baseSlotDeviceId(connection.deviceId), connection.deviceType]));
  const count = (type: ConnectionSummary["deviceType"]) =>
    [...devices.values()].filter((deviceType) => deviceType === type).length.toLocaleString("en-US");
  return (
    <Layout title="Relay connections" user={user} analytics={false} contentWidth="wide">
      <OperatorNav section="connections" />
      <PageHead title="Relay connections">
        Current relay presence. Devices can hold multiple connection slots; each slot appears below.
      </PageHead>

      {connections === null ? (
        <RelayUnreachable />
      ) : (
        <>
          <Panel>
            <Metrics>
              <Metric label="Live connection slots" value={connections.length.toLocaleString("en-US")} />
              <Metric label="Unique devices" value={devices.size.toLocaleString("en-US")} />
              <Metric label="Machines" value={count("agent")} />
              <Metric label="App devices" value={count("app")} />
            </Metrics>
          </Panel>
          {connections.length === 0 ? (
            <Notice text="No live connections." />
          ) : (
            <Section
              title="Live connection slots"
              lead="Times are relative to this snapshot."
            >
              <WideTable
                label="Live connection slots"
                columns={["Device / connection slot", "Device class", "Connected", "Last relay observation"]}
                rows={connections.map((c) => [
                  <Code>{c.deviceId}</Code>,
                  c.deviceType === "agent" ? "Machine" : "App device",
                  <RelativeTime timestamp={c.connectedAt} now={now} />,
                  <RelativeTime timestamp={c.lastSeen} now={now} />,
                ])}
                empty=""
              />
            </Section>
          )}
        </>
      )}
    </Layout>
  );
}
