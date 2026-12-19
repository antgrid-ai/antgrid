import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startApiServer, type AgentContext } from "../../src/api-server";
import type { AbConfig } from "../../src/config";
import type { SessionEntry } from "../../src/protocol";
import { createSessionBusApi } from "../../src/session-bus/api";
import { SessionBusCoordinator } from "../../src/session-bus/coordinator";
import { SessionDirectory, directoryRowsFor } from "../../src/session-bus/directory";
import { resolveSchedulerCaller, type SchedulerCallerDeps } from "../../src/scheduler-caller";
import { SchedulerRefusal } from "../../src/scheduler/agent";
import { resolveMemoryCaller, type MemoryCallerDeps } from "../../src/memory";

const dirs: string[] = [];
const stops: Array<() => void> = [];
afterEach(() => {
  for (const s of stops.splice(0)) s();
  for (const d of dirs.splice(0)) {
    try { rmSync(d, { recursive: true, force: true }); } catch { /* Windows handle */ }
  }
});

const KEY = "github.com/owner/repo";

function row(id: string, over: Partial<SessionEntry> = {}): SessionEntry {
  return {
    id, name: `title ${id}`, createdAt: 0, lastUsedAt: 1, archived: false, running: true, deleting: false,
    mode: "chat", approvalPolicy: "default", tool: "claude-code", checkoutId: "main", ...over,
  } as SessionEntry;
}

const ROWS: Record<string, SessionEntry> = {
  ordinary: row("ordinary"),
  peer: row("peer"),
  lead: row("lead", { role: "lead" } as any),
  worker: row("worker", { leadTaskId: "t1" } as any),
  marker: row("marker", { role: "unreadable" } as any),
  markerWorker: row("markerWorker", { leadTaskId: "unreadable" } as any),
};

const isLeadRow = (id: string) => ROWS[id]?.role !== undefined;
const isLeadOwned = (id: string) => ROWS[id]?.leadTaskId !== undefined;
const live = (id: string, runId: string) => id in ROWS && runId === `run-${id}`;

function directory(): SessionDirectory {
  return new SessionDirectory({
    repoKeys: {
      keyFor: (id) => (id === "p" ? KEY : null),
      probed: () => true,
      projectsSharing: (key) => (key === KEY ? ["p"] : []),
    },
    sessionIndex: { *sessionsIn() { for (const entry of Object.values(ROWS)) yield { entry }; } },
    projectPath: () => "/repo",
    machineId: () => null,
    readBranch: async () => "main",
  });
}

interface Rig {
  port: number;
  bus: ReturnType<typeof createSessionBusApi>;
  memoryCalls: unknown[];
  schedulerCalls: unknown[];
  commandRuns: number;
}

function rig(over: Partial<AgentContext> = {}): Rig {
  const abDir = realpathSync(mkdtempSync(join(tmpdir(), "lead-route-refusals-")));
  dirs.push(abDir);
  const coordinator = new SessionBusCoordinator({
    abDir,
    projectIdFor: () => "p",
    self: (sessionId) => (sessionId in ROWS
      ? { key: { machineId: "m1", projectId: "p", sessionId }, ref: { machineId: "m1", projectId: "p", sessionId } }
      : null),
    addressable: () => true,
    deliverLocal: () => true,
    send: () => ({ sent: false, reason: "no-transport" }),
  });
  stops.push(() => coordinator.stop());
  const bus = createSessionBusApi({
    coordinator,
    abDir,
    projectId: "p",
    machineId: () => null,
    membership: (id) => (id in ROWS ? { sessionId: id, sessionName: id } : null),
    remoteAccessEnabled: () => true,
    directory: directory(),
  });
  const out: Rig = { port: 0, bus, memoryCalls: [], schedulerCalls: [], commandRuns: 0 };
  const server = startApiServer({
    manager: () => null,
    config: () => ({ commands: [{ name: "build", command: "echo hi" }] } as unknown as AbConfig),
    project: () => ({ id: "p", path: abDir } as any),
    sendAb: () => {},
    sessionBus: bus,
    leadRow: isLeadRow,
    leadOwned: isLeadOwned,
    isLiveRun: live,
    memory: async (c) => { out.memoryCalls.push(c); return { ok: true }; },
    scheduler: async (c) => { out.schedulerCalls.push(c); return { ok: true }; },
    ...over,
  });
  stops.push(() => server.stop());
  out.port = server.port;
  return out;
}

const q = (id: string, runId = `run-${id}`) => `?terminalId=${id}&runId=${runId}`;
const jsonPost = (port: number, path: string, body: unknown = {}) =>
  fetch(`http://127.0.0.1:${port}${path}`, {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body),
  });
