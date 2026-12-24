// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { TabNav } from "./carbon.js";

type OperatorSection = "users" | "accounts" | "stats" | "connections" | "auth";

const TABS: [OperatorSection, string][] = [
  ["users", "Users"],
  ["auth", "Authentication"],
  ["accounts", "Accounts"],
  ["stats", "Stats"],
  ["connections", "Connections"],
];

export function OperatorNav({ section }: { section: OperatorSection }) {
  return (
    <TabNav
      label="Operator pages"
      tabs={TABS.map(([key, label]) => ({
        href: `/internal/${key}`,
        label,
        current: key === section,
      }))}
    />
  );
}
