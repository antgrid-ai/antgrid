import { afterEach, describe, expect, test } from "bun:test";
import { LEAD_WORKER_HIDDEN_TOOLS, createAntgridMcpServer } from "../../src/mcp/server";

const saved = {
  profile: process.env.ANTGRID_MCP_PROFILE,
  port: process.env.ANTGRID_API_PORT,
  terminal: process.env.ANTGRID_TERMINAL_ID,
  run: process.env.ANTGRID_RUN_ID,
};
const servers: { stop(close?: boolean): void }[] = [];

function restore(key: string, value: string | undefined) {
  if (value === undefined) delete process.env[key];
  else process.env[key] = value;
}

afterEach(() => {
  for (const s of servers.splice(0)) s.stop(true);
  restore("ANTGRID_MCP_PROFILE", saved.profile);
  restore("ANTGRID_API_PORT", saved.port);
  restore("ANTGRID_TERMINAL_ID", saved.terminal);
  restore("ANTGRID_RUN_ID", saved.run);
});

function handlers() {
  const map: Map<string, (req: any) => any> = (createAntgridMcpServer() as any)._requestHandlers;
  return {
    list: (): Promise<{ tools: { name: string }[] }> => map.get("tools/list")!({ method: "tools/list", params: {} }),
    call: (name: string, args: unknown = {}) => map.get("tools/call")!({ method: "tools/call", params: { name, arguments: args } }),
  };
}

describe("lead-worker MCP containment", () => {
  test("every LEAD_WORKER_HIDDEN_TOOLS name exists in BASE_TOOLS", async () => {
    delete process.env.ANTGRID_MCP_PROFILE;
    const names = new Set((await handlers().list()).tools.map((t) => t.name));
    expect(LEAD_WORKER_HIDDEN_TOOLS.size).toBe(9);
    for (const hidden of LEAD_WORKER_HIDDEN_TOOLS) expect(names.has(hidden)).toBe(true);
  });

  test("the lead-worker profile hides the nine tools from ListTools", async () => {
    delete process.env.ANTGRID_MCP_PROFILE;
    const all = (await handlers().list()).tools.map((t) => t.name);
    process.env.ANTGRID_MCP_PROFILE = "lead-worker";
    const shown = (await handlers().list()).tools.map((t) => t.name);
    expect(shown).toEqual(all.filter((n) => !LEAD_WORKER_HIDDEN_TOOLS.has(n)));
    expect(all.length - shown.length).toBe(9);
  });

  test("a hidden tool call answers isError", async () => {
    process.env.ANTGRID_MCP_PROFILE = "lead-worker";
    const r = await handlers().call("antgrid_notify", {});
    expect(r.isError).toBe(true);
    expect(r.content[0].text).toBe("This tool is not available to this session.");
  });

  test("api() sends runId beside terminalId", async () => {
    const seen: string[] = [];
    const server = Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      fetch(req) {
        seen.push(new URL(req.url).search);
        return new Response("[]", { headers: { "content-type": "application/json" } });
      },
    });
    servers.push(server);
    delete process.env.ANTGRID_MCP_PROFILE;
    process.env.ANTGRID_API_PORT = String(server.port);
    process.env.ANTGRID_TERMINAL_ID = "term-1";
    process.env.ANTGRID_RUN_ID = "run-1";
    await handlers().call("antgrid_list_terminals", {});
    expect(seen).toEqual(["?all=false&terminalId=term-1&runId=run-1"]);
    delete process.env.ANTGRID_RUN_ID;
    await handlers().call("antgrid_list_terminals", {});
    expect(seen[1]).toBe("?all=false&terminalId=term-1");
  });
});
