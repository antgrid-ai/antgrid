// The rpc stream's record flow: docs/protocol/peer-session.md §1f. Drives
// RpcStreamRegistry directly with fakes (no PeerStreamAcceptor, no core): one
// request record in, at most one response record out, then FIN. The shared
// admission steps every scoped kind runs are covered once for all of them by
// stream-admission.test.ts; the ones repeated here are the rpc-specific
// messages and cap.
import { test, expect } from "bun:test";
import {
  STREAM_MAX_RPC_STREAMS_PER_PEER,
  STREAM_RPC_APP_RECORD_MAX_BYTES,
  STREAM_RPC_BRIDGE_RECORD_MAX_BYTES,
  type RpcStreamOpen,
} from "antgrid-wire";
import {
  RPC_STREAM_MAX_QUEUED_BYTES,
  RpcStreamRegistry,
  STREAM_PRIORITY_RPC,
  type RpcStreamRegistryOptions,
} from "../src/peer/rpc-streams";
import { STREAM_OPEN_DEADLINE_MS, STREAM_RESET_SCOPED, STREAM_STOP_SCOPED } from "../src/peer/stream-dispatch";
import type { RpcProjectBinding } from "../src/project-streams";
import type { RpcStreamServer } from "../src/rpc/rpc-stream-server";
import { createMessage, type AbMessage, type RpcRequest } from "../src/protocol";
import { setLogLevel } from "../src/logger";
import {
  createFakeBiStream,
  createFakeProjectBinding,
  flush,
  manualSchedule,
  refusalOf,
  until,
  type FakeBiStream,
} from "./support/fake-bi-stream";

setLogLevel("error");

const PROJECT = "proj1";
const PEER = "peer1";

function writtenRecord(fake: FakeBiStream): { type: string; [k: string]: unknown } | undefined {
  const text = fake.firstRecord();
  return text === undefined ? undefined : JSON.parse(text);
}

/** A server whose answers a test controls: by default it echoes the method
 *  back as an ok response; `answerWith` overrides the next answer. */
function fakeRpcServer() {
  const calls: Array<{ peerId: string; request: RpcRequest }> = [];
  let next: ((request: RpcRequest) => Promise<AbMessage | null>) | null = null;
  const server: RpcStreamServer = {
    handle: (peerId, request) => {
      calls.push({ peerId, request });
      const answer = next;
      next = null;
      if (answer) return answer(request);
      return Promise.resolve(createMessage("response", {
        requestId: request.requestId, ok: true, result: { method: request.method },
      }));
    },
  };
  return {
    server,
    calls,
    answerWith(fn: (request: RpcRequest) => Promise<AbMessage | null>): void { next = fn; },
  };
}

function makeRig(overrides: Partial<RpcStreamRegistryOptions> = {}) {
  const clock = manualSchedule();
  const cataloged = new Set<string>([PROJECT]);
  const proj = createFakeProjectBinding();
  const rpc = fakeRpcServer();
  proj.setRpc(rpc.server);
  const bindings = new Map<string, RpcProjectBinding>([[PROJECT, proj]]);
  const retiredPeers: Array<{ peerId: string; reason: "unauthorized" | "protocol-violation" }> = [];
  const diagnostics: Array<{ type: string; detail: Record<string, unknown> }> = [];
  const registry = new RpcStreamRegistry({
    projectCataloged: (id) => cataloged.has(id),
    projectBinding: (id) => bindings.get(id) ?? null,
    retirePeer: (peerId, reason) => retiredPeers.push({ peerId, reason }),
    diagnostic: (type, detail) => diagnostics.push({ type, detail }),
    schedule: clock.schedule,
    ...overrides,
  });
  return { registry, clock, proj, rpc, retiredPeers, diagnostics };
}

