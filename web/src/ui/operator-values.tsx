// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

import { Muted } from "./carbon.js";
import { OriginSchema } from "../auth/contracts.js";

/** Full stored precision: these pages are read against logs. */
export function Timestamp({ value }: { value: Date | string | null | undefined }) {
  const iso = typeof value === "string" ? value : value?.toISOString();
  if (!iso) return <Muted>Unknown</Muted>;
  return (
    <time datetime={iso} title={iso} class="ab-time">
      <span>{iso.slice(0, 10)}</span>
      <Muted>{iso.slice(11, -1)} UTC</Muted>
    </time>
  );
}

/** Where an account or a sign-in started. Null when it predates recording
 *  or was cleared with the account. */
export function Origin({ value }: { value: unknown }) {
  const origin = OriginSchema.safeParse(value).data;
  if (!origin) return <Muted>Unknown</Muted>;
  const { surface, platform, method, version, quality } = origin;
  return <span>{[surface, platform, method, version, quality].filter(Boolean).join(" · ")}</span>;
}
