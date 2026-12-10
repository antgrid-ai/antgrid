// `lastUserAt` is the "what I last worked on" key: it moves only when the USER
// acts on a session, never on agent output, scheduler runs or internal creates.
import { afterAll, afterEach, beforeEach, describe, expect, it, spyOn, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { SessionManager } from "../src/session-manager";
import { buildAgentCore, type AgentCore } from "../src/agent-core";
import { MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage } from "../src/protocol";
import { computeProjectId } from "../src/project-id";
import { ProjectCore } from "../src/project-core";
import { HostServer } from "../src/host-server";
import { createHostPolicyFixture } from "./host-policy-fixture";

function fakeTerm() {
  const spawned = new Set<string>();
  return {
    spawn: (cfg: { terminalId?: string }) => { spawned.add(cfg.terminalId!); return cfg.terminalId!; },
    kill: (id: string) => { spawned.delete(id); },
    forget: (id: string) => { spawned.delete(id); },
    treeKilled: () => Promise.resolve(),
    has: (id: string) => spawned.has(id),
  };
}

function manager(dir: string): SessionManager {
  return new SessionManager({
    projectId: "p1", storeDir: dir, projectPath: dir, terminalManager: fakeTerm() as any,
    agentSpec: { command: "claude", name: "claude-code" },
    sendMessage: () => {},
  });
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

describe("SessionManager lastUserAt", () => {
  let dir: string;
  beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "antgrid-user-recency-")); });
  afterEach(() => { rmSync(dir, { recursive: true, force: true }); });

  function seed(sessions: unknown[]): void {
    mkdirSync(join(dir, "agents", "p1"), { recursive: true });
    writeFileSync(join(dir, "agents", "p1", "sessions.json"), JSON.stringify({ version: 1, sessions }));
  }

  it("a created entry starts with lastUserAt equal to createdAt", () => {
    const s = manager(dir).create();
    expect(s.lastUserAt).toBe(s.createdAt);
  });

  it("touch moves lastUsedAt but not lastUserAt", async () => {
    const sm = manager(dir);
    const s = sm.create();
    await sleep(5);
    sm.touch(s.id);
    const after = sm.list()[0];
    expect(after.lastUsedAt).toBeGreaterThan(s.lastUsedAt);
    expect(after.lastUserAt).toBe(s.createdAt);
  });

  it("markUserActivity moves lastUserAt, leaves lastUsedAt, and ignores unknown ids", async () => {
    const sm = manager(dir);
    const s = sm.create();
    await sleep(5);
    sm.markUserActivity(s.id);
    const after = sm.list()[0];
    expect(after.lastUserAt).toBeGreaterThan(s.lastUserAt!);
    expect(after.lastUsedAt).toBe(s.lastUsedAt);
    expect(() => sm.markUserActivity("not-a-session")).not.toThrow();
  });

  it("starting a session does not count as the user acting", async () => {
    const sm = manager(dir);
    const s = sm.create();
    await sleep(5);
    await sm.start(s.id);
    expect(sm.list()[0].lastUserAt).toBe(s.createdAt);
  });

  it("survives a reload when it differs from lastUsedAt", () => {
    seed([{ id: "a", name: "A", createdAt: 1, lastUsedAt: 500, lastUserAt: 200, archived: false }]);
    expect(manager(dir).list()[0].lastUserAt).toBe(200);
  });

  it("a flushed user bump round-trips through disk", async () => {
    const sm = manager(dir);
    const s = sm.create();
    sm.flushNow();
    await sleep(5);
    sm.markUserActivity(s.id);
    const bumped = sm.list()[0].lastUserAt;
    sm.flushNow();
    expect(manager(dir).list()[0].lastUserAt).toBe(bumped);
  });

  it("a legacy entry without the field falls back to lastUsedAt", () => {
    seed([{ id: "a", name: "A", createdAt: 1, lastUsedAt: 500, archived: false }]);
    expect(manager(dir).list()[0].lastUserAt).toBe(500);
  });

  it("the cold peek carries it", async () => {
    seed([{ id: "a", name: "A", createdAt: 1, lastUsedAt: 500, lastUserAt: 200, archived: false }]);
    const out = await SessionManager.readPersisted(dir, "p1");
    expect(out[0].lastUserAt).toBe(200);
  });
});

// ---------------------------------------------------------------------------
// agent-core: which inbound frames count as the user acting
// ---------------------------------------------------------------------------

let abDir: string;
let prevAbDir: string | undefined;
let core: AgentCore | null = null;
const folders: string[] = [];

async function waitFor(pred: () => boolean, what: string, timeoutMs = 5000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (pred()) return;
    await sleep(15);
  }
  if (!pred()) throw new Error(`timed out waiting for ${what}`);
}