function openRpc(rig: ReturnType<typeof makeRig>, opts: { requestId?: string; authorized?: () => boolean } = {}) {
  const fake = createFakeBiStream();
  const requestId = opts.requestId ?? `rpc-${crypto.randomUUID()}`;
  const open: RpcStreamOpen = { kind: "rpc", projectId: PROJECT, requestId };
  const result = rig.registry.handlerFor("rpc")({
    peerId: PEER, open, stream: fake.stream, authorized: opts.authorized ?? (() => true),
  });
  return { fake, requestId, result };
}

function requestRecord(requestId: string, extra: Record<string, unknown> = {}) {
  return createMessage("request", { requestId, method: "state.snapshot", deadlineMs: 10_000, ...extra });
}

test("happy path: one request in, one response record out, then FIN and a stopped receive half", async () => {
  const rig = makeRig();
  const { fake, requestId, result } = openRpc(rig);
  expect(result).toBeUndefined();
  fake.pushRecord(requestRecord(requestId, { params: { a: 1 } }));
  fake.endWith();
  await until(() => fake.isFinished());
  expect(rig.rpc.calls).toHaveLength(1);
  expect(rig.rpc.calls[0]!.peerId).toBe(PEER);
  expect(rig.rpc.calls[0]!.request).toMatchObject({ type: "request", requestId, method: "state.snapshot", params: { a: 1 } });
  expect(fake.records()).toHaveLength(1);
  expect(writtenRecord(fake)).toMatchObject({ type: "response", requestId, ok: true, result: { method: "state.snapshot" } });
  expect(fake.priorities).toEqual([STREAM_PRIORITY_RPC]);
  await until(() => fake.stops.length > 0);
  expect(fake.stops).toEqual([STREAM_STOP_SCOPED]);
  expect(fake.resets).toEqual([]);
  expect(rig.registry.streamCount(PEER)).toBe(0);
  expect(rig.diagnostics.find((d) => d.type === "rpc-stream:answered")?.detail)
    .toMatchObject({ requestId, method: "state.snapshot", ok: true });
});

test("the request's deadlineMs and idempotencyKey survive the full parse into the server", async () => {
  const rig = makeRig();
  const { fake, requestId } = openRpc(rig);
  fake.pushRecord(requestRecord(requestId, { deadlineMs: 4_321, idempotencyKey: "k-1" }));
  await until(() => fake.isFinished());
  expect(rig.rpc.calls[0]!.request).toMatchObject({ deadlineMs: 4_321, idempotencyKey: "k-1" });
});

test("a null answer (gated, or past its deadline) is a bare FIN with no record", async () => {
  const rig = makeRig();
  rig.rpc.answerWith(async () => null);
  const { fake, requestId } = openRpc(rig);
  fake.pushRecord(requestRecord(requestId));
  await until(() => fake.isFinished());
  expect(fake.records()).toEqual([]);
  expect(fake.resets).toEqual([]);
  await until(() => fake.stops.length > 0);
  expect(rig.registry.streamCount(PEER)).toBe(0);
});

test("a request whose requestId differs from the open's is refused INVALID and never reaches the server", async () => {
  const rig = makeRig();
  const { fake } = openRpc(rig, { requestId: "rpc-a" });
  fake.pushRecord(requestRecord("rpc-b"));
  await until(() => refusalOf(fake) !== undefined);
  expect(refusalOf(fake)).toMatchObject({ code: "INVALID", message: "rpc record must be the request the open named" });
  expect(rig.rpc.calls).toEqual([]);
  expect(rig.registry.streamCount(PEER)).toBe(0);
});

test("a record that is not a request is refused INVALID", async () => {
  const rig = makeRig();
  const { fake, requestId } = openRpc(rig);
  fake.pushRecord(createMessage("response", { requestId, ok: true }));
  await until(() => refusalOf(fake) !== undefined);
  expect(refusalOf(fake)?.code).toBe("INVALID");
  expect(rig.rpc.calls).toEqual([]);
});

