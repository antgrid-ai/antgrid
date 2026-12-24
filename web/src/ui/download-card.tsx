// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { ButtonLink, ButtonRow, Section } from "./carbon.js";

// The marketing site is a separate deploy; these public URLs are the contract.
// Keep in lockstep with antgrid-site's src/config.ts links.download / links.getStarted.
const SITE_DOWNLOAD_URL = "https://antgrid.ai/download";
const SITE_GET_STARTED_URL = "https://antgrid.ai/get-started";

export function DownloadCard() {
  return (
    <Section
      title="Download the desktop app"
      lead="Your coding agents run inside the Antgrid desktop app on your computer. Install it and sign in with this account — your machine shows up here automatically, no pairing step."
    >
      <ButtonRow>
        <ButtonLink launch href={SITE_DOWNLOAD_URL} target="_blank" rel="noopener">
          Download
        </ButtonLink>
        <ButtonLink launch kind="tertiary" href={SITE_GET_STARTED_URL} target="_blank" rel="noopener">
          Setup guide
        </ButtonLink>
      </ButtonRow>
    </Section>
  );
}
