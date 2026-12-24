import { describe, expect, test } from "bun:test";
import { join } from "node:path";
import { z } from "zod";
import { LEAD_TOOL_SPECS, ToolProof } from "../../src/lead/contracts";
import { advertisedInputSchema, createLeadMcpServer, postLeadTool } from "../../src/mcp/lead-profile";

const ENV = { ANTGRID_API_PORT: "4321", ANTGRID_TERMINAL_ID: "lead-1", ANTGRID_LEAD_SECRET: "sec", ANTGRID_MCP_PROFILE: "lead" };

async function handlers(env: Record<string, string | undefined>, fetchImpl: typeof fetch) {
  const server = createLeadMcpServer(env, fetchImpl) as any;
  const map: Map<string, (req: any) => any> = server._requestHandlers;
  return {
    list: () => map.get("tools/list")!({ method: "tools/list", params: {} }),
    call: (name: string, args: unknown) => map.get("tools/call")!({ method: "tools/call", params: { name, arguments: args } }),
  };
}

describe("lead mcp profile", () => {
  test("lists every LEAD_TOOL_SPECS tool with a JSON schema", async () => {
    const h = await handlers(ENV, fetch);
    const { tools } = await h.list();
    expect(tools.map((t: { name: string }) => t.name)).toEqual(LEAD_TOOL_SPECS.map((s) => s.name));
    for (const [i, t] of tools.entries()) {
      expect(t.inputSchema).toEqual(advertisedInputSchema(LEAD_TOOL_SPECS[i]!.input));
      expect(t.inputSchema.type).toBe("object");
    }
  });

  test("wake_me lists a set-or-clear schema", async () => {
    const h = await handlers(ENV, fetch);
    const { tools } = await h.list();
    const wake = tools.find((t: { name: string }) => t.name === "wake_me");
    expect(wake).toBeDefined();
    const text = JSON.stringify(wake.inputSchema);
    expect(text).toContain('"set"');
    expect(text).toContain('"clear"');
  });

  test("posts secret, name and args to /lead/tool with the terminal id", async () => {
    const seen: { url: string; init: RequestInit }[] = [];
    const fake = (async (url: string, init: RequestInit) => {
      seen.push({ url, init });
      return Response.json({ ok: true, result: { n: 1 } });
    }) as unknown as typeof fetch;
    const h = await handlers(ENV, fake);
    const r = await h.call("get_state", { a: 1 });
    expect(seen).toHaveLength(1);
    expect(seen[0]!.url).toBe("http://127.0.0.1:4321/lead/tool?terminalId=lead-1");
    expect(seen[0]!.init.method).toBe("POST");
    expect((seen[0]!.init.headers as Record<string, string>)["content-type"]).toBe("application/json");
    expect(JSON.parse(seen[0]!.init.body as string)).toEqual({ secret: "sec", name: "get_state", args: { a: 1 } });
    expect(r.isError).toBe(false);
    expect(JSON.parse(r.content[0].text)).toEqual({ ok: true, result: { n: 1 } });
  });

  test("ok:false sets isError", async () => {
    const body = { ok: false, error: { code: "TASK_FULL", message: "full" } };
    const h = await handlers(ENV, (async () => Response.json(body, { status: 409 })) as unknown as typeof fetch);
    const r = await h.call("create_task", {});
    expect(r.isError).toBe(true);
    expect(JSON.parse(r.content[0].text)).toEqual(body);
  });

  test("a missing env value answers without fetching", async () => {
    let calls = 0;
    const fake = (async () => {
      calls++;
      return Response.json({});
    }) as unknown as typeof fetch;
    for (const drop of ["ANTGRID_API_PORT", "ANTGRID_TERMINAL_ID", "ANTGRID_LEAD_SECRET"]) {
      const r = await postLeadTool({ ...ENV, [drop]: undefined }, "get_state", {}, fake);
      expect(r.ok).toBe(false);
      if (!r.ok) expect(r.error.code).toBe("LEAD_NOT_OPEN");
    }
    expect(calls).toBe(0);
  });

  test("runMcpCli picks the lead profile only for ANTGRID_MCP_PROFILE=lead", async () => {
    const entry = join(import.meta.dir, "..", "..", "src", "index.ts");
    async function serverName(profile: string | undefined): Promise<string> {
      const env: Record<string, string | undefined> = { ...process.env, ANTGRID_API_PORT: "1", ANTGRID_TERMINAL_ID: "t" };
      if (profile === undefined) delete env.ANTGRID_MCP_PROFILE;
      else env.ANTGRID_MCP_PROFILE = profile;
      const proc = Bun.spawn([process.execPath, entry, "mcp"], { env: env as Record<string, string>, stdin: "pipe", stdout: "pipe", stderr: "ignore" });
      try {
        proc.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2024-11-05", capabilities: {}, clientInfo: { name: "t", version: "0" } } })}\n`);
        const reader = proc.stdout.getReader();
        let buf = "";
        const dec = new TextDecoder();
        while (!buf.includes("\n")) {
          const { value, done } = await reader.read();
          if (done) break;
          buf += dec.decode(value);
        }
        return JSON.parse(buf.split("\n")[0]!).result.serverInfo.name;
      } finally {
        proc.kill();
      }
    }
    expect(await serverName("lead")).toBe("antgrid_lead");
    expect(await serverName("lead-worker")).toBe("antgrid");
    expect(await serverName(undefined)).toBe("antgrid");
  }, 30_000);
});