test("a record that is not JSON, or fails the request schema, is refused INVALID", async () => {
  const rig = makeRig();
  const notJson = openRpc(rig);
  notJson.fake.pushRecord(new TextEncoder().encode("{not json"));
  const badDeadline = openRpc(rig);
  badDeadline.fake.pushRecord(requestRecord(badDeadline.requestId, { deadlineMs: 0 }));
  await until(() => refusalOf(notJson.fake) !== undefined && refusalOf(badDeadline.fake) !== undefined);
  expect(refusalOf(notJson.fake)?.code).toBe("INVALID");
  expect(refusalOf(badDeadline.fake)?.code).toBe("INVALID");
  expect(rig.rpc.calls).toEqual([]);
});

test("no request record before the deadline: send half reset, slot freed, recv stopped only once the read settles", async () => {
  const rig = makeRig();
  const { fake, requestId } = openRpc(rig);
  await flush();
  expect(rig.clock.timers.map((t) => t.ms)).toContain(STREAM_OPEN_DEADLINE_MS);
  rig.clock.fire();
  await flush();
  expect(fake.resets).toEqual([STREAM_RESET_SCOPED]);
  expect(rig.registry.streamCount(PEER)).toBe(0);
  expect(fake.stops).toEqual([]); // the read still holds the recv mutex
  fake.pushRecord(requestRecord(requestId));
  await until(() => fake.stops.length > 0);
  expect(fake.stops).toEqual([STREAM_STOP_SCOPED]);
  expect(rig.rpc.calls).toEqual([]);
  expect(rig.diagnostics.some((d) => d.type === "rpc-stream:no-request")).toBe(true);
});

test("the app FINs before its request: slot freed, nothing written, nothing served", async () => {
  const rig = makeRig();
  const { fake } = openRpc(rig);
  fake.endWith();
  await until(() => rig.registry.streamCount(PEER) === 0);
  expect(fake.records()).toEqual([]);
  expect(rig.rpc.calls).toEqual([]);
});

test("a sender refused between admission and its request gets a correlated error response, not a dispatch", async () => {
  const rig = makeRig();
  const { fake, requestId } = openRpc(rig);
  rig.proj.setRefusal({ code: "NOT_ALLOWED", message: "mobile access is off" });
  fake.pushRecord(requestRecord(requestId));
  await until(() => fake.isFinished());
  expect(writtenRecord(fake)).toMatchObject({
    type: "response", requestId, ok: false, error: { code: "NOT_ALLOWED", message: "mobile access is off" },
  });
  expect(rig.rpc.calls).toEqual([]);
});

test("a receiver the project may no longer deliver to: the writer aborts, nothing is written", async () => {
  const rig = makeRig();
  let release!: (m: AbMessage | null) => void;
  rig.rpc.answerWith((request) => new Promise((resolve) => {
    release = resolve;
    void request;
  }));
  const { fake, requestId } = openRpc(rig);
  fake.pushRecord(requestRecord(requestId));
  await until(() => rig.rpc.calls.length === 1);
  rig.proj.setMayDeliver(false);
  release(createMessage("response", { requestId, ok: true, result: {} }));
  await until(() => fake.resets.length > 0);
  expect(fake.resets).toEqual([STREAM_RESET_SCOPED]);
  expect(fake.records()).toEqual([]);
  expect(fake.isFinished()).toBe(false);
  expect(rig.registry.streamCount(PEER)).toBe(0);
});

test("a lease revoked while the request is read retires the peer and serves nothing", async () => {
  const rig = makeRig();
  let authorized = true;
  const { fake, requestId } = openRpc(rig, { authorized: () => authorized });
  authorized = false;
  fake.pushRecord(requestRecord(requestId));
  await until(() => rig.retiredPeers.length > 0);
  expect(rig.retiredPeers).toEqual([{ peerId: PEER, reason: "unauthorized" }]);
  expect(rig.rpc.calls).toEqual([]);
  expect(fake.records()).toEqual([]);
});

