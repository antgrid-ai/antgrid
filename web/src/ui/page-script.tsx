// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { asset } from "./asset.js";

/** A page's own script. Always a module: Vite may move code that two entries
 *  share into a chunk, and an entry that imports one does not parse as a classic
 *  script. */
export function PageScript({ name }: { name: "htmx" | "checkout" | "dashboard" | "devices" | "team" | "waitlist" }) {
  return <script type="module" src={asset(name)} />;
}

/** What the server hands that script, read back by id. `<` is escaped because
 *  the HTML parser ends the block at the first `</script`, wherever it appears,
 *  including inside a string a payment gateway chose. */
export function PageData({ id, value }: { id: string; value: unknown }) {
  return (
    <script
      type="application/json"
      id={id}
      dangerouslySetInnerHTML={{ __html: JSON.stringify(value).replace(/</g, "\\u003c") }}
    />
  );
}
