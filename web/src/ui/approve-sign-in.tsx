// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { Button, Column, Facts, InlineNotification, Note } from "./carbon.js";
import { Layout } from "./layout.js";

export type ApproveSignInProps = {
  email: string;
  requesterUa: string | null;
  requesterIp: string | null;
  requestedAt: Date;
  pendingId: string;
  token: string;
  csrf?: string;
  error?: string | null;
};

function shortUa(ua: string | null): string {
  if (!ua) return "unknown device";
  // The Antgrid app sends `Antgrid/<version> (<os> <osVersion>)`; show it as-is.
  // osVersion itself can contain parens (Windows/macOS embed `(Build NNNNN)`),
  // so take the whole UA rather than trying to balance them.
  if (ua.startsWith("Antgrid/")) return ua.slice(0, 60);
  const m = ua.match(/(Chrome|Firefox|Safari|Edge)\/[\d.]+/);
  return m ? m[0] : ua.slice(0, 60);
}

export function ApproveSignInPage(p: ApproveSignInProps) {
  return (
    <Layout title="Review sign-in request" analytics={false}>
      <Column
        title="Approve sign-in"
        lead={<>Someone is trying to sign in to Antgrid as {p.email}.</>}
      >
        {p.error && <InlineNotification kind="error">{p.error}</InlineNotification>}
        <Facts
          rows={[
            ["Device", shortUa(p.requesterUa)],
            ["IP", p.requesterIp ?? "hidden"],
            ["Requested", `${p.requestedAt.toISOString().slice(0, 16).replace("T", " ")}Z`],
          ]}
        />
        <form
          method="post"
          action="/ui/login/approve"
          onsubmit="this.querySelector('button[type=submit]').disabled=true;this.querySelector('button[type=submit]').textContent='Approving…';"
        >
          <input type="hidden" name="csrf" value={p.csrf} />
          <input type="hidden" name="id" value={p.pendingId} />
          <input type="hidden" name="token" value={p.token} />
          <Button full>Approve sign-in</Button>
        </form>
        <Note>
          If this wasn't you, close this tab. The sign-in won't proceed without
          approval and the link expires in 10 minutes.
        </Note>
      </Column>
    </Layout>
  );
}
