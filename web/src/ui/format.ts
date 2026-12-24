// SPDX-FileCopyrightText: 2026 Radha AI Products
// SPDX-License-Identifier: LicenseRef-Elastic-2.0

/** Compact age string (e.g. "5s", "3m", "2h", "4d") from a ms timestamp. */
export function fmtAge(ts: number, now: number): string {
  const s = Math.max(0, Math.floor((now - ts) / 1000));
  if (s < 60) return `${s}s`;
  if (s < 3600) return `${Math.floor(s / 60)}m`;
  if (s < 86400) return `${Math.floor(s / 3600)}h`;
  return `${Math.floor(s / 86400)}d`;
}

/** Calendar day, UTC. */
export function formatDate(d: Date): string {
  return d.toISOString().slice(0, 10);
}

/** Day and minute, UTC, without naming the zone. */
export function formatMinute(d: Date): string {
  return d.toISOString().slice(0, 16).replace("T", " ");
}

// Held, because `toLocaleString` builds one per call and the operator tables
// format every cell.
const COUNT = new Intl.NumberFormat("en-US");

export function formatCount(n: number): string {
  return COUNT.format(n);
}