const SEND = { to: { projectId: "p", sessionId: "peer" }, summary: "hi", text: "hello" };

describe("a Lead caller is refused", () => {
  test("/scheduler", async () => {
    const r = rig({
      scheduler: async (c) => resolveSchedulerCaller(schedulerDeps(), c.terminalId, c.runId) as any,
    });
    const res = await jsonPost(r.port, `/scheduler/list${q("lead")}`, { runId: "run-lead" });
    expect(res.status).toBe(403);
    expect(((await res.json()) as any).code).toBe("NOT_A_SESSION");
  });

  test("/session-bus", async () => {
    const r = rig();
    for (const id of ["lead", "marker"]) {
      const get = await fetch(`http://127.0.0.1:${r.port}/session-bus/sessions${q(id)}`);
      expect(get.status).toBe(403);
      expect(((await get.json()) as any).code).toBe("LEAD_OWNED_CALLER");
      const post = await jsonPost(r.port, `/session-bus/notify${q(id)}`, SEND);
      expect(post.status).toBe(403);
      expect(((await post.json()) as any).code).toBe("LEAD_OWNED_CALLER");
    }
  });

  test("/commands", async () => {
    const r = rig();
    for (const id of ["lead", "marker"]) {
      const res = await jsonPost(r.port, `/commands/build/run${q(id)}`);
      expect(res.status).toBe(403);
      expect(await res.json()).toEqual({ error: "LEAD_OWNED_CALLER" });
    }
  });

  test("a route that only names a caller through its query", async () => {
    const r = rig();
    for (const path of ["/config", "/terminals?all=true", "/terminals/x/scrollback"]) {
      const sep = path.includes("?") ? "&" : "?";
      const res = await fetch(`http://127.0.0.1:${r.port}${path}${sep}terminalId=lead&runId=run-lead`);
      expect(res.status).toBe(403);
      expect(await res.json()).toEqual({ error: "LEAD_OWNED_CALLER" });
    }
  });
});

describe("a forged terminalId without a live runId is refused", () => {
  test("/session-bus", async () => {
    const r = rig();
    for (const query of ["?terminalId=ordinary", "?terminalId=ordinary&runId=run-other", "?runId=run-ordinary"]) {
      const get = await fetch(`http://127.0.0.1:${r.port}/session-bus/sessions${query}`);
      expect(get.status).toBe(403);
      expect(((await get.json()) as any).code).toBe("NOT_MEMBER");
      const post = await jsonPost(r.port, `/session-bus/notify${query}`, SEND);
      expect(post.status).toBe(403);
      expect(((await post.json()) as any).code).toBe("NOT_MEMBER");
    }
    const ok = await fetch(`http://127.0.0.1:${r.port}/session-bus/sessions${q("ordinary")}`);
    expect(ok.status).toBe(200);
  });

  test("/commands", async () => {
    const r = rig();
    for (const query of ["?terminalId=ordinary", "?terminalId=ordinary&runId=run-other", ""]) {
      const res = await jsonPost(r.port, `/commands/build/run${query}`);
      expect(res.status).toBe(403);
      expect(await res.json()).toEqual({ error: "NOT_A_SESSION" });
    }
  });

  test("a context with no isLiveRun reads as no live run", async () => {
    const r = rig({ isLiveRun: undefined });
    const res = await jsonPost(r.port, `/commands/build/run${q("ordinary")}`);
    expect(res.status).toBe(403);
  });
});

describe("a lead-made worker", () => {
  test("cannot notify or request", async () => {
    const r = rig();
    for (const id of ["worker", "markerWorker"]) {
      const notify = await jsonPost(r.port, `/session-bus/notify${q(id)}`, SEND);
      expect(notify.status).toBe(403);
      expect(((await notify.json()) as any).code).toBe("SESSION_NOT_BUS_ELIGIBLE");
      const request = await jsonPost(r.port, `/session-bus/request${q(id)}`, { to: "x", method: "sessions.list" });
      expect(request.status).toBe(403);
      expect(((await request.json()) as any).code).toBe("SESSION_NOT_BUS_ELIGIBLE");
    }
  });

  test("keeps read routes and memory", async () => {
    const r = rig();
    const list = await fetch(`http://127.0.0.1:${r.port}/session-bus/self${q("worker")}`);
    expect(list.status).toBe(200);
    const res = await jsonPost(r.port, `/memory/search${q("worker")}`, { runId: "run-worker", query: "x" });
    expect(res.status).toBe(200);
    expect(r.memoryCalls).toHaveLength(1);
  });

  test("keeps memory through the caller binding too", () => {
    const deps: MemoryCallerDeps = {
      session: (id) => ROWS[id],
      isLiveRun: live,
      runAgent: () => "codex",
      checkoutExists: () => true,
      leadRow: isLeadRow,
    };
    expect(resolveMemoryCaller(deps, "worker", "run-worker")).toMatchObject({ session_id: "worker" });
    expect(() => resolveMemoryCaller(deps, "marker", "run-marker")).toThrow();
  });
});

