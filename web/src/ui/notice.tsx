// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { InlineNotification, Panel } from "./carbon.js";

/** Stands in for content that is empty. */
export function Notice({ text }: { text: string }) {
  return (
    <Panel>
      <p>{text}</p>
    </Panel>
  );
}

export function RelayUnreachable() {
  return (
    <InlineNotification kind="error" standing>
      Could not reach the relay. Check RELAY_INTERNAL_URL / secret.
    </InlineNotification>
  );
}