describe("lead mcp limits and failures", () => {
  const sentence = (description: string) => description.slice(description.indexOf(" Limits: "));

  test("every tool with a short string or a counted list ends its description with a Limits sentence", async () => {
    const { tools } = await (await handlers(ENV, fetch)).list();
    const byName = (n: string) => tools.find((t: { name: string }) => t.name === n).description as string;
    expect(byName("mark_goal_done")).toContain("summary at most 60 characters");
    expect(byName("start_worker")).toContain("name at most 40 characters");
    expect(byName("create_task")).toContain("quote, fromQuote at most 500 characters");
    for (const t of tools) {
      expect(t.description.split(" Limits: ").length).toBeLessThanOrEqual(2);
      expect(t.description.endsWith(".")).toBe(true);
    }
  });

  test("a tool with only id fields gets no Limits sentence", async () => {
    const { tools } = await (await handlers(ENV, fetch)).list();
    for (const name of ["stop_worker", "withdraw_question"]) {
      expect(tools.find((t: { name: string }) => t.name === name).description).not.toContain("Limits:");
    }
  });

  test("a read-only call that fails in transit is repeated once with the same call id", async () => {
    const seen: Array<Record<string, string>> = [];
    let n = 0;
    const fake = (async (_url: string, init: RequestInit) => {
      seen.push(init.headers as Record<string, string>);
      if (++n === 1) throw Object.assign(new TypeError("fetch failed"), { code: "ECONNRESET" });
      return Response.json({ ok: true, result: { n } });
    }) as unknown as typeof fetch;
    for (const name of ["get_state", "read_agent_history"]) {
      seen.length = 0;
      n = 0;
      const r = await postLeadTool(ENV, name, {}, fake);
      expect(r).toEqual({ ok: true, result: { n: 2 } });
      expect(seen).toHaveLength(2);
      expect(seen[0]!["x-antgrid-lead-call"]).toMatch(/^[0-9a-f-]{36}$/);
      expect(seen[1]!["x-antgrid-lead-call"]).toBe(seen[0]!["x-antgrid-lead-call"]);
    }
  });

  test("a mutating call is never repeated and tells the Lead to call get_state", async () => {
    let calls = 0;
    const fake = (async () => {
      calls++;
      throw Object.assign(new TypeError("fetch failed"), { code: "ECONNRESET" });
    }) as unknown as typeof fetch;
    const r = await postLeadTool(ENV, "create_task", {}, fake);
    expect(calls).toBe(1);
    expect(r.ok).toBe(false);
    if (r.ok) return;
    expect(r.error.message).toBe("Antgrid did not answer, so this may or may not have happened. Call get_state before trying again.");
    expect(r.error.detail).toMatchObject({ stage: "connect", cause: "TypeError ECONNRESET" });
    expect(String(r.error.detail?.callId)).toMatch(/^[0-9a-f-]{36}$/);
  });

  test("a reply that is not JSON reports the response stage with its status", async () => {
    const fake = (async () => new Response("<html>", { status: 502 })) as unknown as typeof fetch;
    const r = await postLeadTool(ENV, "create_task", {}, fake);
    expect(r.ok).toBe(false);
    if (r.ok) return;
    expect(r.error.detail).toMatchObject({ stage: "response", status: 502 });
  });

  test("an ok:false answer is never repeated, even for a read tool", async () => {
    let calls = 0;
    const fake = (async () => {
      calls++;
      return Response.json({ ok: false, error: { code: "TASK_FULL", message: "full" } }, { status: 409 });
    }) as unknown as typeof fetch;
    const r = await postLeadTool(ENV, "get_state", {}, fake);
    expect(calls).toBe(1);
    expect(r.ok).toBe(false);
  });
});

