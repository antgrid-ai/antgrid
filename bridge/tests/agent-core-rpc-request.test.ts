// One request path serves both the project stream's `request` arm and an rpc
// stream (`core.rpcStreams.handle`): the same remote-access gate before and
// after the handler, and the same `deadlineMs` cut-off. These tests drive both
// entry points against one core and expect the same answer, or the same
// silence, from each.
import { afterAll, afterEach, beforeEach, expect, spyOn, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { z } from "zod";
import { buildAgentCore, type AgentCore } from "../src/agent-core";
import { clientKeyOf, MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage, type RpcRequest } from "../src/protocol";
import { _registerMethodForTest } from "../src/rpc/methods";
import { StructuredAgentManager } from "../src/structured/structured-manager";
import { setLogLevel } from "../src/logger";

setLogLevel("error");

const PEER = "app-dev#machine-dev";

let prevAbDir: string | undefined;
let abDir: string;
const folders: string[] = [];
let core: AgentCore | null = null;
const cleanups: Array<() => void> = [];

beforeEach(() => {
  prevAbDir = process.env.ANTGRID_DIR;
  abDir = mkdtempSync(join(tmpdir(), "antgrid-rpc-request-"));
  process.env.ANTGRID_DIR = abDir;
});

async function rmWithRetry(path: string): Promise<void> {
  for (let i = 0; i < 20; i++) {
    try { rmSync(path, { recursive: true, force: true }); return; }
    catch { await new Promise((r) => setTimeout(r, 25)); }
  }
}

afterEach(async () => {
  while (cleanups.length) cleanups.pop()!();
  try { await core?.shutdown(); } catch {}
  core = null;
  await new Promise((r) => setTimeout(r, 50));
  if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
  await rmWithRetry(abDir);
}, 30_000);

afterAll(async () => {
  while (folders.length) await rmWithRetry(folders.pop()!);
});

function tempFolder(): string {
  const f = mkdtempSync(join(tmpdir(), "antgrid-rpc-request-proj-"));
  writeFileSync(join(f, "antgrid.yaml"), "name: test-rpc-request\nagent:\n  tool: claude-code\n");
  folders.push(f);
  return f;
}

/** A relay-attached core whose remote-access switch the test flips live. */
async function remoteCore(access: { on: boolean }): Promise<{ bus: MessageBus; sent: AbMessage[] }> {
  core = await buildAgentCore({
    folder: tempFolder(),
    mode: "remote",
    identity: { deviceId: "agent-dev", deviceName: "agent-dev", createdAt: new Date().toISOString() },
    remoteAccessEnabled: () => access.on,
  });
  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (m) => sent.push(m) });
  core.attachTransport(bus);
  core.setPeerSessionProvider(() => ({ peerId: PEER, peerPubkey: "phone-pubkey-rpc-request" }));
  core.onHandshakeComplete();
  const deadline = Date.now() + 5000;
  while (Date.now() < deadline && !sent.some((m) => m.type === "agent:status")) {
    await new Promise((r) => setTimeout(r, 15));
  }
  return { bus, sent };
}

function request(requestId: string, method: string, extra: Partial<RpcRequest> = {}): RpcRequest {
  return { ...createMessage("request", { requestId, method, params: {} }), ...extra } as RpcRequest;
}

function responseTo(sent: AbMessage[], requestId: string): AbMessage | undefined {
  return sent.find((m) => m.type === "response" && (m as { requestId?: string }).requestId === requestId);
}

async function busAnswer(bus: MessageBus, sent: AbMessage[], req: RpcRequest, timeoutMs = 2000): Promise<AbMessage | undefined> {
  bus.dispatchInbound(req, "control", "relay", PEER);
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const res = responseTo(sent, req.requestId);
    if (res) return res;
    await new Promise((r) => setTimeout(r, 15));
  }
  return undefined;
}

/** A registered method that answers only once the test lets it. */
function gatedMethod(name: string): { release: () => void } {
  let release!: () => void;
  const gate = new Promise<void>((r) => { release = r; });
  cleanups.push(_registerMethodForTest(name, {
    paramsSchema: z.object({}).passthrough(),
    handler: async () => { await gate; return { done: true }; },
  }));
  return { release };
}

function slowMethod(name: string, ms: number): void {
  cleanups.push(_registerMethodForTest(name, {
    paramsSchema: z.object({}).passthrough(),
    handler: async () => { await new Promise((r) => setTimeout(r, ms)); return { done: true }; },
  }));
}

test("an answer is withheld when authorization is revoked while the handler runs", async () => {
  const access = { on: true };
  const { bus, sent } = await remoteCore(access);

  const viaStream = gatedMethod("test.gated.stream");
  const pending = core!.rpcStreams.handle(PEER, request("s1", "test.gated.stream"));
  access.on = false;
  viaStream.release();
  expect(await pending).toBeNull();

  access.on = true;
  const viaBus = gatedMethod("test.gated.bus");
  bus.dispatchInbound(request("b1", "test.gated.bus"), "control", "relay", PEER);
  await new Promise((r) => setTimeout(r, 30));
  access.on = false;
  viaBus.release();
  await new Promise((r) => setTimeout(r, 200));
  expect(responseTo(sent, "b1")).toBeUndefined();
});

