import { test, expect, beforeEach, afterEach, afterAll, spyOn } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildAgentCore, type AgentCore } from "../src/agent-core";
import { MessageBus } from "../src/message-bus";
import { loadPairedPhones } from "../src/paired-phones";
import { createMessage, type AbMessage } from "../src/protocol";
import { StructuredAgentManager } from "../src/structured/structured-manager";

let prevAbDir: string | undefined;
let abDir: string;
const folders: string[] = [];

beforeEach(() => {
  prevAbDir = process.env.ANTGRID_DIR;
  abDir = mkdtempSync(join(tmpdir(), "antgrid-transcript-snap-"));
  process.env.ANTGRID_DIR = abDir;
});

async function rmWithRetry(path: string): Promise<void> {
  for (let i = 0; i < 20; i++) {
    try { rmSync(path, { recursive: true, force: true }); return; }
    catch { await new Promise((r) => setTimeout(r, 25)); }
  }
}

let core: AgentCore | null = null;
afterEach(async () => {
  try { await core?.shutdown(); } catch {}
  core = null;
  await new Promise((r) => setTimeout(r, 50));
  if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
  await rmWithRetry(abDir);
});

afterAll(async () => {
  while (folders.length) await rmWithRetry(folders.pop()!);
});

function tempFolder(): string {
  const f = mkdtempSync(join(tmpdir(), "antgrid-transcript-snap-proj-"));
  writeFileSync(join(f, "antgrid.yaml"), "name: test-transcript-snap\nagent:\n  tool: claude-code\n");
  folders.push(f);
  return f;
}

async function waitForServices(frames: AbMessage[], timeoutMs = 2000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (frames.some((m) => m.type === "agent:status")) return;
    await new Promise((r) => setTimeout(r, 15));
  }
}

function findResponse(frames: AbMessage[], requestId: string): AbMessage | undefined {
  return frames.find((m) => m.type === "response" && (m as { requestId?: string }).requestId === requestId);
}

test("session.transcriptSnapshot returns empty frames for an unknown/not-running session", async () => {
  const folder = tempFolder();
  core = await buildAgentCore({
    folder,
    mode: "local",
    identity: { deviceId: "agent-dev", deviceName: "agent-dev", createdAt: new Date().toISOString() },
  });

  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (m) => sent.push(m) });
  core.attachTransport(bus);
  core.onHandshakeComplete();
  await waitForServices(sent);

  sent.length = 0;
  bus.dispatchInbound(
    createMessage("request", { requestId: "r1", method: "session.transcriptSnapshot", params: { sessionId: "ghost" } }),
    "control",
    "loopback",
  );

  const deadline = Date.now() + 2000;
  let res: AbMessage | undefined;
  while (Date.now() < deadline && !res) {
    res = findResponse(sent, "r1");
    if (!res) await new Promise((r) => setTimeout(r, 15));
  }
  expect(res).toBeDefined();
  if (res?.type === "response") {
    expect(res.ok).toBe(true);
    expect((res.result as { frames?: unknown[] })?.frames).toEqual([]);
    // A session that is not running has no live turn, no open prompts and no
    // update in flight — said explicitly, so a client holding stale state drops it.
    expect(res.result).toMatchObject({ activeTurnId: null, live: [], update: { running: false } });
  }
});

test("session.transcriptSnapshot with missing sessionId param returns E_BAD_PARAMS", async () => {
  const folder = tempFolder();
  core = await buildAgentCore({
    folder,
    mode: "local",
    identity: { deviceId: "agent-dev", deviceName: "agent-dev", createdAt: new Date().toISOString() },
  });

  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (m) => sent.push(m) });
  core.attachTransport(bus);
  core.onHandshakeComplete();
  await waitForServices(sent);

  sent.length = 0;
  bus.dispatchInbound(
    createMessage("request", { requestId: "r2", method: "session.transcriptSnapshot", params: {} }),
    "control",
    "loopback",
  );

  const deadline = Date.now() + 2000;
  let res: AbMessage | undefined;
  while (Date.now() < deadline && !res) {
    res = findResponse(sent, "r2");
    if (!res) await new Promise((r) => setTimeout(r, 15));
  }
  expect(res).toBeDefined();
  if (res?.type === "response") {
    expect(res.ok).toBe(false);
    expect(res.error?.code).toBe("E_BAD_PARAMS");
  }
});

