import { afterEach, beforeEach, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { HostServer } from "../../src/host-server";
import { computeProjectId } from "../../src/project-id";
import { leadStorePath } from "../../src/lead/store";
import { createHostPolicyFixture } from "../host-policy-fixture";
import { goal, store, task } from "./wire-fixtures";

let abDir: string;
let prevAbDir: string | undefined;
const folders: string[] = [];
const hosts: HostServer[] = [];

beforeEach(() => {
  prevAbDir = process.env.ANTGRID_DIR;
  abDir = mkdtempSync(join(tmpdir(), "antgrid-warm-"));
  process.env.ANTGRID_DIR = abDir;
});
afterEach(async () => {
  for (const h of hosts.splice(0)) await h.shutdown();
  if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
  rmSync(abDir, { recursive: true, force: true });
  for (const f of folders.splice(0)) rmSync(f, { recursive: true, force: true });
});

function worker(taskId: string, over: Record<string, unknown> = {}) {
  return {
    sessionId: `w-${taskId}`, taskId, tool: "claude-code", name: "W", branch: null,
    checkoutKind: "managed-worktree", startedAt: 1, wantRunning: true,
    profile: { checkoutPath: "/w", gitRoots: { common: "/c", worktreeId: "w", branchFamily: "f" } },
    ...over,
  };
}

/** A cataloged project whose lead.json is written by `build`, or raw text. */
function catalogProject(host: HostServer, build: (projectId: string) => unknown): string {
  const folder = realpathSync.native(mkdtempSync(join(tmpdir(), "antgrid-warm-proj-")));
  folders.push(folder);
  const projectId = computeProjectId(folder);
  (host as any).seenProjects.set(projectId, { path: folder, label: "p", lastActiveAt: new Date().toISOString() });
  mkdirSync(join(abDir, "agents", projectId), { recursive: true });
  const data = build(projectId);
  writeFileSync(leadStorePath(abDir, projectId), typeof data === "string" ? data : JSON.stringify(data));
  return projectId;
}

function hostWith(env: NodeJS.ProcessEnv): { host: HostServer; opened: string[] } {
  const host = createHostPolicyFixture({ env });
  hosts.push(host);
  const opened: string[] = [];
  (host as any).open = async (id: string) => { opened.push(id); };
  return { host, opened };
}

const ON = {};
const OFF = { ANTGRID_LEAD: "0" };
const withTask = (taskOver: Record<string, unknown>, workerOver: Record<string, unknown> = {}) => (projectId: string) => {
  const t = task({ id: "t1", goals: [goal()], ...taskOver });
  return store({ projectId, tasks: [t], workers: [worker("t1", workerOver)] });
};

test("a working task with a resumable worker is warmed", async () => {
  const { host, opened } = hostWith(ON);
  const id = catalogProject(host, withTask({}));
  await (host as any).warmLeadProjects();
  expect(opened).toEqual([id]);
});

test("a held task, a stopped worker or a done task warms nothing", async () => {
  const { host, opened } = hostWith(ON);
  catalogProject(host, withTask({ hold: { kind: "lead_stopped", since: 1 } }));
  catalogProject(host, withTask({}, { wantRunning: false }));
  catalogProject(host, withTask({}, { gone: true }));
  catalogProject(host, withTask({ state: "done" }));
  await (host as any).warmLeadProjects();
  expect(opened).toEqual([]);
});

test("a task that waits for a session of the user's is warmed, and one the user stopped is not", async () => {
  const { host, opened } = hostWith(ON);
  const handOver = (step: string) => ({ sessionId: "u1", name: "Mine", tool: "claude-code", step, since: 1 });
  const waits = ["waiting", "restarting"].map((step) =>
    catalogProject(host, withTask({ handOver: handOver(step) }, { gone: true })));
  catalogProject(host, withTask({ handOver: handOver("planned") }, { gone: true }));
  catalogProject(host, withTask({ state: "paused", handOver: handOver("waiting") }, { gone: true }));
  catalogProject(host, withTask({ hold: { kind: "lead_stopped", since: 1 }, handOver: handOver("waiting") }, { gone: true }));
  await (host as any).warmLeadProjects();
  expect(opened).toEqual(waits);
});

test("a project whose only reason is a wake is warmed", async () => {
  const { host, opened } = hostWith(ON);
  const wake = { dueAt: 5, note: "check", setAt: 1 };
  const id = catalogProject(host, withTask({ wake }, { wantRunning: false }));
  catalogProject(host, withTask({ state: "paused", wake }, { wantRunning: false }));
  await (host as any).warmLeadProjects();
  expect(opened).toEqual([id]);
});

test("an unreadable lead file warms nothing and does not throw", async () => {
  const { host, opened } = hostWith(ON);
  catalogProject(host, () => "{");
  await (host as any).warmLeadProjects();
  expect(opened).toEqual([]);
});

test("with the lead off nothing is warmed", async () => {
  const { host, opened } = hostWith(OFF);
  catalogProject(host, withTask({}));
  await (host as any).warmLeadProjects();
  expect(opened).toEqual([]);
});

test("a failing open does not stop the next candidate", async () => {
  const { host, opened } = hostWith(ON);
  const a = catalogProject(host, withTask({}));
  const b = catalogProject(host, withTask({}));
  (host as any).open = async (id: string) => { opened.push(id); if (id === a) throw new Error("boom"); };
  await (host as any).warmLeadProjects();
  expect(opened).toEqual([a, b]);
});

/** Counts catalog scans: every store read happens inside one. */
function watchScans(host: HostServer): { scans: () => number } {
  let scans = 0;
  const seen = (host as any).seenProjects as Map<string, unknown>;
  const original = seen[Symbol.iterator].bind(seen);
  seen[Symbol.iterator] = () => { scans++; return original(); };
  return { scans: () => scans };
}

test("with the lead off no store is read", async () => {
  const { host } = hostWith(OFF);
  catalogProject(host, withTask({}));
  const { scans } = watchScans(host);
  await (host as any).warmLeadProjects();
  expect(scans()).toBe(0);
});

test("the catalog scan does not run synchronously inside start-up", async () => {
  const { host } = hostWith(ON);
  catalogProject(host, withTask({}));
  const { scans } = watchScans(host);
  const warming = (host as any).warmLeadProjects() as Promise<void>;
  expect(scans()).toBe(0);
  await warming;
  expect(scans()).toBe(1);
});
