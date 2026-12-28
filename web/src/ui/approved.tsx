// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { Column } from "./carbon.js";
import { Layout } from "./layout.js";

export function ApprovedPage() {
  return (
    <Layout title="Sign-in approved">
      <Column
        title="Sign-in approved"
        lead="The other browser is being signed in. You can close this tab."
      />
    </Layout>
  );
}
