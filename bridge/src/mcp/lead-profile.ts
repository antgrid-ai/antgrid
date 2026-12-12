import { Server } from "@modelcontextprotocol/sdk/server/index.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { CallToolRequestSchema, ListToolsRequestSchema } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { LEAD_TOOL_SPECS, type LeadToolResult } from "../lead/contracts";
import { readApiPort, readSessionValue, readTerminalId } from "../session-env";

/**
 * The `lead` profile of the `mcp` subcommand: the lead's tools and nothing
 * else. It forwards every call to the bridge's one choke point and validates
 * nothing itself, so the bounds live in a process the agent cannot edit.
 */
export async function postLeadTool(
  env: Record<string, string | undefined>,
  name: string,
  args: unknown,
  fetchImpl: typeof fetch = fetch,
): Promise<LeadToolResult> {
  const port = readApiPort(env);
  const terminalId = readTerminalId(env);
  const secret = readSessionValue(env, "ANTGRID_LEAD_SECRET");
  if (port === null || !terminalId || !secret) {
    return {
      ok: false,
      error: {
        code: "LEAD_NOT_OPEN",
        message: "The lead tools are not connected to this project. Ask the user to restart the lead.",
      },
    };
  }
  try {
    const url = `http://127.0.0.1:${port}/lead/tool?terminalId=${encodeURIComponent(terminalId)}`;
    const resp = await fetchImpl(url, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ secret, name, args }),
    });
    return (await resp.json()) as LeadToolResult;
  } catch {
    return {
      ok: false,
      error: { code: "INTERNAL", message: "The lead tools cannot reach Antgrid. Try again shortly." },
    };
  }
}

export function createLeadMcpServer(env: Record<string, string | undefined>, fetchImpl: typeof fetch): Server {
  const server = new Server({ name: "antgrid_lead", version: "0.1.0" }, { capabilities: { tools: {} } });
  const tools = LEAD_TOOL_SPECS.map((spec) => ({
    name: spec.name,
    description: spec.description,
    // A union input (change_task) has no top-level type, and clients refuse a tool schema that is not an object.
    inputSchema: { type: "object" as const, ...(z.toJSONSchema(spec.input) as Record<string, unknown>) },
  }));
  server.setRequestHandler(ListToolsRequestSchema, () => ({ tools }));
  server.setRequestHandler(CallToolRequestSchema, async (request) => {
    const result = await postLeadTool(env, request.params.name, request.params.arguments ?? {}, fetchImpl);
    return { content: [{ type: "text", text: JSON.stringify(result) }], isError: !result.ok };
  });
  return server;
}

export async function runLeadMcpStdioServer(
  env: Record<string, string | undefined> = process.env,
  fetchImpl: typeof fetch = fetch,
): Promise<void> {
  const server = createLeadMcpServer(env, fetchImpl);
  await server.connect(new StdioServerTransport());
}
