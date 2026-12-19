import { afterEach, describe, expect, test } from "bun:test";
import { LEAD_TOOL_SPECS, LeadStoreStateSchema } from "../../src/lead/contracts";
import { setWorkerMode } from "../../src/lead/commands/tasks";
import type { LeadCtx } from "../../src/lead/service";
import { leadVerbRefusal } from "../../src/lead/session-guards";
import { leadStateView } from "../../src/lead/state-header";
import { workerModeFor } from "../../src/lead/worker-mode";
import { LOCAL, REMOTE, makeRig, openLeadRow, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;

test("a new Lead starts in auto and the wire says so", async () => {
  rig = makeRig();
  await openLeadRow(rig);
  expect(rig.svc.state().lead!.workerMode).toBe("auto");
  expect(rig.svc.wire().lead!.workerMode).toBe("auto");
});

test("the user sets any mode, a phone included, and it is stored", async () => {
  rig = makeRig();
  await openLeadRow(rig);
  await rig.svc.request({ kind: "set_worker_mode", mode: "full" } as never, REMOTE);
  expect(rig.svc.state().lead!.workerMode).toBe("full");
  await rig.svc.request({ kind: "set_worker_mode", mode: "default" } as never, LOCAL);
  expect(rig.svc.wire().lead!.workerMode).toBe("default");
});

test("ask is no longer a mode", async () => {
  rig = makeRig();
  await openLeadRow(rig);
  await expect(rig.svc.request({ kind: "set_worker_mode", mode: "ask" } as never, LOCAL)).rejects.toBeDefined();
  expect(rig.svc.state().lead!.workerMode).toBe("auto");
});

test("the mode is kept when the Lead is closed and opened again", async () => {
  rig = makeRig();
  await openLeadRow(rig);
  await rig.svc.request({ kind: "set_worker_mode", mode: "default" } as never, LOCAL);
  await rig.svc.request({ kind: "close" } as never, LOCAL);
  await rig.svc.request({ kind: "open", tool: "claude-code", concurrency: 2 } as never, LOCAL);
  expect(rig.svc.state().lead!.workerMode).toBe("default");
});

test("it is the user's alone: the Lead's own actor is refused and no tool carries it", async () => {
  rig = makeRig();
  await openLeadRow(rig);
  await expect(setWorkerMode(ctxOf(), "lead", { mode: "full" })).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
  expect(rig.svc.state().lead!.workerMode).toBe("auto");
  const names: string[] = LEAD_TOOL_SPECS.map((s) => s.name);
  expect(names).not.toContain("set_worker_mode");
  expect(names).not.toContain("merge_done_task");
});

test("changing the mode does not wake the Lead", async () => {
  rig = makeRig();
  await openLeadRow(rig);
  const before = rig.injected.length;
  await rig.svc.request({ kind: "set_worker_mode", mode: "full" } as never, LOCAL);
  expect(rig.injected.length).toBe(before);
});

test("the stored default is auto", () => {
  const lead = LeadStoreStateSchema.shape.lead.unwrap();
  expect(lead.parse({ sessionId: "s", tool: "claude-code", concurrency: 1, status: "running", openedAt: 1 }).workerMode).toBe("auto");
});

const MODES = { auto: "auto", default: "default", full: "bypassPermissions" } as const;

describe("workerModeFor", () => {
  const state = (over: Record<string, unknown> = {}) =>
    ({ lead: { workerMode: "full" }, tasks: [{ id: "t1" }], ...over }) as never;

  test("follows the Lead's setting for any task", () => {
    expect(workerModeFor(state(), { taskId: "t1" })).toBe("full");
    expect(workerModeFor(state({ lead: { workerMode: "auto" } }), { taskId: "t1" })).toBe("auto");
    expect(workerModeFor(state({ lead: { workerMode: "default" } }), { taskId: "t1" })).toBe("default");
  });

  test("a missing task and a missing Lead read as the vendor's default, which asks", () => {
    expect(workerModeFor(state(), { taskId: "nope" })).toBe("default");
    expect(workerModeFor(state({ lead: undefined }), { taskId: "t1" })).toBe("default");
  });
});

test("a worker's launch profile carries the computed mode", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  expect(rig.svc.workerProfile(workerId)!.mode).toBe("auto");
  await rig.svc.request({ kind: "set_worker_mode", mode: "full" } as never, LOCAL);
  expect(rig.svc.workerProfile(workerId)!.mode).toBe("full");
  await rig.svc.request({ kind: "set_worker_mode", mode: "default" } as never, LOCAL);
  expect(rig.svc.workerProfile(workerId)!.mode).toBe("default");
  expect(LeadStoreStateSchema.shape.workers.element.shape.profile.shape).not.toHaveProperty("mode");
});

