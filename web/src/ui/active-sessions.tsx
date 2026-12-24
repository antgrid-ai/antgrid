// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { InlineNotification, Cell, DataTable, Panel, RowHead, Section, TableRow } from "./carbon.js";
import type { UserSession } from "../services/sessions.js";
import { fmtAge } from "./format.js";

// No tier branch: remote control is included on Free, so every tier sees its
// own running machines. What tier buys is how many workers may run at once,
// and that meter lives on the dashboard card.
export function ActiveSessionsCard(props: {
  sessions: UserSession[] | null;
  now: number;
}) {
  const { sessions, now } = props;

  return (
    <Section
      title="Active sessions"
      lead={sessions ? `${sessions.length} connected` : undefined}
    >
      {sessions === null ? (
        <InlineNotification kind="error">Couldn't reach the relay.</InlineNotification>
      ) : sessions.length === 0 ? (
        <Panel>
          <p>No agents running remotely.</p>
        </Panel>
      ) : (
        <DataTable label="Active sessions" columns={["Device", "Connected"]}>
          {sessions.map((s) => (
            <TableRow>
              <RowHead>{s.displayName}</RowHead>
              <Cell column="Connected">{fmtAge(s.connectedAt, now)} ago</Cell>
            </TableRow>
          ))}
        </DataTable>
      )}
    </Section>
  );
}
