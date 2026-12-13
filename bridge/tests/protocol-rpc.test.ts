import { describe, expect, test } from "bun:test";
import { createMessage, parseMessage, parseMessageFast, readIdempotencyKey, readRpcDeadlineMs, type RpcRequest, type RpcResponse } from "../src/protocol";

describe("protocol: request/response", () => {
  test("parses a well-formed request", () => {
    const m = createMessage("request", { requestId: "r1", method: "state.snapshot", params: { types: ["*"] } });
    const parsed = parseMessage(JSON.stringify(m)) as RpcRequest;
    expect(parsed).not.toBeNull();
    expect(parsed.type).toBe("request");
    expect(parsed.requestId).toBe("r1");
    expect(parsed.method).toBe("state.snapshot");
    const fast = parseMessageFast(JSON.stringify(m)) as RpcRequest;
    expect(fast?.type).toBe("request");
  });

  test("parses a well-formed response", () => {
    const m = createMessage("response", { requestId: "r1", ok: true, result: { frames: [] } });
    const parsed = parseMessage(JSON.stringify(m)) as RpcResponse;
    expect(parsed.type).toBe("response");
    expect(parsed.ok).toBe(true);
    const fast = parseMessageFast(JSON.stringify(m)) as RpcResponse;
    expect(fast?.type).toBe("response");
  });

  test("parses an error response", () => {
    const m = createMessage("response", { requestId: "r1", ok: false, error: { code: "E", message: "x" } });
    const parsed = parseMessage(JSON.stringify(m)) as RpcResponse;
    expect(parsed.ok).toBe(false);
    expect(parsed.error?.code).toBe("E");
  });
});

describe("protocol: request deadline and idempotency key", () => {
  test("deadlineMs and idempotencyKey survive parseMessage and parseMessageFast", () => {
    const m = createMessage("request", {
      requestId: "r1", method: "stream.ping", params: {}, deadlineMs: 10_000, idempotencyKey: "k-1",
    });
    const parsed = parseMessage(JSON.stringify(m)) as RpcRequest;
    expect(parsed.deadlineMs).toBe(10_000);
    expect(parsed.idempotencyKey).toBe("k-1");
    const fast = parseMessageFast(JSON.stringify(m)) as RpcRequest;
    expect(fast.deadlineMs).toBe(10_000);
    expect(fast.idempotencyKey).toBe("k-1");
  });

  test("the schema rejects an out-of-range deadline and an oversize key", () => {
    const base = { type: "request", id: "m1", timestamp: Date.now(), requestId: "r1", method: "stream.ping" };
    expect(parseMessage(JSON.stringify({ ...base, deadlineMs: 0 }))).toBeNull();
    expect(parseMessage(JSON.stringify({ ...base, deadlineMs: 600_001 }))).toBeNull();
    expect(parseMessage(JSON.stringify({ ...base, idempotencyKey: "k".repeat(129) }))).toBeNull();
  });

  // parseMessageFast admits a request on its type alone, so these are the only
  // bounds a live request actually meets.
  test("readRpcDeadlineMs accepts only an integer in [1, 600000]", () => {
    const req = (deadlineMs: unknown) => ({ ...createMessage("request", { requestId: "r", method: "m" }), deadlineMs }) as RpcRequest;
    expect(readRpcDeadlineMs(req(1))).toBe(1);
    expect(readRpcDeadlineMs(req(600_000))).toBe(600_000);
    for (const bad of [0, -1, 1.5, 600_001, "5", null, undefined, Number.NaN]) {
      expect(readRpcDeadlineMs(req(bad))).toBeUndefined();
    }
  });

  test("readIdempotencyKey accepts only a 1..128 character string", () => {
    expect(readIdempotencyKey({ idempotencyKey: "a" })).toBe("a");
    expect(readIdempotencyKey({ idempotencyKey: "k".repeat(128) })).toBe("k".repeat(128));
    for (const bad of ["", "k".repeat(129), 7, null, undefined, { key: "a" }]) {
      expect(readIdempotencyKey({ idempotencyKey: bad })).toBeUndefined();
    }
  });
});