test("drops session.transcriptSnapshot from a remote phone while mobile access is off", async () => {
  const folder = tempFolder();
  const store = loadPairedPhones(abDir);
  const pk1 = "phone-pubkey-transcript-snap";
  store.upsert({
    phonePubkey: pk1,
    phoneDeviceId: "phone-dev-transcript-snap",
    pairedAt: new Date().toISOString(),
    lastSeenAt: new Date().toISOString(),
  });
  // Read live by the gate, so flipping it mid-test is exactly what the desktop's
  // mobile-access:set does to an already-warm core.
  let mobileAccess = false;

  core = await buildAgentCore({
    folder,
    mode: "remote",
    identity: { deviceId: "agent-dev", deviceName: "agent-dev", createdAt: new Date().toISOString() },
    pairedPhones: store,
    remoteAccessEnabled: () => mobileAccess,
  });

  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (m) => sent.push(m) });
  core.attachTransport(bus);
  core.setPeerSessionProvider(() => ({ peerId: "app-dev#machine-dev", peerPubkey: pk1 }));
  core.onHandshakeComplete();
  await waitForServices(sent);

  sent.length = 0;
  bus.dispatchInbound(
    createMessage("request", { requestId: "r3", method: "session.transcriptSnapshot", params: { sessionId: "ghost" } }),
    "control",
    "relay",
    "app-dev#machine-dev",
  );
  await new Promise((r) => setTimeout(r, 200));
  expect(findResponse(sent, "r3")).toBeUndefined();

  // Positive control: prove the silence above was specifically the machine
  // switch (not a wrong channel/source or the method never reaching the
  // handler) by turning mobile access on and re-sending the same verb.
  mobileAccess = true;
  sent.length = 0;
  bus.dispatchInbound(
    createMessage("request", { requestId: "r3b", method: "session.transcriptSnapshot", params: { sessionId: "ghost" } }),
    "control",
    "relay",
    "app-dev#machine-dev",
  );

  const deadline = Date.now() + 2000;
  let res: AbMessage | undefined;
  while (Date.now() < deadline && !res) {
    res = findResponse(sent, "r3b");
    if (!res) await new Promise((r) => setTimeout(r, 15));
  }
  expect(res).toBeDefined();
  if (res?.type === "response") {
    expect(res.ok).toBe(true);
    expect((res.result as { frames?: unknown[] })?.frames).toEqual([]);
  }
});

// The driver is a closure detail of the core, so the read is stubbed on the
// manager's prototype: every frame below is what a running driver would have
// re-derived, and the call count is the number of driver reads.
const TRANSCRIPT = [
  { type: "agent:text", sessionId: "s1", turnId: "t1", text: "one" },
  { type: "agent:text", sessionId: "s1", turnId: "t2", text: "two" },
  { type: "agent:usage", sessionId: "s1" },
  { type: "agent:text", sessionId: "s1", turnId: "t3", text: "three" },
] as unknown as AbMessage[];

async function localCore(): Promise<{ bus: MessageBus; sent: AbMessage[] }> {
  core = await buildAgentCore({
    folder: tempFolder(),
    mode: "local",
    identity: { deviceId: "agent-dev", deviceName: "agent-dev", createdAt: new Date().toISOString() },
  });
  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (m) => sent.push(m) });
  core.attachTransport(bus);
  core.onHandshakeComplete();
  await waitForServices(sent);
  return { bus, sent };
}

async function ask(bus: MessageBus, sent: AbMessage[], requestId: string, params: unknown): Promise<AbMessage & { type: "response" }> {
  bus.dispatchInbound(
    createMessage("request", { requestId, method: "session.transcriptSnapshot", params }),
    "control",
    "loopback",
  );
  const deadline = Date.now() + 2000;
  while (Date.now() < deadline) {
    const res = findResponse(sent, requestId);
    if (res?.type === "response") return res;
    await new Promise((r) => setTimeout(r, 15));
  }
  throw new Error(`no response to ${requestId}`);
}

