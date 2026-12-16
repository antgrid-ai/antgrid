import { describe, expect, test } from "bun:test";
import { join } from "node:path";
import { z } from "zod";
import { LEAD_TOOL_SPECS } from "../../src/lead/contracts";
import { createLeadMcpServer, postLeadTool } from "../../src/mcp/lead-profile";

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
      expect(t.inputSchema).toEqual({ type: "object", ...(z.toJSONSchema(LEAD_TOOL_SPECS[i]!.input) as object) });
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
    expect(sentence(byName("describe_approval"))).toBe(" Limits: question at most 120 characters; touches at most 80 characters; blocksText at most 60 characters.");
    expect(byName("mark_goal_done")).toContain("summary at most 60 characters");
    expect(byName("read_git")).toContain("args at most 40 items");
    expect(byName("start_worker")).toContain("name at most 40 characters");
    expect(byName("create_task")).toMatch(/goals\[\]\.\w+ at most \d+ characters/);
    for (const t of tools) {
      expect(t.description.split(" Limits: ").length).toBeLessThanOrEqual(2);
      expect(t.description.endsWith(".")).toBe(true);
    }
  });

  test("a tool with only id fields gets no Limits sentence", async () => {
    const { tools } = await (await handlers(ENV, fetch)).list();
    for (const name of ["stop_worker", "get_state"]) {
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