test("an answer over the bridge record cap is replaced by E_RESPONSE_TOO_LARGE", async () => {
  const rig = makeRig();
  rig.rpc.answerWith(async (request) => createMessage("response", {
    requestId: request.requestId, ok: true, result: { blob: "x".repeat(STREAM_RPC_BRIDGE_RECORD_MAX_BYTES) },
  }));
  const { fake, requestId } = openRpc(rig);
  fake.pushRecord(requestRecord(requestId));
  await until(() => fake.isFinished());
  const record = writtenRecord(fake)!;
  expect(record).toMatchObject({ type: "response", requestId, ok: false, error: { code: "E_RESPONSE_TOO_LARGE" } });
  expect(fake.records()).toHaveLength(1);
});

test("the writer's queue bound fits the largest answer the record cap allows", () => {
  expect(RPC_STREAM_MAX_QUEUED_BYTES).toBeGreaterThanOrEqual(STREAM_RPC_BRIDGE_RECORD_MAX_BYTES + 4);
});

test("an app record over STREAM_RPC_APP_RECORD_MAX_BYTES retires the peer as a protocol violation", async () => {
  const rig = makeRig();
  const { fake } = openRpc(rig);
  fake.pushOverlongPrefix(STREAM_RPC_APP_RECORD_MAX_BYTES + 1);
  await until(() => rig.retiredPeers.length > 0);
  expect(rig.retiredPeers).toEqual([{ peerId: PEER, reason: "protocol-violation" }]);
  expect(rig.rpc.calls).toEqual([]);
  await until(() => rig.registry.streamCount(PEER) === 0);
});

test("a second open reusing a live requestId is refused INVALID duplicate id", () => {
  const rig = makeRig();
  const first = openRpc(rig, { requestId: "rpc-dup" });
  expect(first.result).toBeUndefined();
  const second = openRpc(rig, { requestId: "rpc-dup" });
  expect(second.result).toEqual({ code: "INVALID", message: "duplicate id" });
});

test("the per-peer cap is STREAM_MAX_RPC_STREAMS_PER_PEER, refused CAP_EXCEEDED past it", () => {
  const rig = makeRig();
  for (let i = 0; i < STREAM_MAX_RPC_STREAMS_PER_PEER; i++) {
    expect(openRpc(rig).result).toBeUndefined();
  }
  expect(openRpc(rig).result).toEqual({ code: "CAP_EXCEEDED", message: "too many rpc streams for this peer" });
});

test("a project that serves no rpc streams refuses the open NOT_ALLOWED before reading anything", () => {
  const rig = makeRig();
  rig.proj.setRpc(null);
  const { fake, result } = openRpc(rig);
  expect(result).toEqual({ code: "NOT_ALLOWED", message: "rpc streams are not served by this project" });
  expect(fake.readExactSizes).toEqual([]);
});

test("an open with no project stream for the peer is refused NOT_ALLOWED", () => {
  const rig = makeRig();
  rig.proj.setHasOpenStream(PEER, false);
  expect(openRpc(rig).result).toEqual({ code: "NOT_ALLOWED", message: "open the project stream first" });
});

test("the project detaching mid-request ends the stream; a late answer writes nothing", async () => {
  const rig = makeRig();
  let release!: (m: AbMessage | null) => void;
  rig.rpc.answerWith(() => new Promise((resolve) => { release = resolve; }));
  const { fake, requestId } = openRpc(rig);
  fake.pushRecord(requestRecord(requestId));
  await until(() => rig.rpc.calls.length === 1);
  rig.registry.projectDetached(PROJECT);
  expect(rig.registry.streamCount(PEER)).toBe(0);
  release(createMessage("response", { requestId, ok: true }));
  await flush();
  expect(fake.records()).toEqual([]);
  expect(fake.resets).toEqual([STREAM_RESET_SCOPED]);
});
