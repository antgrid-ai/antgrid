// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { raw } from "hono/html";
// Same import-the-master rule as wordmark.tsx: the header and the URL handed
// out for external brand use must not be able to drift.
import mark from "../../public/logo/antgrid-mark-full.svg" with { type: "text" };

// The four-agent mark, NOT antgrid-mark-transparent.svg, which carries the same
// art: that one adapts through `prefers-color-scheme`, which keys off the
// reader's OS rather than the page, and the page's scheme is the `data-theme`
// override when one is set -- an inlined copy would flip the wrong way for a
// reader who pinned the other.
//
// Its 36px (carbon.scss) against the wordmark's 28px is the kit's lockup proportion -- the mark box
// runs 4/3 of the type size -- and it is also the size the four agents need
// before they separate: measured against the two-chevron reduction on this
// header's own ground, 28px leaves them thin and crowding the target, 36px
// reads cleanly.
//
// aria-hidden because the wordmark beside it already names the link. The file
// carries role="img" aria-label="Antgrid" for standalone use; left as-is here it
// makes the home link announce "Antgrid Antgrid".
const SIZED = mark.replace(
  "<svg",
  '<svg aria-hidden="true" class="ab-mark"',
);

export function Mark() {
  return raw(SIZED);
}
