// RPC streams (docs/protocol/peer-session.md §1f) against a real bridge: one
// `request` per QUIC stream, admitted through the same chain as every other
// project-scoped kind, so the first open below is refused for want of a
// project stream and the second is answered by the project's core.
// `setupTestEnv` leaves the project running with its stream already open.
// Known Windows test noise (NOT failures): fs.watch EPERM/EBUSY on teardown.
import { describe, test, expect, beforeAll, afterAll } from "bun:test";
import { setupTestEnv, type TestEnv } from "../helpers/harness";
import { rpcOnOwnStream } from "../support/stream";

describe("rpc stream", () => {
  let env: TestEnv;

  beforeAll(async () => {
    env = await setupTestEnv({ fixtureName: "basic" });
  }, 60_000);

  afterAll(async () => {
    await env?.teardown();
  });

  test("an rpc open with no project stream is refused NOT_ALLOWED before its request is read", async () => {
    await env.app.closeProjectStream(env.streamId);
    const outcome = await rpcOnOwnStream(env.app, env.projectId, {
      method: "session.transcriptSnapshot",
      params: { sessionId: "no-such-session" },
    });
    expect(outcome.refusal).toMatchObject({ code: "NOT_ALLOWED", message: "open the project stream first" });
    expect(outcome.records).toBe(1);
    expect(outcome.ended).toBe("fin");
  }, 30_000);

  test("after the project stream is bound, a transcript read is answered on its own stream, then FIN", async () => {
    await env.app.openProjectStream(env.projectId, 10_000);
    const outcome = await rpcOnOwnStream(env.app, env.projectId, {
      method: "session.transcriptSnapshot",
      params: { sessionId: "no-such-session" },
    });
    expect(outcome.refusal).toBeUndefined();
    expect(outcome.response).toMatchObject({ type: "response", ok: true, result: { frames: [], hasEarlier: false } });
    expect(outcome.records).toBe(1);
    expect(outcome.ended).toBe("fin");
  }, 30_000);
});