test("an rpc-stream answer survives the asker's project stream closing mid-request", async () => {
  // The app resets a stalled project stream on purpose (three no-answers), and
  // every own-stream request in flight must still be answered; only the
  // project stream's own request arm is tied to that stream's client generation.
  const access = { on: true };
  const { bus, sent } = await remoteCore(access);

  const viaStream = gatedMethod("test.gated.closed.stream");
  const pending = core!.rpcStreams.handle(PEER, request("s1", "test.gated.closed.stream"));
  const viaBus = gatedMethod("test.gated.closed.bus");
  bus.dispatchInbound(request("b1", "test.gated.closed.bus"), "control", "relay", PEER);
  await new Promise((r) => setTimeout(r, 30));
  core!.noteClientGone(clientKeyOf("relay", PEER));
  viaStream.release();
  viaBus.release();
  expect(await pending).toMatchObject({ type: "response", requestId: "s1", ok: true, result: { done: true } });
  await new Promise((r) => setTimeout(r, 200));
  expect(responseTo(sent, "b1")).toBeUndefined();
});

test("an answer past the asker's deadlineMs is not sent", async () => {
  const access = { on: true };
  const { bus, sent } = await remoteCore(access);
  slowMethod("test.slow", 150);

  expect(await core!.rpcStreams.handle(PEER, request("s1", "test.slow", { deadlineMs: 20 }))).toBeNull();
  expect(await busAnswer(bus, sent, request("b1", "test.slow", { deadlineMs: 20 }), 400)).toBeUndefined();

  // Positive control: the same method inside its deadline is answered by both.
  expect(await core!.rpcStreams.handle(PEER, request("s2", "test.slow", { deadlineMs: 5000 })))
    .toMatchObject({ type: "response", requestId: "s2", ok: true, result: { done: true } });
  expect(await busAnswer(bus, sent, request("b2", "test.slow", { deadlineMs: 5000 })))
    .toMatchObject({ type: "response", requestId: "b2", ok: true, result: { done: true } });
});

test("a malformed deadlineMs is ignored rather than treated as already expired", async () => {
  const access = { on: true };
  await remoteCore(access);
  slowMethod("test.slow.malformed", 30);
  const res = await core!.rpcStreams.handle(PEER, request("s1", "test.slow.malformed", { deadlineMs: 0 }));
  expect(res).toMatchObject({ type: "response", ok: true });
});

test("a transcript read that rejects answers E_HANDLER on both paths", async () => {
  const access = { on: true };
  const { bus, sent } = await remoteCore(access);
  const read = spyOn(StructuredAgentManager.prototype, "getTranscriptSnapshot")
    .mockImplementation(async () => { throw new Error("driver read failed"); });
  cleanups.push(() => read.mockRestore());

  const params = { params: { sessionId: "s1" } };
  const viaStream = await core!.rpcStreams.handle(PEER, request("s1", "session.transcriptSnapshot", params));
  expect(viaStream).toMatchObject({ type: "response", ok: false, error: { code: "E_HANDLER", message: "driver read failed" } });
  const viaBus = await busAnswer(bus, sent, request("b1", "session.transcriptSnapshot", params));
  expect(viaBus).toMatchObject({ type: "response", ok: false, error: { code: "E_HANDLER", message: "driver read failed" } });
});

test("a transcript request is gated by the remote-access switch on both paths", async () => {
  const access = { on: false };
  const { bus, sent } = await remoteCore(access);
  const params = { params: { sessionId: "ghost" } };

  expect(await core!.rpcStreams.handle(PEER, request("s1", "session.transcriptSnapshot", params))).toBeNull();
  expect(await busAnswer(bus, sent, request("b1", "session.transcriptSnapshot", params), 200)).toBeUndefined();

  access.on = true;
  expect(await core!.rpcStreams.handle(PEER, request("s2", "session.transcriptSnapshot", params)))
    .toMatchObject({ type: "response", ok: true, result: { frames: [], hasEarlier: false } });
});

test("rpcStreams.handle answers what the project stream answers, and nothing when gated", async () => {
  const access = { on: true };
  const { bus, sent } = await remoteCore(access);

  for (const [method, params] of [
    ["stream.ping", {}],
    ["state.snapshot", { types: ["agent:status"] }],
    ["no.such.method", {}],
  ] as const) {
    const viaStream = await core!.rpcStreams.handle(PEER, request(`s-${method}`, method, { params }));
    const viaBus = await busAnswer(bus, sent, request(`b-${method}`, method, { params }));
    expect(viaStream).not.toBeNull();
    expect(viaBus).toBeDefined();
    const strip = (m: AbMessage | null | undefined) => {
      const { id: _id, timestamp: _ts, requestId: _rid, ...rest } = m as AbMessage & { requestId: string };
      return rest;
    };
    expect(strip(viaStream)).toEqual(strip(viaBus));
    expect((viaStream as { requestId: string }).requestId).toBe(`s-${method}`);
  }

  access.on = false;
  expect(await core!.rpcStreams.handle(PEER, request("s-off", "stream.ping"))).toBeNull();
});

test("rpcStreams.handle answers nothing before a transport is attached", async () => {
  core = await buildAgentCore({
    folder: tempFolder(),
    mode: "local",
    identity: { deviceId: "agent-dev", deviceName: "agent-dev", createdAt: new Date().toISOString() },
  });
  expect(await core.rpcStreams.handle(PEER, request("s1", "stream.ping"))).toBeNull();
});