function stubTranscript(frames: AbMessage[], liveTurnId: string | null = null) {
  let release!: () => void;
  const gate = new Promise<void>((r) => { release = r; });
  const read = spyOn(StructuredAgentManager.prototype, "getTranscriptSnapshot").mockImplementation(async () => {
    await gate;
    return frames;
  });
  const live = spyOn(StructuredAgentManager.prototype, "liveTurnId").mockImplementation(() => liveTurnId);
  const prompts = spyOn(StructuredAgentManager.prototype, "liveFrames").mockImplementation(() => []);
  return {
    read,
    release,
    restore() { read.mockRestore(); live.mockRestore(); prompts.mockRestore(); },
  };
}

test("concurrent transcript asks for one session share a single driver read", async () => {
  const { bus, sent } = await localCore();
  const stub = stubTranscript(TRANSCRIPT);
  try {
    sent.length = 0;
    const first = ask(bus, sent, "c1", { sessionId: "s1" });
    const second = ask(bus, sent, "c2", { sessionId: "s1", limitTurns: 1 });
    await new Promise((r) => setTimeout(r, 50));
    stub.release();
    const [a, b] = await Promise.all([first, second]);
    expect(stub.read).toHaveBeenCalledTimes(1);
    // Each asker still gets its own slice of the one read.
    expect((a.result as { frames: unknown[] }).frames).toHaveLength(4);
    expect((b.result as { frames: unknown[] }).frames).toHaveLength(1);

    // The read is forgotten once it settles: a later ask reads afresh.
    await ask(bus, sent, "c3", { sessionId: "s1" });
    expect(stub.read).toHaveBeenCalledTimes(2);
  } finally {
    stub.restore();
  }
});

test("no paging params return the whole read with hasEarlier false", async () => {
  const { bus, sent } = await localCore();
  const stub = stubTranscript(TRANSCRIPT, "t3");
  stub.release();
  try {
    const res = await ask(bus, sent, "u1", { sessionId: "s1" });
    expect(res.ok).toBe(true);
    expect(res.result).toMatchObject({ frames: TRANSCRIPT, hasEarlier: false, oldestTurnId: "t1", activeTurnId: "t3", live: [] });
  } finally {
    stub.restore();
  }
});

test("limitTurns returns the tail and beforeTurnId the page before it", async () => {
  const { bus, sent } = await localCore();
  const stub = stubTranscript(TRANSCRIPT, "t3");
  stub.release();
  try {
    const tail = await ask(bus, sent, "p1", { sessionId: "s1", limitTurns: 2 });
    expect(tail.result).toMatchObject({
      frames: TRANSCRIPT.slice(1),
      hasEarlier: true,
      oldestTurnId: "t2",
      activeTurnId: "t3",
      live: [],
      update: { running: false },
    });

    const earlier = await ask(bus, sent, "p2", { sessionId: "s1", limitTurns: 2, beforeTurnId: "t2" });
    expect(earlier.ok).toBe(true);
    const result = earlier.result as Record<string, unknown>;
    expect(result).toMatchObject({ frames: TRANSCRIPT.slice(0, 1), hasEarlier: false, oldestTurnId: "t1", update: { running: false } });
    // An earlier page carries none of the tail, so none of the tail's state.
    expect("activeTurnId" in result).toBe(false);
    expect("live" in result).toBe(false);
  } finally {
    stub.restore();
  }
});

test("a cursor the current read does not contain answers E_STALE_CURSOR", async () => {
  const { bus, sent } = await localCore();
  const stub = stubTranscript(TRANSCRIPT);
  stub.release();
  try {
    const res = await ask(bus, sent, "s1", { sessionId: "s1", limitTurns: 2, beforeTurnId: "gone" });
    expect(res.ok).toBe(false);
    expect(res.error?.code).toBe("E_STALE_CURSOR");
  } finally {
    stub.restore();
  }
});

test("beforeTurnId without limitTurns, or an out-of-range limit, is E_BAD_PARAMS", async () => {
  const { bus, sent } = await localCore();
  const noLimit = await ask(bus, sent, "b1", { sessionId: "s1", beforeTurnId: "t1" });
  expect(noLimit.error?.code).toBe("E_BAD_PARAMS");
  const tooMany = await ask(bus, sent, "b2", { sessionId: "s1", limitTurns: 201 });
  expect(tooMany.error?.code).toBe("E_BAD_PARAMS");
});