describe("agent-core user activity", () => {
  beforeEach(() => {
    prevAbDir = process.env.ANTGRID_DIR;
    abDir = mkdtempSync(join(tmpdir(), "antgrid-user-recency-core-"));
    process.env.ANTGRID_DIR = abDir;
  });
  afterEach(async () => {
    try { await core?.shutdown(); } catch { /* teardown only */ }
    core = null;
    if (prevAbDir === undefined) delete process.env.ANTGRID_DIR;
    else process.env.ANTGRID_DIR = prevAbDir;
    rmSync(abDir, { recursive: true, force: true });
  });
  afterAll(() => { while (folders.length) rmSync(folders.pop()!, { recursive: true, force: true }); });

  async function boot() {
    const folder = mkdtempSync(join(tmpdir(), "antgrid-user-recency-proj-"));
    writeFileSync(join(folder, "antgrid.yaml"), "name: user-recency\n");
    folders.push(folder);
    const id = randomUUID();
    const dir = join(abDir, "agents", computeProjectId(folder));
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "sessions.json"), JSON.stringify({
      version: 1,
      sessions: [{ id, name: "seeded", archived: false, tool: "claude-code", mode: "terminal" }],
    }));
    core = await buildAgentCore({
      folder, mode: "local",
      identity: { deviceId: "agent", deviceName: "agent", createdAt: new Date().toISOString() },
    });
    const bus = new MessageBus();
    const sent: AbMessage[] = [];
    bus.subscribe({ deliver: (m) => sent.push(m) });
    core.attachTransport(bus);
    core.onHandshakeComplete();
    await waitFor(() => sent.some((m) => m.type === "agent:status"), "the first agent:status");
    const bumps = spyOn(SessionManager.prototype, "markUserActivity");
    const send = (type: string, body: Record<string, unknown>) =>
      bus.dispatchInbound(createMessage(type as any, body as any), "control", "loopback");
    return { id, bumps, send };
  }

  test("session:focus bumps only when explicitly opened", async () => {
    const { id, bumps, send } = await boot();
    try {
      send("session:focus", { sessionId: id });
      await sleep(50);
      expect(bumps).not.toHaveBeenCalled();
      send("session:focus", { sessionId: id, opened: true });
      await waitFor(() => bumps.mock.calls.length > 0, "the open bump");
      expect(bumps.mock.calls[0][0]).toBe(id);
    } finally { bumps.mockRestore(); }
  });

  test("a prompt and a permission or question answer bump", async () => {
    const { id, bumps, send } = await boot();
    try {
      send("agent:prompt", { sessionId: id, requestId: "r1", text: "hi" });
      send("agent:permission-resolve", { sessionId: id, permissionId: "p1", optionId: "o" });
      send("agent:question-resolve", { sessionId: id, questionId: "q1", answer: "x" });
      await waitFor(() => bumps.mock.calls.length >= 3, "three bumps");
    } finally { bumps.mockRestore(); }
  });

  test("a submit keystroke bumps; a bare keystroke and a terminal report do not", async () => {
    const { id, bumps, send } = await boot();
    try {
      send("terminal:input", { terminalId: id, data: "a" });
      send("terminal:input", { terminalId: id, data: "\x1b[I" });
      await sleep(150);
      expect(bumps).not.toHaveBeenCalled();
      send("terminal:input", { terminalId: id, data: "\r" });
      await waitFor(() => bumps.mock.calls.length > 0, "the submit bump");
      expect(bumps.mock.calls[0][0]).toBe(id);
    } finally { bumps.mockRestore(); }
  });
});

// ---------------------------------------------------------------------------
// ProjectCore: a user bump re-advertises, a work-status re-stamp does not
// ---------------------------------------------------------------------------

describe("ProjectCore session identity", () => {
  const cleanup: Array<() => void | Promise<unknown>> = [];
  afterEach(async () => { for (const fn of cleanup.splice(0).reverse()) try { await fn(); } catch {} });

  function entry(extra: Record<string, unknown> = {}) {
    return { id: "s1", name: "s1", createdAt: 1, lastUsedAt: 1, lastUserAt: 1, archived: false, running: true, ...extra };
  }

  test("a lastUserAt change fires onSessionsChange; an unrelated re-stamp does not", async () => {
    const folder = mkdtempSync(join(tmpdir(), "antgrid-user-recency-pc-"));
    cleanup.push(() => rmSync(folder, { recursive: true, force: true }));
    writeFileSync(join(folder, "antgrid.yaml"), "");
    const pc = new ProjectCore({
      folder, mode: "local",
      identity: { deviceId: randomUUID(), deviceName: "local", createdAt: new Date().toISOString() },
    });
    cleanup.push(() => pc.shutdown());
    await pc.start();
    const bus = (pc as unknown as { bus: MessageBus }).bus;
    let changes = 0;
    pc.onSessionsChange(() => { changes++; });
    const publish = (e: Record<string, unknown>) =>
      bus.publish({ id: "m", timestamp: 0, type: "session:updated", sessions: [e] } as any, "control");

    publish(entry());
    expect(changes).toBe(0); // baseline
    publish(entry({ workStatus: "working", lastUsedAt: 99 }));
    expect(changes).toBe(0);
    publish(entry({ lastUserAt: 2 }));
    expect(changes).toBe(1);
  });
});

// ---------------------------------------------------------------------------
// loopback project:list
// ---------------------------------------------------------------------------

describe("HostServer.list", () => {
  let abDir2: string;
  let prev: string | undefined;
  let host: HostServer | null = null;
  beforeEach(() => {
    prev = process.env.ANTGRID_DIR;
    abDir2 = mkdtempSync(join(tmpdir(), "antgrid-user-recency-host-"));
    process.env.ANTGRID_DIR = abDir2;
    host = createHostPolicyFixture({});
  });
  afterEach(async () => {
    await host?.shutdown();
    host = null;
    if (prev === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prev;
    rmSync(abDir2, { recursive: true, force: true });
  });

  test("carries lastActiveAt and sessionAttention", () => {
    const h = host as any;
    h.seenProjects.set("pA", { path: "/p", label: "p", lastActiveAt: "2026-12-01T00:00:00.000Z" });
    h.cores.set("pA", {
      path: "/p", mode: "local",
      core: { shutdown: async () => {}, workStatus: "attention", sessionWorkStatuses: { s1: "attention" }, sessionAttention: { s1: { since: 5, message: "Allow?" } } },
    });
    const row = host!.list().find((p) => p.projectId === "pA")!;
    expect(row.lastActiveAt).toBe("2026-12-01T00:00:00.000Z");
    expect(row.sessionAttention).toEqual({ s1: { since: 5, message: "Allow?" } });
  });
});