test("a change reaches every running worker with the mode computed for it now", async () => {
  const applied: [string, string][] = [];
  rig = makeRig({ applyWorkerMode: (id, mode) => applied.push([id, mode]) });
  const { workerId } = await working(rig);
  await rig.svc.request({ kind: "set_worker_mode", mode: "full" } as never, LOCAL);
  expect(applied).toEqual([[workerId, "full"]]);
  await rig.svc.request({ kind: "set_worker_mode", mode: "default" } as never, LOCAL);
  expect(applied).toEqual([[workerId, "full"], [workerId, "default"]]);
});

test("overlapping changes leave the running worker in the stored mode", async () => {
  const applied: [string, string][] = [];
  rig = makeRig({ applyWorkerMode: (id, mode) => applied.push([id, mode]) });
  const { workerId } = await working(rig);
  // The starting mode is auto: a diff against the mode read before the lock
  // would skip the second request and strand the worker in default.
  await Promise.all([
    rig.svc.request({ kind: "set_worker_mode", mode: "default" } as never, LOCAL),
    rig.svc.request({ kind: "set_worker_mode", mode: "auto" } as never, LOCAL),
  ]);
  expect(rig.svc.state().lead!.workerMode).toBe("auto");
  expect(applied.filter(([id]) => id === workerId).at(-1)).toEqual([workerId, "auto"]);
});

test("a failing apply is logged and does not fail the user's change", async () => {
  rig = makeRig({ applyWorkerMode: () => { throw new Error("driver gone"); } });
  await working(rig);
  await rig.svc.request({ kind: "set_worker_mode", mode: "full" } as never, LOCAL);
  expect(rig.svc.state().lead!.workerMode).toBe("full");
});

test("the set-config guard accepts the vendor mode of the worker's current mode and no other", async () => {
  rig = makeRig({ workerChatMode: (_tool, mode) => MODES[mode] });
  const { workerId } = await working(rig);
  const row = { id: workerId, leadTaskId: "t", tool: "claude-code" };
  const verdict = (value: string) =>
    leadVerbRefusal(row, "agent:set-config", { key: "mode", value }, { local: true }, rig.svc.guardContext())?.code ?? null;
  expect(verdict("auto")).toBeNull();
  expect(verdict("default")).toBe("LEAD_WORKER_GATED");
  await rig.svc.request({ kind: "set_worker_mode", mode: "default" } as never, LOCAL);
  expect(verdict("default")).toBeNull();
  expect(verdict("auto")).toBe("LEAD_WORKER_GATED");
  await rig.svc.request({ kind: "set_worker_mode", mode: "full" } as never, LOCAL);
  expect(verdict("bypassPermissions")).toBeNull();
  expect(verdict("auto")).toBe("LEAD_WORKER_GATED");
});

test("the state view tells the Lead the mode", async () => {
  const s = { lead: { workerMode: "default" }, tasks: [{ id: "t1", title: "T", state: "working", goals: [], afterTaskIds: [] }], decisions: [], userMessages: [], needsYou: [], approvals: [], workers: [], todos: { keepGoing: false } } as never;
  expect(leadStateView(s, ["t1"], Date.now())!.workerMode).toBe("default");
});

test("get_state carries the mode", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  await rig.svc.request({ kind: "set_worker_mode", mode: "full" } as never, LOCAL);
  const r = await rig.call(id, "get_state");
  expect(JSON.stringify(r)).toContain('"workerMode":"full"');
});
