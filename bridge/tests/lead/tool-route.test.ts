import { afterEach, describe, expect, test } from "bun:test";
import { startApiServer, type AgentContext } from "../../src/api-server";
import { LEAD_ERRORS, LeadRefusal, type LeadErrorCode } from "../../src/lead/contracts";
import type { AbConfig } from "../../src/config";

const servers: { stop(): void }[] = [];
afterEach(() => { for (const s of servers.splice(0)) s.stop(); });

function serve(lead?: AgentContext["lead"]) {
  const server = startApiServer({
    manager: () => null,
    config: () => ({} as AbConfig),
    project: () => ({ id: "p", path: "." } as any),
    sendAb: () => {},
    ...(lead ? { lead } : {}),
  });
  servers.push(server);
  return server.port;
}

function call(port: number, init: { method?: string; headers?: Record<string, string>; body?: unknown; query?: string } = {}) {
  return fetch(`http://127.0.0.1:${port}/lead/tool${init.query ?? "?terminalId=lead-1"}`, {
    method: init.method ?? "POST",
    headers: { "content-type": "application/json", ...init.headers },
    ...(init.body === undefined ? {} : { body: typeof init.body === "string" ? init.body : JSON.stringify(init.body) }),
  });
}

const never: NonNullable<AgentContext["lead"]> = async () => { throw new Error("must not be reached"); };

describe("POST /lead/tool", () => {
  test("GET is 405", async () => {
    const res = await call(serve(never), { method: "GET" });
    expect(res.status).toBe(405);
    expect(((await res.json()) as any).error.code).toBe("INVALID_ARGUMENT");
  });

  test("wrong Host is 403 NOT_THE_LEAD", async () => {
    const port = serve(never);
    const res = await call(port, { headers: { host: `attacker.example:${port}` }, body: {} });
    expect(res.status).toBe(403);
    expect(((await res.json()) as any).error.code).toBe("NOT_THE_LEAD");
  });

  test("a non-json content type is 403", async () => {
    const res = await call(serve(never), { headers: { "content-type": "text/plain" }, body: "{}" });
    expect(res.status).toBe(403);
    expect(((await res.json()) as any).error.code).toBe("NOT_THE_LEAD");
  });

  test("no ctx.lead is 503 INTERNAL", async () => {
    const res = await call(serve(), { body: { name: "get_state" } });
    expect(res.status).toBe(503);
    const body = (await res.json()) as any;
    expect(body.ok).toBe(false);
    expect(body.error).toEqual({ code: "INTERNAL", message: "The orchestrator is not available in this process." });
  });

  test("a refusal maps to its LEAD_ERRORS status", async () => {
    const codes: LeadErrorCode[] = ["NOT_THE_LEAD", "LEAD_STORE_UNREADABLE", "TASK_BUSY", "INVALID_ARGUMENT", "UNKNOWN_TASK", "QUEUE_FULL"];
    for (const code of codes) {
      const port = serve(async () => { throw new LeadRefusal(code, "nope", { why: 1 }); });
      const res = await call(port, { body: { name: "x", args: {} } });
      expect(res.status).toBe(LEAD_ERRORS[code]);
      expect(await res.json()).toEqual({ ok: false, error: { code, message: "nope", detail: { why: 1 } } });
    }
  });

  test("a result is answered as is", async () => {
    const res = await call(serve(async () => ({ ok: true, result: { fine: true } })), { body: {} });
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true, result: { fine: true } });
  });

  test("the body reaches ctx.lead unparsed", async () => {
    const seen: unknown[] = [];
    const port = serve(async (c) => { seen.push(c); return { ok: true, result: {} }; });
    await call(port, { body: { secret: 7, name: ["not", "a", "string"], args: "nonsense", extra: true } });
    await call(port, { body: [1, 2], query: "" });
    await call(port, { body: "not json" });
    expect(seen).toEqual([
      { terminalId: "lead-1", secret: 7, name: ["not", "a", "string"], args: "nonsense" },
      { terminalId: undefined, secret: undefined, name: undefined, args: undefined },
      { terminalId: "lead-1", secret: undefined, name: undefined, args: undefined },
    ]);
  });

  test("an unexpected throw is answered INTERNAL without its text", async () => {
    const res = await call(serve(async () => { throw new Error("secret detail"); }), { body: {} });
    expect(res.status).toBe(500);
    expect(JSON.stringify(await res.json())).not.toContain("secret detail");
  });
});
