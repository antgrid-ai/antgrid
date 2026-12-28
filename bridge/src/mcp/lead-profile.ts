import { Server } from "@modelcontextprotocol/sdk/server/index.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { CallToolRequestSchema, ListToolsRequestSchema } from "@modelcontextprotocol/sdk/types.js";
import { z } from "zod";
import { randomUUID } from "node:crypto";
import { Id, LEAD_TOOL_SPECS, ToolProof, isReadOnlyLeadTool, type LeadToolResult } from "../lead/contracts";
import { createLogger } from "../logger";
import { readApiPort, readSessionValue, readTerminalId } from "../session-env";

const log = createLogger({ level: "warn", destination: { write: (msg) => void process.stderr.write(msg) } });

const RETRY_DELAY_MS = 250;

type JsonNode = {
  type?: string;
  const?: unknown;
  minLength?: number;
  maxLength?: number;
  minItems?: number;
  maxItems?: number;
  minimum?: number;
  maximum?: number;
  properties?: Record<string, JsonNode>;
  items?: JsonNode;
  anyOf?: JsonNode[];
  oneOf?: JsonNode[];
  allOf?: JsonNode[];
};

/** One field as one union branch declares it; `limit` is empty when that branch leaves it unbounded. */
type Occurrence = { segments: string[]; limit: string; op: string };

/** What an object declares where another operation declares a list at the same path (`into`). */
const ONE_OBJECT = "one object";

const range = (min: number | undefined, max: number | undefined, unit: string): string => {
  if (min !== undefined && max !== undefined) return `${min} to ${max}${unit}`;
  if (max !== undefined) return `at most ${max}${unit}`;
  return min !== undefined ? `at least ${min}${unit}` : "";
};

function limitOf(node: JsonNode): string {
  if (node.type === "array") return range((node.minItems ?? 0) > 1 ? node.minItems : undefined, node.maxItems, " items");
  if (node.type === "object") return ONE_OBJECT;
  if (node.type === "string") {
    // An id is copied from Antgrid, never composed, so its length is not something a model can get wrong.
    if (node.minLength === 1 && node.maxLength === Id.maxLength) return "";
    return range((node.minLength ?? 0) > 1 ? node.minLength : undefined, node.maxLength, " characters");
  }
  const max = node.maximum !== undefined && node.maximum < Number.MAX_SAFE_INTEGER ? node.maximum : undefined;
  return range((node.minimum ?? 0) > 1 ? node.minimum : undefined, max, "");
}

function branchOp(node: JsonNode): string {
  const value = node.properties?.op?.const ?? node.properties?.kind?.const;
  return typeof value === "string" ? value : "";
}

function collectLimits(node: JsonNode, segments: string[], op: string, out: Occurrence[]): void {
  if (segments.length > 0 && ["object", "string", "array", "integer", "number"].includes(node.type ?? "")) {
    out.push({ segments, limit: limitOf(node), op });
  }
  for (const [key, child] of Object.entries(node.properties ?? {})) collectLimits(child, [...segments, key], op, out);
  if (node.items) collectLimits(node.items, [...segments.slice(0, -1), `${segments.at(-1) ?? ""}[]`], op, out);
  for (const branch of [...(node.anyOf ?? []), ...(node.oneOf ?? []), ...(node.allOf ?? [])]) {
    // The outermost discriminator names the operation; a nested one (a goal's proof kind) does not.
    collectLimits(branch, segments, op || branchOp(branch), out);
  }
}

/**
 * Models overrun a bound that only the JSON schema states, and the advertised schema states none, so every
 * description repeats them in words. A field is named by the shortest path tail that is true everywhere in the
 * tool, and a bound that differs between operations names the operations.
 */
export function limitsSentence(jsonSchema: unknown): string {
  const all: Occurrence[] = [];
  collectLimits(jsonSchema as JsonNode, [], "", all);
  const paths = new Map<string, { segments: string[]; limits: Map<string, Set<string>> }>();
  for (const { segments, limit, op } of all) {
    const path = segments.join(".");
    const entry = paths.get(path) ?? { segments, limits: new Map<string, Set<string>>() };
    paths.set(path, entry);
    entry.limits.set(limit, (entry.limits.get(limit) ?? new Set()).add(op));
  }
  const everyTailAgrees = (tail: string[], limit: string): boolean =>
    [...paths.values()]
      .filter((p) => tail.every((part, i) => p.segments[p.segments.length - tail.length + i] === part))
      .every((p) => p.limits.size === 1 && p.limits.has(limit));

  const shared = new Map<string, Set<string>>();
  const differing: string[] = [];
  for (const [path, { segments, limits }] of paths) {
    if (limits.size === 1) {
      const [limit] = limits.keys();
      if (!limit || limit === ONE_OBJECT) continue;
      let length = 1;
      while (length < segments.length && !everyTailAgrees(segments.slice(-length), limit)) length++;
      shared.set(limit, (shared.get(limit) ?? new Set()).add(segments.slice(-length).join(".")));
      continue;
    }
    const [usual, ...others] = [...limits].sort((a, b) => b[1].size - a[1].size);
    const exceptions = others.map(([limit, ops]) => `${[...ops].join(" and ")}: ${limit || "no limit"}`);
    differing.push(`${path} ${usual![0] || "unlimited"} (${exceptions.join("; ")})`);
  }
  const parts = [...[...shared].map(([limit, names]) => `${[...names].join(", ")} ${limit}`), ...differing];
  return parts.length === 0 ? "" : ` Limits: ${parts.join("; ")}.`;
}

/** Keywords the bridge enforces on every call anyway and the description states in words, so advertising them only costs context. */
const UNADVERTISED = new Set(["minLength", "maxLength", "minItems", "maxItems", "minimum", "maximum", "additionalProperties", "$schema"]);

function trimSchema(node: unknown): unknown {
  if (Array.isArray(node)) return node.map(trimSchema);
  if (node === null || typeof node !== "object") return node;
  return Object.fromEntries(
    Object.entries(node)
      .filter(([key]) => !UNADVERTISED.has(key))
      .map(([key, value]) => {
        // Keys under `properties` are field names, which may well be spelled like a keyword.
        if (key === "properties") {
          return [key, Object.fromEntries(Object.entries(value as object).map(([name, child]) => [name, trimSchema(child)]))];
        }
        return [key, ["items", "anyOf", "oneOf", "allOf"].includes(key) ? trimSchema(value) : value];
      }),
  );
}

export function advertisedInputSchema(input: z.ZodType): Record<string, unknown> {
  const schema = z.toJSONSchema(input, {
    // Input shape, so a field with a default is not advertised as required.
    io: "input",
    override: ({ zodSchema, jsonSchema }) => {
      if ((zodSchema as unknown) !== ToolProof) return;
      // Repeated in every goal of every tool, and the three branches differ only in `into`.
      delete jsonSchema.oneOf;
      Object.assign(jsonSchema, {
        type: "object",
        properties: {
          kind: { type: "string", enum: ToolProof.options.map((o) => o.shape.kind.value) },
          into: { type: "string", description: "Branch; required for merge." },
        },
        required: ["kind"],
      });
    },
  });
  // A union input (change_task) has no top-level type, and clients refuse a tool schema that is not an object.
  return { type: "object", ...(trimSchema(schema) as Record<string, unknown>) };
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
    description: spec.description + limitsSentence(z.toJSONSchema(spec.input, { io: "input" })),
    inputSchema: advertisedInputSchema(spec.input) as { type: "object" },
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
