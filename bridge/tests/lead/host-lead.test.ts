import { afterEach, beforeEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { HostServer } from "../../src/host-server";
import { LeadRefusal, type LeadTask } from "../../src/lead/contracts";
import { emptyLeadState, leadStorePath } from "../../src/lead/store";
import { SessionManager } from "../../src/session-manager";
import { createHostPolicyFixture } from "../host-policy-fixture";

let host: HostServer;
let prevAbDir: string | undefined;
let abDir: string;

beforeEach(() => {
  prevAbDir = process.env.ANTGRID_DIR;
  abDir = mkdtempSync(join(tmpdir(), "antgrid-host-lead-"));
  process.env.ANTGRID_DIR = abDir;
  host = createHostPolicyFixture({});
});
afterEach(async () => {
  await host.shutdown();
  if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
  rmSync(abDir, { recursive: true, force: true });
});

const PID = "projLead";

function seedSessions(sessions: unknown[], projectId = PID): void {
  const dir = join(abDir, "agents", projectId);
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "sessions.json"), JSON.stringify({ version: 1, sessions }));
}

function seedStore(tasks: Partial<LeadTask>[], projectId = PID): void {
  const state = { ...emptyLeadState(projectId), tasks: tasks.map(taskOf) };
  mkdirSync(join(abDir, "agents", projectId), { recursive: true });
  writeFileSync(leadStorePath(abDir, projectId), JSON.stringify(state));
}

function taskOf(over: Partial<LeadTask>): LeadTask {
  return {
    id: "t1", title: "Add dark mode", short: "Dark mode", slug: "dark-mode", areas: [], state: "working", order: 0,
    createdAt: 1, firstMessageId: "m1", goals: [],
    stall: { noProgressTurnEnds: 0, recentProgressKeys: [] },
    history: [], safeguards: [], ...over,
  } as unknown as LeadTask;
}

const baseRow = { name: "n", createdAt: 1, lastUsedAt: 1, archived: false };

async function enable(): Promise<void> {
  (host as any).seenProjects.set(PID, { path: "/p", label: PID });
  await host.handleRemoteAccessVerb({ id: "t", type: "mobile-access:set", enabled: true });
}

function del(sessionId: string) {
  return host.handleSessionsDeleteRpc({
    id: "x", timestamp: 0, type: "request", requestId: "rq1", method: "sessions.delete",
    params: { projectId: PID, sessionId },
  } as any) as Promise<any>;
}

async function remaining(): Promise<string[]> {
  return (await SessionManager.readPersisted(abDir, PID, true)).map((s) => s.id);
}

test("cold delete of a worker row whose task is open is refused", async () => {
  seedSessions([{ ...baseRow, id: "w", leadTaskId: "t1" }]);
  seedStore([{ id: "t1" }]);
  await enable();
  const res = await del("w");
  expect(res.ok).toBe(false);
  expect(res.error.code).toBe("LEAD_WORKER_GATED");
  expect(await remaining()).toEqual(["w"]);
});

test("cold delete of a worker row whose task is unknown is refused", async () => {
  seedSessions([{ ...baseRow, id: "w", leadTaskId: "ghost" }]);
  seedStore([{ id: "t1", closedAt: 5 }]);
  await enable();
  expect((await del("w")).error.code).toBe("LEAD_WORKER_GATED");
});

test("cold delete of a worker row with a damaged task id is refused", async () => {
  seedSessions([{ ...baseRow, id: "w", leadTaskId: 42 }]);
  seedStore([{ id: "t1", closedAt: 5 }]);
  await enable();
  expect((await del("w")).error.code).toBe("LEAD_WORKER_GATED");
});

test("cold delete with an unreadable lead.json refuses", async () => {
  seedSessions([{ ...baseRow, id: "w", leadTaskId: "t1" }]);
  mkdirSync(join(abDir, "agents", PID), { recursive: true });
  writeFileSync(leadStorePath(abDir, PID), "{ not json");
  await enable();
  expect((await del("w")).error.code).toBe("LEAD_WORKER_GATED");
  expect(await remaining()).toEqual(["w"]);
});

test("cold delete with no lead.json at all refuses", async () => {
  seedSessions([{ ...baseRow, id: "w", leadTaskId: "t1" }]);
  await enable();
  expect((await del("w")).error.code).toBe("LEAD_WORKER_GATED");
});

test("cold delete of a worker row whose task is closed goes through", async () => {
  seedSessions([{ ...baseRow, id: "w", leadTaskId: "t1" }, { ...baseRow, id: "other" }]);
  seedStore([{ id: "t1", state: "done", closedAt: 5 } as Partial<LeadTask>]);
  await enable();
  const res = await del("w");
  expect(res.ok).toBe(true);
  expect(res.result.deleted).toBe(true);
  expect(await remaining()).toEqual(["other"]);
});

test("a session handed over to the orchestrator is deleted cold only with the lead off", async () => {
  seedSessions([{ ...baseRow, id: "u", leadTaskId: "t1", leadHandedOver: true }, { ...baseRow, id: "w", leadTaskId: "t1" }]);
  seedStore([{ id: "t1" }]);
  await enable();
  expect((await del("u")).error.code).toBe("LEAD_WORKER_GATED");

  await host.shutdown();
  host = createHostPolicyFixture({ env: { ANTGRID_LEAD: "0" } });
  await enable();
  expect((await del("w")).error.code).toBe("LEAD_WORKER_GATED");
  expect((await del("u")).result.deleted).toBe(true);
  expect(await remaining()).toEqual(["w"]);
});

test("cold delete of the lead row is refused", async () => {
  seedSessions([{ ...baseRow, id: "l", role: "lead" }, { ...baseRow, id: "x", role: "garbage" }]);
  await enable();
  expect((await del("l")).error.code).toBe("LEAD_ROW_LOCKED");
  expect((await del("x")).error.code).toBe("LEAD_ROW_LOCKED");
  expect(await remaining()).toEqual(["l", "x"]);
});

test("an ordinary cold row is deleted as before", async () => {
  seedSessions([{ ...baseRow, id: "a" }]);
  await enable();
  expect((await del("a")).result.deleted).toBe(true);
});

test("warm delete refusal answers with the lead code", async () => {
  seedSessions([{ ...baseRow, id: "w" }]);
  await enable();
  (host as any).cores.set(PID, {
    core: {
      deleteSession: () => { throw new LeadRefusal("LEAD_WORKER_GATED", "Close the task first."); },
      shutdown: async () => {},
    },
    path: "/p", mode: "local", lastFocusedMs: 0,
  });
  const res = await del("w");
  expect(res.ok).toBe(false);
  expect(res.error).toEqual({ code: "LEAD_WORKER_GATED", message: "Close the task first." });
});

test("eviction skips a project whose lead keeps it warm", () => {
  const core = (keepsWarm: boolean) => ({ core: { leadKeepsWarm: keepsWarm, shutdown: async () => {} }, path: "/p", mode: "local" });
  (host as any).cores.set("oldest", { ...core(true), lastFocusedMs: 1 });
  (host as any).cores.set("older", { ...core(false), lastFocusedMs: 2 });
  (host as any).cores.set("newest", { ...core(false), lastFocusedMs: 3 });
  expect((host as any).selectEvictionVictim("newest")).toBe("older");
  (host as any).cores.get("older").core.leadKeepsWarm = true;
  expect((host as any).selectEvictionVictim("newest")).toBeNull();
});
