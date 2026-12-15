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
