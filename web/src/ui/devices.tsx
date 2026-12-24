// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import {
  Button,
  Cell,
  DataTable,
  InlineNotification,
  Modal,
  PageHead,
  RowActions,
  RowHead,
  TableRow,
  Tag,
} from "./carbon.js";
import { Layout, type LayoutUser } from "./layout.js";
import { asset } from "./asset.js";
import { DownloadCard } from "./download-card.js";
import type { DeviceRow } from "../models/device.js";

export function DevicesPage(props: {
  user: LayoutUser;
  devices: DeviceRow[];
}) {
  return (
    <Layout title="Devices" user={props.user} section="devices" contentWidth="page">
      {/* Named for what the reader controls. The endpoint that creates the row
          was the old subtitle, and nobody signing in on a phone is looking for
          it — what they need to know is that a device lands here by itself and
          that revoking is how it leaves. */}
      <PageHead title="Devices">
        Every machine and phone signed in to your account. Each one appears
        here on its own the first time it connects; revoke a device to cut it
        off.
      </PageHead>
      <InlineNotification kind="success" id="revoke-device-done-box" hidden>
        <span id="revoke-device-done" />
      </InlineNotification>
      <DevicesTable devices={props.devices} />
      {props.devices.length > 0 && <RevokeDeviceModal />}
      {/* A module, because the bundle imports the chunk it shares with other pages. */}
      <script type="module" src={asset("devices")} />
    </Layout>
  );
}

/** One shared modal for every row — the row buttons carry the target in
 *  `data-revoke-*` and `entries/devices.ts` fills this in on open. Rendering a
 *  dialog per row would duplicate it once per device for no gain. */
function RevokeDeviceModal() {
  return (
    <Modal
      id="revoke-device-modal"
      title="Revoke device?"
      actions={
        <>
          <Button type="button" kind="secondary" data-revoke-dismiss autofocus>
            Cancel
          </Button>
          <Button type="button" kind="danger" id="revoke-device-confirm">
            Revoke
          </Button>
        </>
      }
    >
      <InlineNotification kind="error" id="revoke-device-error-box" hidden>
        <span id="revoke-device-error" />
      </InlineNotification>
      <p>
        <span id="revoke-device-name">This device</span> will be signed out and
        loses access to every machine on your account. Signing in again on that
        device registers it anew.
      </p>
      {/* Two installs on the same machine share a display name (the row is
          keyed by deviceId, not by name), so the name alone cannot tell the
          user which one they are about to cut off. */}
      <p id="revoke-device-meta" class="ab-modal__meta" />
    </Modal>
  );
}

export function DevicesTable({ devices }: { devices: DeviceRow[] }) {
  if (devices.length === 0) {
    // There is no pairing ceremony — the bridge is a headless child of the
    // desktop app, so the empty state points at the install, not a CLI.
    return <DownloadCard />;
  }
  return (
    <DataTable
      label="Devices"
      columns={["Name", "Kind", "Platform", "Last seen", ""]}
      bodyId="devices-tbody"
    >
      {devices.map((d) => (
        <DeviceRowView device={d} />
      ))}
    </DataTable>
  );
}

/** Both agent (bridge) and app (phone) devices call `/account/devices/me/heartbeat`
 *  (routes/agents.ts), so `lastSeenAt` applies uniformly — "—" just means this
 *  device hasn't checked in yet. */
function lastSeenLabel(device: DeviceRow): string {
  if (!device.lastSeenAt) return "—";
  return new Date(device.lastSeenAt).toISOString().slice(0, 16).replace("T", " ");
}

export function DeviceRowView({ device }: { device: DeviceRow }) {
  return (
    <TableRow id={`device-${device.id}`}>
      <RowHead>{device.displayName}</RowHead>
      <Cell column="Kind">
        {/* The one distinction in this table that costs money: an `agent` row is
            a machine counted against the plan's worker limit, an `app` row is
            not. Tinted accordingly rather than left uniform. */}
        <Tag tone={device.kind === "agent" ? "blue" : "gray"}>{device.kind}</Tag>
      </Cell>
      <Cell column="Platform">{device.platform}</Cell>
      <Cell column="Last seen">{lastSeenLabel(device)}</Cell>
      <RowActions>
        <Button
          type="button"
          kind="danger--ghost"
          aria-label={`Revoke ${device.displayName}`}
          data-revoke-url={`/ui/devices/${device.id}`}
          data-revoke-target={`#device-${device.id}`}
          data-revoke-name={device.displayName}
          data-revoke-meta={`${device.kind} · ${device.platform} · last seen ${lastSeenLabel(device)}`}
        >
          Revoke
        </Button>
      </RowActions>
    </TableRow>
  );
}
