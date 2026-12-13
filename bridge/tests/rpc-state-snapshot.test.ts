import { describe, expect, test } from "bun:test";
import { z } from "zod";
import { MessageBus } from "../src/message-bus";
import { createMessage, type RpcRequest, type RpcResponse } from "../src/protocol";
import { dispatchRpc, _registerMethodForTest } from "../src/rpc/methods";
import { snapshotAsksFor } from "../src/rpc/state-snapshot";

describe("rpc: state.snapshot", () => {
  test("returns cached frames as a response", async () => {
    const bus = new MessageBus();
    const git = createMessage("git:status", { projectId: "p1", files: [] });
    bus.publish(git, "control");

    const req: RpcRequest = createMessage("request", {
      requestId: "r1",
      method: "state.snapshot",
      params: { types: ["*"] },
    });

    const res = (await dispatchRpc(bus, req)) as RpcResponse;
    expect(res.type).toBe("response");
    expect(res.requestId).toBe("r1");
    expect(res.ok).toBe(true);
    const result = res.result as { frames: any[] };
    expect(result.frames.map((f) => f.type)).toEqual(["git:status"]);
  });

  // The app pulls its durable state in ONE round trip and names the types it
  // has no handler for, so a bridge older than it cannot spend the uplink on
  // frames it would only discard (today that is `tree:full`). The field is a
  // generic filter — this drives it with a type this bridge still caches.
  test("a ['*'] pull with exclude leaves the excluded types out", async () => {
    const bus = new MessageBus();
    bus.publish(createMessage("agent:status", { terminals: [], agent: { version: "test" } }), "control");
    bus.publish(createMessage("git:status", { projectId: "p1", files: [] }), "control");

    const res = (await dispatchRpc(bus, createMessage("request", {
      requestId: "r1",
      method: "state.snapshot",
      params: { types: ["*"], exclude: ["agent:status"] },
    }))) as RpcResponse;
    expect(res.ok).toBe(true);
    expect((res.result as { frames: any[] }).frames.map((f) => f.type)).toEqual(["git:status"]);
  });

  test("snapshotAsksFor reads a pull the way getSnapshot answers it", () => {
    expect(snapshotAsksFor({ types: ["*"] }, ["agent:status"])).toBe(true);
    expect(snapshotAsksFor({ types: ["*"], exclude: ["tree:full"] }, ["agent:status"])).toBe(true);
    expect(snapshotAsksFor({ types: ["*"], exclude: ["agent:status"] }, ["agent:status"])).toBe(false);
    expect(snapshotAsksFor({ types: ["tree:full"] }, ["agent:status"])).toBe(false);
    expect(snapshotAsksFor({ types: ["agent:tools"] }, ["agent:projects", "agent:tools"])).toBe(true);
    // Malformed: the recompute is harmless and dispatchRpc rejects the request.
    expect(snapshotAsksFor({ types: "nope" }, ["agent:status"])).toBe(true);
    expect(snapshotAsksFor(undefined, ["agent:status"])).toBe(true);
  });

  test("returns ok=false with E_UNKNOWN_METHOD for an unknown method", async () => {
    const bus = new MessageBus();
    const req: RpcRequest = createMessage("request", {
      requestId: "r2",
      method: "does.not.exist",
    });
    const res = (await dispatchRpc(bus, req)) as RpcResponse;
    expect(res.ok).toBe(false);
    expect(res.error?.code).toBe("E_UNKNOWN_METHOD");
  });

  test("returns ok=false with E_BAD_PARAMS for malformed state.snapshot params", async () => {
    const bus = new MessageBus();
    const req: RpcRequest = createMessage("request", {
      requestId: "r3",
      method: "state.snapshot",
      params: { types: "not-an-array" },
    });
    const res = (await dispatchRpc(bus, req)) as RpcResponse;
    expect(res.ok).toBe(false);
    expect(res.error?.code).toBe("E_BAD_PARAMS");
  });

  test("returns ok=false with E_HANDLER when the handler throws", async () => {
    const cleanup = _registerMethodForTest("test.throw", {
      paramsSchema: z.object({}).passthrough(),
      handler: () => { throw new Error("boom"); },
    });
    try {
      const bus = new MessageBus();
      const req = createMessage("request", { requestId: "r4", method: "test.throw", params: {} });
      const res = (await dispatchRpc(bus, req)) as RpcResponse;
      expect(res.ok).toBe(false);
      expect(res.error?.code).toBe("E_HANDLER");
      expect(res.error?.message).toBe("boom");
    } finally {
      cleanup();
    }
  });
});

describe("rpc: stream.ping", () => {
  test("answers an empty result without reading any state", async () => {
    const res = (await dispatchRpc(new MessageBus(), createMessage("request", {
      requestId: "p1",
      method: "stream.ping",
    }))) as RpcResponse;
    expect(res.ok).toBe(true);
    expect(res.requestId).toBe("p1");
    expect(res.result).toEqual({});
  });
});
