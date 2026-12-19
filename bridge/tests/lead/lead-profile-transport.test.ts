import { expect, test } from "bun:test";
import net from "node:net";
import { LEAD_TOOL_TIMEOUT_MS, postLeadTool } from "../../src/mcp/lead-profile";

const ENV = { ANTGRID_API_PORT: "4321", ANTGRID_TERMINAL_ID: "lead-1", ANTGRID_LEAD_SECRET: "sec" };

function timeoutError(): Error {
  return new DOMException("The operation timed out.", "TimeoutError");
}

test("each attempt asks for its own connection and carries a bounded abort signal", async () => {
  const inits: RequestInit[] = [];
  const fake = (async (_url: string, init: RequestInit) => {
    inits.push(init);
    return Response.json({ ok: true, result: {} });
  }) as unknown as typeof fetch;
  await postLeadTool(ENV, "get_state", {}, fake);
  expect(inits[0]!.keepalive).toBe(false);
  expect(inits[0]!.signal).toBeInstanceOf(AbortSignal);
  expect(inits[0]!.signal!.aborted).toBe(false);
  // Long enough for a worker start that creates a checkout, short of a stall.
  expect(LEAD_TOOL_TIMEOUT_MS).toBeGreaterThanOrEqual(30_000);
  expect(LEAD_TOOL_TIMEOUT_MS).toBeLessThanOrEqual(120_000);
});

test("a timed-out mutating call says it may or may not have happened and is not repeated", async () => {
  let calls = 0;
  const fake = (async () => {
    calls++;
    throw timeoutError();
  }) as unknown as typeof fetch;
  const r = await postLeadTool(ENV, "create_task", {}, fake);
  expect(calls).toBe(1);
  expect(r.ok).toBe(false);
  if (r.ok) return;
  expect(r.error.message).toContain("may or may not have happened");
  expect(r.error.detail).toMatchObject({ stage: "connect", cause: "TimeoutError" });
});

test("a timed-out read-only call is repeated once with a fresh signal", async () => {
  const signals: AbortSignal[] = [];
  const fake = (async (_url: string, init: RequestInit) => {
    signals.push(init.signal!);
    if (signals.length === 1) throw timeoutError();
    return Response.json({ ok: true, result: { n: 2 } });
  }) as unknown as typeof fetch;
  const r = await postLeadTool(ENV, "get_state", {}, fake);
  expect(r).toEqual({ ok: true, result: { n: 2 } });
  expect(signals).toHaveLength(2);
  expect(signals[1]).not.toBe(signals[0]);
});

test("real fetch opens a new socket for every call", async () => {
  let connections = 0;
  const server = net.createServer((socket) => {
    connections++;
    socket.on("data", () => {
      const body = JSON.stringify({ ok: true, result: {} });
      socket.write(`HTTP/1.1 200 OK\r\ncontent-type: application/json\r\ncontent-length: ${body.length}\r\n\r\n${body}`);
    });
  });
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  try {
    const port = String((server.address() as net.AddressInfo).port);
    for (let i = 0; i < 3; i++) {
      expect((await postLeadTool({ ...ENV, ANTGRID_API_PORT: port }, "get_state", {})).ok).toBe(true);
    }
    expect(connections).toBe(3);
  } finally {
    server.close();
  }
});