describe("the Lead and Memory", () => {
  // agent-core's binding: only a lead row whose role is damaged is refused.
  const memoryDeps: MemoryCallerDeps = {
    session: (id) => ROWS[id],
    isLiveRun: live,
    runAgent: () => "claude",
    checkoutExists: () => true,
    leadRow: (id) => isLeadRow(id) && ROWS[id]?.role !== "lead",
  };

  test("the route lets the Lead through to the caller binding, which resolves it", async () => {
    const r = rig({
      memory: async (c) => { r.memoryCalls.push(resolveMemoryCaller(memoryDeps, c.terminalId, c.runId)); return { ok: true }; },
    });
    const res = await jsonPost(r.port, `/memory/search${q("lead")}`, { runId: "run-lead", query: "x" });
    expect(res.status).toBe(200);
    expect(r.memoryCalls).toEqual([expect.objectContaining({ session_id: "lead" })]);
  });

  test("a lead row with a damaged role is still refused", async () => {
    const r = rig({
      memory: async (c) => resolveMemoryCaller(memoryDeps, c.terminalId, c.runId) as any,
    });
    const res = await jsonPost(r.port, `/memory/search${q("marker")}`, { runId: "run-marker", query: "x" });
    expect(res.status).toBe(403);
    expect(((await res.json()) as any).error.code).toBe("NOT_A_SESSION");
  });

  test("is refused /commands", async () => {
    const r = rig();
    for (const id of ["worker", "markerWorker"]) {
      const res = await jsonPost(r.port, `/commands/build/run${q(id)}`);
      expect(res.status).toBe(403);
      expect(await res.json()).toEqual({ error: "LEAD_OWNED_CALLER" });
    }
  });
});

describe("the directory", () => {
  test("list_sessions leaves out the Lead and its workers", async () => {
    const r = rig();
    const res = await fetch(`http://127.0.0.1:${r.port}/session-bus/sessions${q("ordinary")}`);
    const body = (await res.json()) as { sessions: { sessionId: string }[] };
    expect(body.sessions.map((s) => s.sessionId)).toEqual(["peer"]);
    expect(directoryRowsFor({ sessionsIn: () => Object.values(ROWS).map((entry) => ({ entry })) }, "p").map((x) => x.sessionId))
      .toEqual(["ordinary", "peer"]);
  });

  test("a send to the Lead or a worker is UNKNOWN_PEER", async () => {
    const r = rig();
    for (const target of ["lead", "worker", "marker", "markerWorker"]) {
      const res = await jsonPost(r.port, `/session-bus/notify${q("ordinary")}`, { ...SEND, to: { projectId: "p", sessionId: target } });
      expect(res.status).toBe(404);
      expect(((await res.json()) as any).code).toBe("UNKNOWN_PEER");
    }
    const ok = await jsonPost(r.port, `/session-bus/notify${q("ordinary")}`, SEND);
    expect(((await ok.json()) as any).code).not.toBe("UNKNOWN_PEER");
  });
});

function schedulerDeps(): SchedulerCallerDeps {
  return {
    session: (id) => ROWS[id],
    isLiveRun: live,
    launchedBySchedule: () => false,
    leadRow: isLeadRow,
    leadOwned: isLeadOwned,
    runAgent: () => "claude-code",
    registryAgent: () => undefined,
  };
}

describe("resolveSchedulerCaller", () => {
  test("refuses a lead row and a lead-owned caller", () => {
    for (const id of ["lead", "marker", "worker", "markerWorker"]) {
      let thrown: unknown;
      try { resolveSchedulerCaller(schedulerDeps(), id, `run-${id}`); } catch (e) { thrown = e; }
      expect(thrown).toBeInstanceOf(SchedulerRefusal);
      expect((thrown as SchedulerRefusal).code).toBe("NOT_A_SESSION");
    }
    expect(resolveSchedulerCaller(schedulerDeps(), "ordinary", "run-ordinary").sessionId).toBe("ordinary");
  });
});