type Schema = Record<string, any>;
const DROPPED = ["minLength", "maxLength", "minItems", "maxItems", "minimum", "maximum", "additionalProperties", "$schema"];

/** Every schema node, never the name map under `properties`, whose keys are field names. */
function nodes(node: Schema): Schema[] {
  const children = [
    ...Object.values<Schema>(node.properties ?? {}),
    ...(node.items ? [node.items] : []),
    ...(node.anyOf ?? []),
    ...(node.oneOf ?? []),
    ...(node.allOf ?? []),
  ];
  return [node, ...children.flatMap(nodes)];
}

describe("lead mcp advertised schemas", () => {
  const listed = async () => (await (await handlers(ENV, fetch)).list()).tools as Array<{ name: string; description: string; inputSchema: Schema }>;
  const tool = async (name: string) => (await listed()).find((t) => t.name === name)!;
  const ops = (schema: Schema): string[] => schema.oneOf.map((b: Schema) => b.properties.op.const);

  test("advertises no bound the description states and every tool stays an object schema", async () => {
    for (const t of await listed()) {
      expect(t.inputSchema.type).toBe("object");
      for (const node of nodes(t.inputSchema)) expect(Object.keys(node).filter((k) => DROPPED.includes(k))).toEqual([]);
    }
  });

  test("a field that is named like a keyword survives", () => {
    const schema = advertisedInputSchema(
      z.strictObject({ maximum: z.string().max(3), minItems: z.number().max(2), additionalProperties: z.strictObject({ $schema: z.string() }) }),
    ) as Schema;
    expect(Object.keys(schema.properties)).toEqual(["maximum", "minItems", "additionalProperties"]);
    expect(schema.properties.maximum).toEqual({ type: "string" });
    expect(schema.properties.minItems).toEqual({ type: "number" });
    expect(Object.keys(schema.properties.additionalProperties.properties)).toEqual(["$schema"]);
    expect(schema.required).toEqual(["maximum", "minItems", "additionalProperties"]);
  });

  test("keeps required lists and the operation unions, and requires no field that has a default", async () => {
    expect(ops((await tool("change_task")).inputSchema)).toEqual(["move", "pause", "resume", "cancel", "rename", "drop_goal"]);
    expect(ops((await tool("wake_me")).inputSchema)).toEqual(["set", "clear"]);
    const update = (await tool("update_todos")).inputSchema;
    const changes = update.properties.changes.items as Schema;
    expect(ops(changes)).toEqual(["move", "add_dep", "remove_dep", "reword", "change_scope", "split", "merge", "drop", "add", "suggest"]);
    expect(changes.oneOf[0].required).toEqual(["op", "taskId", "toPosition", "why"]);
    expect(update.required).toBeUndefined();
    expect((await tool("create_task")).inputSchema.required).toEqual(["title", "short", "areas", "userMessageIds", "goals"]);
  });

  test("advertises every goal proof as one object", async () => {
    const proofs = (await listed()).flatMap((t) => nodes(t.inputSchema)).flatMap((n) => (n.properties?.proof ? [n.properties.proof as Schema] : []));
    expect(proofs.length).toBeGreaterThan(5);
    for (const proof of proofs) {
      expect(proof.oneOf).toBeUndefined();
      expect(proof.required).toEqual(["kind"]);
      expect(proof.properties.kind.enum).toEqual(ToolProof.options.map((o) => o.shape.kind.value));
      expect(proof.properties.into.description).toContain("merge");
    }
  });

  test("states the limits of update_todos as its input schema enforces them", async () => {
    const { description } = await tool("update_todos");
    const input = LEAD_TOOL_SPECS.find((s) => s.name === "update_todos")!.input;
    const accepts = (change: object) => input.safeParse({ changes: [change] }).success;
    const list = <T>(n: number, value: T): T[] => Array.from({ length: n }, () => value);
    const why = (n: number) => "w".repeat(n);
    const goal = { title: "t", quote: "q", proof: { kind: "report" }, expects: "e" };
    const item = { title: "t", short: "s", goals: [goal] };
    const add = (goals: number) => ({ op: "add", ...item, goals: list(goals, goal), why: "w" });
    const suggest = (goals: number) => ({ op: "suggest", title: "t", short: "s", why: "w", goals: list(goals, { title: "t", text: "x" }) });
    const split = (n: number) => ({ op: "split", taskId: "a", into: list(n, item), why: "w" });
    const merge = (n: number) => ({ op: "merge", taskIds: list(n, "a"), into: item, why: "w" });

    expect(description).toContain("changes[].why at most 200 characters (drop: at most 120 characters)");
    expect(accepts({ op: "move", taskId: "a", toPosition: 1, why: why(200) })).toBe(true);
    expect(accepts({ op: "move", taskId: "a", toPosition: 1, why: why(201) })).toBe(false);
    expect(accepts({ op: "drop", taskId: "a", why: why(120) })).toBe(true);
    expect(accepts({ op: "drop", taskId: "a", why: why(121) })).toBe(false);

    expect(description).toContain("changes[].goals at most 10 items (suggest: at most 3 items)");
    expect([accepts(add(10)), accepts(add(11)), accepts(suggest(3)), accepts(suggest(4))]).toEqual([true, false, true, false]);

    expect(description).toContain("changes[].into 2 to 4 items (merge: one object)");
    expect(description).toContain("taskIds 2 to 4 items");
    expect([1, 2, 4, 5].map((n) => accepts(split(n)))).toEqual([false, true, true, false]);
    expect([1, 2, 4, 5].map((n) => accepts(merge(n)))).toEqual([false, true, true, false]);
  });

  test("states long strings, option counts and numeric bounds, and no id length", async () => {
    const text = async (name: string) => (await tool(name)).description;
    expect(await text("send_to_worker")).toContain("text at most 4096 characters");
    expect(await text("mark_goal_done")).toContain("citation at most 2000 characters");
    expect(await text("ask_user")).toContain("options 2 to 4 items");
    expect(await text("wake_me")).toContain("afterMinutes 5 to 10080");
    expect(await text("read_agent_history")).toContain("turns at most 10");
    for (const t of await listed()) expect(t.description).not.toContain("at most 64 characters");
  });

  test("states the shortest quote the bridge takes", async () => {
    const input = LEAD_TOOL_SPECS.find((s) => s.name === "start_task")!.input;
    const start = (quote: string) => input.safeParse({ taskId: "a", userMessageId: "m", quote }).success;
    expect([start("go"), start("yes")]).toEqual([false, true]);
    for (const name of ["start_task", "start_items", "update_todos"]) {
      expect((await tool(name)).description).toContain("quote 3 to 500 characters");
    }
    expect((await tool("propose_todos")).description).toContain("askedQuote 3 to 300 characters");
    expect((await tool("answer_agent_question")).description).toContain("quote 3 to 400 characters");
  });

  test("the tool list stays within its context budget", async () => {
    expect(JSON.stringify(await listed()).length).toBeLessThan(33_300);
  });
});
