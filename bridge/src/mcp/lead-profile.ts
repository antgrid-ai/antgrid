import { Server } from "@modelcontextprotocol/sdk/server/index.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { CallToolRequestSchema, ListToolsRequestSchema } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { randomUUID } from "node:crypto";
import { LEAD_TOOL_SPECS, isReadOnlyLeadTool, type LeadToolResult } from "../lead/contracts";
import { createLogger } from "../logger";
import { readApiPort, readSessionValue, readTerminalId } from "../session-env";

const log = createLogger({ level: "warn", destination: { write: (msg) => void process.stderr.write(msg) } });

/** A short string is worth naming in the description because models skip the schema's maxLength; longer ones are not the kind of limit a model overruns. */
const LIMITED_STRING_MAX = 500;
const RETRY_DELAY_MS = 250;

type JsonNode = {
  type?: string;
  maxLength?: number;
  maxItems?: number;
  properties?: Record<string, JsonNode>;
  items?: JsonNode;
  anyOf?: JsonNode[];
  oneOf?: JsonNode[];
  allOf?: JsonNode[];
};

function collectLimits(node: JsonNode, path: string, out: Map<string, string>): void {
  const name = path.split(".").pop()?.replace(/\[\]$/, "") ?? "";
  const note = (text: string): void => {
    const prev = out.get(path);
    // A union repeats a field per branch; the tightest bound is the safe one to state.
    if (prev === undefined || Number(text.match(/\d+/)?.[0]) < Number(prev.match(/\d+/)?.[0])) out.set(path, text);
  };
  if (node.maxLength !== undefined && node.maxLength <= LIMITED_STRING_MAX && !/Ids?$/.test(name)) {
    note(`${path} at most ${node.maxLength} characters`);
  }
  if (node.maxItems !== undefined) note(`${path} at most ${node.maxItems} items`);
  for (const [key, child] of Object.entries(node.properties ?? {})) collectLimits(child, path ? `${path}.${key}` : key, out);
  if (node.items) collectLimits(node.items, `${path}[]`, out);
  for (const branch of [...(node.anyOf ?? []), ...(node.oneOf ?? []), ...(node.allOf ?? [])]) collectLimits(branch, path, out);
}

/** Models overrun a maxLength that only the JSON schema states, so every description repeats the short limits in words. */
export function limitsSentence(jsonSchema: unknown): string {
  const out = new Map<string, string>();
  collectLimits(jsonSchema as JsonNode, "", out);
  return out.size === 0 ? "" : ` Limits: ${[...out.values()].join("; ")}.`;
}

type Attempt =
  | { ok: true; result: LeadToolResult }
  | { ok: false; stage: "connect" | "response"; cause: string; status?: number };

/** Far above the slowest honest call (a worker start that creates a checkout takes a few seconds), and short
 *  enough that a read-only retry still fits inside Codex's own default 60-second MCP tool timeout. */
export const LEAD_TOOL_TIMEOUT_MS = 30_000;

async function attemptOnce(fetchImpl: typeof fetch, url: string, callId: string, payload: string): Promise<Attempt> {
  let resp: Response;
  try {
    resp = await fetchImpl(url, {
      method: "POST",
      headers: { "content-type": "application/json", "x-antgrid-lead-call": callId },
      body: payload,
      // Calls arrive in bursts after long idle gaps; a pooled socket the loopback peer has quietly dropped stalled the first one before headers.
      keepalive: false,
      signal: AbortSignal.timeout(LEAD_TOOL_TIMEOUT_MS),
    });
  } catch (err) {
    return { ok: false, stage: "connect", cause: causeOf(err) };
  }
  try {
    return { ok: true, result: (await resp.json()) as LeadToolResult };
  } catch (err) {
    return { ok: false, stage: "response", cause: causeOf(err), status: resp.status };
  }
}

function causeOf(err: unknown): string {
  if (!(err instanceof Error)) return typeof err;
  const code = (err as { code?: unknown }).code;
  return typeof code === "string" ? `${err.name} ${code}` : err.name;
}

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
        message: "The orchestrator's tools are not connected to this project. Ask the user to restart the orchestrator.",
      },
    };
  }
  const url = `http://127.0.0.1:${port}/lead/tool?terminalId=${encodeURIComponent(terminalId)}`;
  const payload = JSON.stringify({ secret, name, args });
  // One id for every attempt of a call, so the bridge's log shows which side of the hop a failure was on.
  const callId = randomUUID();
  let attempt = await attemptOnce(fetchImpl, url, callId, payload);
  // Only a read-only call is repeated, and only when no answer came back at all: a mutating call may already have been applied.
  if (!attempt.ok && isReadOnlyLeadTool(name)) {
    await new Promise((resolve) => setTimeout(resolve, RETRY_DELAY_MS));
    attempt = await attemptOnce(fetchImpl, url, callId, payload);
  }
  if (attempt.ok) return attempt.result;
  log.warn({ tool: name, callId, stage: attempt.stage, cause: attempt.cause, status: attempt.status }, "lead_tool_transport_failed");
  return {
    ok: false,
    error: {
      code: "INTERNAL",
      message: isReadOnlyLeadTool(name)
        ? "The orchestrator's tools cannot reach Antgrid. Try again shortly."
        : "Antgrid did not answer, so this may or may not have happened. Call get_state before trying again.",
      detail: { callId, stage: attempt.stage, cause: attempt.cause, ...(attempt.status !== undefined ? { status: attempt.status } : {}) },
    },
  };
}

export function createLeadMcpServer(env: Record<string, string | undefined>, fetchImpl: typeof fetch): Server {
  const server = new Server({ name: "antgrid_lead", version: "0.1.0" }, { capabilities: { tools: {} } });
  const tools = LEAD_TOOL_SPECS.map((spec) => ({
    name: spec.name,
    description: spec.description + limitsSentence(z.toJSONSchema(spec.input)),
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
