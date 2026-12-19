import { toPosixPath } from "../launch-inject";
import { MEMORY_MCP_SERVER, MEMORY_PREAPPROVED_TOOLS } from "../../memory-guidance";
import { LEAD_MCP_SERVER } from "../lead-profile";
import { mcpCommands } from "../mcp-commands";
import type { DriverLeadProfile, LaunchAugmentation, McpInjectCtx } from "../types";

// Codex does NOT pass its own environment down to an MCP server — a probe
// spawned from `codex exec` saw 21 keys and none of ours — so the identity the
// server needs is forwarded by name rather than inherited. Values stay live and
// per-PTY, which is what keeps this override identical for every terminal.
// ANTGRID_MCP_PROFILE is set only for lead-made workers; Codex skips a listed
// variable that is unset.
const MCP_ENV_VARS = ["ANTGRID_API_PORT", "ANTGRID_TERMINAL_ID", "ANTGRID_RUN_ID", "ANTGRID_MCP_PROFILE"] as const;

/** The Lead's own server gets the Lead's identity and secret, never a run id. */
export const LEAD_MCP_ENV_VARS = ["ANTGRID_API_PORT", "ANTGRID_TERMINAL_ID", "ANTGRID_LEAD_SECRET", "ANTGRID_MCP_PROFILE"] as const;

const LEAD_TOOL_NAME = /^[a-z][a-z_]*$/;

/** The Memory server needs the caller's run id to resolve who is asking. */
const LEAD_MEMORY_ENV_VARS = ["ANTGRID_API_PORT", "ANTGRID_TERMINAL_ID", "ANTGRID_RUN_ID"] as const;

/** `-c mcp_servers.antgrid_lead.*` for the Codex Lead, rendered the way inject() renders
 *  the memory server, plus a per-tool approval so no Lead tool call prompts. The Memory server is
 *  added from `memory` when Memory is on; the session-bus server never is. */
export function codexLeadMcpArgs(mcp: DriverLeadProfile["mcp"], memory?: DriverLeadProfile["memory"]): string[] {
  // A name is spliced into a TOML key path.
  for (const name of mcp.toolNames) {
    if (!LEAD_TOOL_NAME.test(name)) throw new Error(`invalid lead tool name: ${name}`);
  }
  return [
    "-c", `mcp_servers.${LEAD_MCP_SERVER}.command=${JSON.stringify(toPosixPath(mcp.command.binary))}`,
    "-c", `mcp_servers.${LEAD_MCP_SERVER}.args=${JSON.stringify(mcp.command.preargs.map(toPosixPath))}`,
    "-c", `mcp_servers.${LEAD_MCP_SERVER}.env_vars=${JSON.stringify(LEAD_MCP_ENV_VARS)}`,
    ...mcp.toolNames.flatMap(t => ["-c", `mcp_servers.${LEAD_MCP_SERVER}.tools.${t}.approval_mode="approve"`]),
    ...(memory
      ? [
        "-c", `mcp_servers.${MEMORY_MCP_SERVER}.command=${JSON.stringify(toPosixPath(memory.command.binary))}`,
        "-c", `mcp_servers.${MEMORY_MCP_SERVER}.args=${JSON.stringify(memory.command.preargs.map(toPosixPath))}`,
        "-c", `mcp_servers.${MEMORY_MCP_SERVER}.env_vars=${JSON.stringify(LEAD_MEMORY_ENV_VARS)}`,
        ...MEMORY_PREAPPROVED_TOOLS.flatMap(tool => ["-c", `mcp_servers.${MEMORY_MCP_SERVER}.tools.${tool}.approval_mode="approve"`]),
      ]
      : []),
  ];
}

/**
 * `-c mcp_servers.antgrid.*`, which MERGES with the user's own servers rather
 * than replacing them. Values are rendered exactly the way the notify argv is:
 * forward slashes so the TOML parser never sees an escape, then `JSON.stringify`
 * — a valid TOML basic string for the command and a valid TOML array for the
 * rest. (`tomlBasicString` is for the hooks path, which hand-escapes a command
 * already rendered as a shell line.) None of these keys feeds a `hooks.*`
 * fingerprint, so every `trusted_hash` stays valid.
 */
export function inject(ctx: McpInjectCtx): LaunchAugmentation {
  return {
    args: mcpCommands(ctx).flatMap(([name, command]) => [
      "-c", `mcp_servers.${name}.command=${JSON.stringify(toPosixPath(command.binary))}`,
      "-c", `mcp_servers.${name}.args=${JSON.stringify(command.preargs.map(toPosixPath))}`,
      "-c", `mcp_servers.${name}.env_vars=${JSON.stringify(MCP_ENV_VARS)}`,
      // Only for the entry that has a transport: a per-tool key alone would
      // create a transport-less table and Codex would refuse to load its config.
      // Per tool, never `default_tools_approval_mode`, which would cover forget.
      ...(name === MEMORY_MCP_SERVER
        ? MEMORY_PREAPPROVED_TOOLS.flatMap(tool => ["-c", `mcp_servers.${name}.tools.${tool}.approval_mode="approve"`])
        : []),
    ]),
    env: {},
  };
}
