import { redirectLogsToStderr } from "../logger";

/**
 * The child half of MCP tool support: the bridge re-invoked by the agent it
 * launched, serving the Antgrid tools over stdio for the life of that agent.
 *
 * stdout is the JSON-RPC transport and nothing else may touch it, so the
 * logger is moved to stderr BEFORE the server module loads — a log line
 * emitted at import time would corrupt the very first frame.
 *
 * `ANTGRID_MCP_PROFILE=lead` serves the lead's tools instead of the Antgrid
 * ones; every other value, or none, keeps the Antgrid server.
 */
export async function runMcpCli(): Promise<void> {
  redirectLogsToStderr();
  if (process.env.ANTGRID_MCP_PROFILE === "lead") {
    const { runLeadMcpStdioServer } = await import("../mcp/lead-profile");
    await runLeadMcpStdioServer();
    return;
  }
  const { runMcpStdioServer } = await import("../mcp/server");
  await runMcpStdioServer();
}
