import { join } from "node:path";
import { materializeJson, NO_INJECTION } from "../launch-inject";
import { MEMORY_MCP_SERVER, MEMORY_PREAPPROVED_TOOLS } from "../../memory-guidance";
import { mcpCommands } from "../mcp-commands";
import type { LaunchAugmentation, McpInjectCtx } from "../types";

// Claude expands `${VAR}` in an MCP entry's `env` against its OWN environment
// at spawn time, so the port and terminal id stay symbolic here and one file
// serves every terminal on the machine. An unset variable can arrive as the
// literal `${…}`, which the server's numeric guard already reads as absent.
// The profile marker is set only for lead-made workers; elsewhere the server sees
// the literal and must compare exact values.
const MCP_ENV = {
  ANTGRID_API_PORT: "${ANTGRID_API_PORT}",
  ANTGRID_TERMINAL_ID: "${ANTGRID_TERMINAL_ID}",
  ANTGRID_RUN_ID: "${ANTGRID_RUN_ID}",
  ANTGRID_MCP_PROFILE: "${ANTGRID_MCP_PROFILE}",
} as const;

// Deliberately NOT under `<abDir>/plugin/claude`: `--plugin-dir` also loads a
// `.mcp.json` sitting in the plugin tree, and the server would then register
// twice — once as `antgrid`, once as `plugin:antgrid-session-namer:antgrid`.
function materializeClaudeMcpConfig(ctx: McpInjectCtx): string | null {
  const { abDir } = ctx;
  const configPath = join(abDir, "mcp", "claude.json");
  const config = {
    mcpServers: Object.fromEntries(mcpCommands(ctx).map(([name, command]) => [name, {
        type: "stdio",
        command: command.binary,
        args: [...command.preargs],
        env: MCP_ENV,
      }])),
  };
  return materializeJson("Claude MCP config", { [configPath]: config }) ? configPath : null;
}

// `--mcp-config` and never `--strict-mcp-config`: the strict form would drop
// every server the user configured for themselves.
//
// ONE token, `--mcp-config=<path>`, because the flag is VARIADIC: measured
// against the installed CLI, `--mcp-config cfg.json mcp list` reads `mcp` and
// `list` as two more config paths and dies, while `--mcp-config=cfg.json mcp
// list` loads the file and leaves the rest alone. A session's own args are
// folded in right after this pair (session-manager's shell line), so the
// separated form would hand the user's first word to us as a config path.
export function inject(ctx: McpInjectCtx): LaunchAugmentation {
  const configPath = materializeClaudeMcpConfig(ctx);
  if (!configPath) return NO_INJECTION;
  // One `=` token for the same variadic-flag reason as above. Emitted only for a
  // registered memory server; forget is not listed, so it keeps prompting.
  const preapproved = ctx.memoryMcpCommand
    ? [`--allowedTools=${MEMORY_PREAPPROVED_TOOLS.map(tool => `mcp__${MEMORY_MCP_SERVER}__${tool}`).join(",")}`]
    : [];
  return { args: [`--mcp-config=${configPath}`, ...preapproved], env: {} };
}
