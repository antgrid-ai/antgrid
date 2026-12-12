// SPDX-License-Identifier: MPL-2.0

/** Not "lead": `-c mcp_servers.<name>.*` merges with a user table of the same name,
 *  so a short name risks a collision. */
export const LEAD_MCP_SERVER = "antgrid_lead";

/** The only built-in tools a Lead may hold. */
export const LEAD_READ_TOOLS = ["Read", "Grep", "Glob"] as const;

/** Prefixes of `DriverCtx.lead.onReadOnlyViolation(detail)`. The bridge maps the prefix
 *  to its refusal code with leadViolationCode; the rest of the string is diagnostic. */
export const LEAD_VIOLATIONS = {
  configUnreadable: "config unreadable",
  configConflict: "config conflict",
  sandboxNotReadOnly: "sandbox not read-only",
  toolsMismatch: "tools mismatch",
} as const;
export type LeadViolationKind = keyof typeof LEAD_VIOLATIONS;

export function leadViolation(kind: LeadViolationKind, extra?: string): string {
  const prefix = LEAD_VIOLATIONS[kind];
  return extra ? `${prefix}: ${extra.slice(0, 300)}` : prefix;
}

export type LeadViolationCode = "LEAD_CONFIG_UNREADABLE" | "LEAD_CONFIG_CONFLICT" | "LEAD_SANDBOX_NOT_READ_ONLY";

/** Unknown details map to the strictest code. */
export function leadViolationCode(detail: string): LeadViolationCode {
  if (detail.startsWith(LEAD_VIOLATIONS.configUnreadable)) return "LEAD_CONFIG_UNREADABLE";
  if (detail.startsWith(LEAD_VIOLATIONS.configConflict)) return "LEAD_CONFIG_CONFLICT";
  return "LEAD_SANDBOX_NOT_READ_ONLY";
}
