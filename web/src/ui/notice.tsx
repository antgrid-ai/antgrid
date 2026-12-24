// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { InlineNotification } from "./carbon.js";

export function RelayUnreachable() {
  return (
    <InlineNotification kind="error" standing>
      Could not reach the relay. Check RELAY_INTERNAL_URL / secret.
    </InlineNotification>
  );
}
