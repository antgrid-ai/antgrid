// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { expect, test } from "bun:test";
import { TeamPage } from "../../src/ui/team.js";

type Props = Parameters<typeof TeamPage>[0];

const joinedAt = new Date("2026-01-01T00:00:00Z");
const user = { id: "u1", email: "owner@example.com" };

const VIEWS: Record<string, Props["view"]> = {
  owner: {
    kind: "owner",
    seatsPurchased: 3,
    seatsUsed: 2,
    canLeave: true,
    invites: [],
    members: [
      { userId: "u1", email: "owner@example.com", role: "owner", joinedAt, isSelf: true, removable: false },
      { userId: "u2", email: "member@example.com", role: "member", joinedAt, isSelf: false, removable: true },
    ],
  },
  member: { kind: "member", ownerEmail: "owner@example.com", role: "member", canLeave: true },
};

// A form naming a dialog that is not on the page submits without asking.
test.each(Object.entries(VIEWS))("every guarded form on the %s page has its dialog", (kind, view) => {
  const html = String(TeamPage({ user, notice: null, hiddenTeamMembers: 0, view }));
  const asked = [...html.matchAll(/data-confirm="([^"]+)"/g)].map((m) => m[1]);
  expect(asked).toEqual(
    kind === "owner" ? ["remove-member-modal", "leave-team-modal"] : ["leave-team-modal"]
  );
  for (const id of asked) expect(html).toContain(`<dialog id="${id}"`);
});
