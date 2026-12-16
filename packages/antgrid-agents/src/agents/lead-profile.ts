// SPDX-License-Identifier: MPL-2.0

import { BUS_MCP_SERVER } from "./mcp-commands";

/** Not "lead": `-c mcp_servers.<name>.*` merges with a user table of the same name,
 *  so a short name risks a collision. */
export const LEAD_MCP_SERVER = "antgrid_lead";

/** Claude in Chrome's MCP server; a browser session reaches signed-in sites, so the Lead never gets it. */
export const CLAUDE_IN_CHROME_SERVER = "claude-in-chrome";

/** The built-in tools a Claude Lead holds. It looks and discusses; workers change code.
 *  ToolSearch is what lets Claude defer MCP tools: without it every tool of every server the user
 *  connected goes into each request in full, and a few large connectors fill the context on turn one. */
export function leadBuiltinTools(platform: NodeJS.Platform = process.platform): string[] {
  return ["Read", "Grep", "Glob", "Bash", ...(platform === "win32" ? ["PowerShell"] : []), "WebSearch", "WebFetch", "ToolSearch"];
}

/** Never asked about: read-only lookups. Every other call goes to the vendor's judgment, then to the user as a card. */
export const LEAD_NEVER_ASK_TOOLS = ["Read", "Grep", "Glob", "WebSearch", "ToolSearch"] as const;

/** Built-ins that change files or start other agents. The `tools` list leaves them out; the deny rule and
 *  the init check are the second and third walls. */
export const LEAD_FORBIDDEN_TOOLS = ["Edit", "Write", "MultiEdit", "NotebookEdit", "Agent", "Task"] as const;

/** Server-level deny rules, exact names: Claude matches the server segment of `mcp__<server>__<tool>`
 *  whole, so `mcp__antgrid` does not reach `antgrid_lead` or `antgrid-memory`. */
export const LEAD_DENIED_MCP_RULES = [`mcp__${BUS_MCP_SERVER}`, `mcp__${CLAUDE_IN_CHROME_SERVER}`] as const;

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
