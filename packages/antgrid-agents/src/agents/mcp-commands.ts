import { MEMORY_MCP_SERVER } from "../memory-guidance";
import type { BridgeCommand } from "../hook-command";
import type { McpInjectCtx } from "./types";

/** The session-bus server. The Lead is never a bus peer, so its profile names this to keep it out. */
export const BUS_MCP_SERVER = "antgrid";

export function mcpCommands(ctx: McpInjectCtx): [string, BridgeCommand][] {
  return [
    [BUS_MCP_SERVER, ctx.mcpCommand],
    ...(ctx.memoryMcpCommand ? [[MEMORY_MCP_SERVER, ctx.memoryMcpCommand] as [string, BridgeCommand]] : []),
  ];
}
