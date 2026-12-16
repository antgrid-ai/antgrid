import { afterEach, expect, test } from "bun:test";
import { LOCAL, git, makeRig, openLeadRow, provenTask, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

test("closing a task that is still running is refused", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "fix the login bug" } as never, LOCAL);
  await rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [String(said.messageId)],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: String(said.messageId), proof: { kind: "report" }, expects: "the commit that fixes it" }],
  });
  const taskId = rig.svc.state().tasks[0]!.id;
  await expect(rig.svc.request({ kind: "close_task", taskId } as never, LOCAL)).rejects.toMatchObject({ code: "TASK_NOT_FINISHED" });
});

test("a cancelled task's clean merged copy is removed and an unmerged one is kept", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "fix the login bug" } as never, LOCAL);
  const msgId = String(said.messageId);
  await rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" }, expects: "the commit that fixes it" }],
  });
  const taskId = rig.svc.state().tasks[0]!.id;
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
  const w = rig.svc.state().workers[0]!;
  // Unmerged commit in the copy.
  const { writeFileSync } = await import("node:fs");
  const { join } = await import("node:path");
  writeFileSync(join(w.profile.checkoutPath, "b.txt"), "b\n");
  git(w.profile.checkoutPath, "add", ".");
  git(w.profile.checkoutPath, "-c", "user.email=t@e.com", "-c", "user.name=t", "commit", "-q", "-m", "work");

  const cancel = await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
  expect(cancel).toBeDefined();
  expect(rig.svc.state().tasks[0]!.state).toBe("cancelled");
  const preview = await rig.svc.closePreview(taskId);
  expect(preview.kept[0]!.reason).toBe("unmerged");
  await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
  expect(rig.removed).toHaveLength(0);
  expect(rig.svc.state().tasks.find((t) => t.id === taskId)?.closedAt).toBeDefined();
  expect(git(rig.repo, "branch", "--list", w.branch!)).toContain(w.branch!);
});

// ---------------------------------------------------------------------------

import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { DONE_AUTO_CLOSE_MS } from "../../src/lead/contracts";

const clock = { t: 1_000_000 };
const holds: { fail: string | null } = { fail: null };

async function cancelledWithWorker(over: { commit?: boolean } = {}) {
  holds.fail = null;
  clock.t = 1_000_000;
  rig = makeRig({
    now: () => clock.t,
    worktrees: {
      recordFor: async (_p, id) => rig.records.get(id),
      remove: async ({ checkoutId }) => {
        if (holds.fail) throw Object.assign(new Error("held"), { code: holds.fail });
        rig.removed.push(checkoutId);
        rig.records.delete(checkoutId);
      },
    },
  });
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "fix the login bug" } as never, LOCAL);
  const msgId = String(said.messageId);
  await rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" }, expects: "the commit that fixes it" }],
  });
  const taskId = rig.svc.state().tasks[0]!.id;
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
  const w = rig.svc.state().workers[0]!;
  if (over.commit) {
    writeFileSync(join(w.profile.checkoutPath, "b.txt"), "b\n");
    git(w.profile.checkoutPath, "add", ".");
    git(w.profile.checkoutPath, "-c", "user.email=t@e.com", "-c", "user.name=t", "commit", "-q", "-m", "work");
  }
  await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
  return { id, taskId, w };
}

const mutateOf = (r: Rig) => (r.svc as unknown as { ctx: { mutate(fn: (d: any) => void): Promise<void> } }).ctx.mutate;

test("close_task is TASK_BUSY under another claim", async () => {
  const { taskId } = await cancelledWithWorker();
  await mutateOf(rig)((d) => { d.tasks.find((t: any) => t.id === taskId).busy = { op: "close_task", attemptId: "x", since: 1 }; });
  await expect(rig.svc.request({ kind: "close_task", taskId } as never, LOCAL)).rejects.toMatchObject({ code: "TASK_BUSY" });
  expect(rig.removed).toHaveLength(0);
});

test("close_preview counts clean merged copies and keeps unmerged work", async () => {
  const clean = await cancelledWithWorker();
  expect((await rig.svc.closePreview(clean.taskId)).removable).toBe(1);
  rig.cleanup();
  const dirty = await cancelledWithWorker({ commit: true });
  const preview = await rig.svc.closePreview(dirty.taskId);
  expect(preview.removable).toBe(0);
  expect(preview.kept[0]!.reason).toBe("unmerged");
});

test("close_task removes merged copies and their rows", async () => {
  const { taskId, w } = await cancelledWithWorker();
  const out = await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
  expect(out.removed).toBe(1);
  expect(rig.removed).toHaveLength(1);
  expect(rig.svc.state().workers.find((x) => x.sessionId === w.sessionId)!.gone).toBe(true);
  expect(rig.svc.state().tasks.find((t) => t.id === taskId)!.closedAt).toBeDefined();
});

test("a held removal keeps the copy and raises cleanup_held; a retry removes it and resolves the item", async () => {
  const { taskId } = await cancelledWithWorker();
  holds.fail = "WORKTREE_DELETE_HELD";
  await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
  expect(rig.removed).toHaveLength(0);
  const held = rig.svc.state().needsYou.find((n) => n.kind === "cleanup_held" && !n.resolvedAt)!;
  expect(held).toBeDefined();
  holds.fail = null;
  await rig.svc.request({ kind: "answer_needs_you", needsYouId: held.id, choice: "retry" } as never, LOCAL);
  expect(rig.removed).toHaveLength(1);
  expect(rig.svc.state().needsYou.find((n) => n.id === held.id)!.resolvedAt).toBeDefined();
  expect(rig.svc.state().needsYou.some((n) => n.kind === "cleanup_held" && !n.resolvedAt)).toBe(false);
});

test("a failed retry raises a new cleanup_held", async () => {
  const { taskId } = await cancelledWithWorker();
  holds.fail = "WORKTREE_DELETE_HELD";
  await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
  const first = rig.svc.state().needsYou.find((n) => n.kind === "cleanup_held" && !n.resolvedAt)!;
  await rig.svc.request({ kind: "answer_needs_you", needsYouId: first.id, choice: "retry" } as never, LOCAL);
  const open = rig.svc.state().needsYou.filter((n) => n.kind === "cleanup_held" && !n.resolvedAt);
  expect(open).toHaveLength(1);
  expect(open[0]!.id).not.toBe(first.id);
  expect(rig.svc.state().tasks.find((t) => t.id === taskId)!.busy).toBeUndefined();
});

test("a task finished seven days ago closes itself on the check", async () => {
  const { taskId } = await cancelledWithWorker();
  const autoClose = (rig.svc as unknown as { ctx: any }).ctx;
  const { autoCloseFinished } = await import("../../src/lead/commands/tasks");
  expect(await autoCloseFinished(autoClose)).toEqual([]);
  clock.t += DONE_AUTO_CLOSE_MS + 1;
  expect(await autoCloseFinished(autoClose)).toEqual([taskId]);
  expect(rig.svc.state().tasks.find((t) => t.id === taskId)!.closedAt).toBeDefined();
});

test("the interval check closes a due task and skips a busy one", async () => {
  const { taskId } = await cancelledWithWorker();
  rig.svc.dispose();
  const again = new (rig.svc.constructor as typeof import("../../src/lead/service").LeadService)({
    projectId: "p", projectPath: rig.repo, abDir: rig.abDir,
    sessions: { get: (i) => rig.rows.get(i), list: () => [...rig.rows.values()], create: () => { throw new Error("no"); }, start: () => {}, stop: () => {}, archive: () => {}, delete: () => true, isRunning: () => false, isLiveRun: () => false },
    worktrees: { recordFor: async (_p, c) => rig.records.get(c), remove: async ({ checkoutId }) => { rig.removed.push(checkoutId); } },
    delivery: { busDeliverable: () => true }, inject: () => "submitted" as never, answerPermission: () => {}, answerQuestion: () => {},
    leadToolStatus: () => "ok", now: () => clock.t, autoCloseIntervalMs: 10,
  });
  try {
    await again.start();
    await mutateOf({ svc: again } as never)((d) => { d.tasks.find((t: any) => t.id === taskId).busy = { op: "close_task", attemptId: "x", since: 1 }; });
    clock.t += DONE_AUTO_CLOSE_MS + 1;
    await new Promise((r) => setTimeout(r, 80));
    expect(again.state().tasks.find((t) => t.id === taskId)!.closedAt).toBeUndefined();
    await mutateOf({ svc: again } as never)((d) => { delete d.tasks.find((t: any) => t.id === taskId).busy; });
    await new Promise((r) => setTimeout(r, 120));
    expect(again.state().tasks.find((t) => t.id === taskId)!.closedAt).toBeDefined();
  } finally {
    again.dispose();
  }
});

test("dispose clears the auto-close interval", async () => {
  await cancelledWithWorker();
  rig.svc.dispose();
  const again = new (rig.svc.constructor as typeof import("../../src/lead/service").LeadService)({
    projectId: "p", projectPath: rig.repo, abDir: rig.abDir,
    sessions: { get: () => undefined, list: () => [], create: () => { throw new Error("no"); }, start: () => {}, stop: () => {}, archive: () => {}, delete: () => true, isRunning: () => false, isLiveRun: () => false },
    worktrees: { recordFor: async () => undefined, remove: async () => {} },
    delivery: { busDeliverable: () => true }, inject: () => "submitted" as never, answerPermission: () => {}, answerQuestion: () => {},
    leadToolStatus: () => "ok", autoCloseIntervalMs: 10,
  });
  await again.start();
  expect((again as unknown as { timer: unknown }).timer).not.toBeNull();
  again.dispose();
  expect((again as unknown as { timer: unknown }).timer).toBeNull();
});

test("a copy whose tip is already in the base is removed with its branch", async () => {
  const removals: { checkoutId: string; deleteBranch?: boolean }[] = [];
  rig = makeRig({
    worktrees: {
      recordFor: async (_p, id) => rig.records.get(id),
      remove: async (a: { checkoutId: string; deleteBranch?: boolean }) => {
        removals.push(a);
        rig.removed.push(a.checkoutId);
      },
    },
  });
  const t = await provenTask(rig, { merge: false });
  await rig.svc.request({ kind: "cancel_task", taskId: t.taskId, confirmed: true } as never, LOCAL);
  await rig.svc.request({ kind: "close_task", taskId: t.taskId } as never, LOCAL);
  expect(removals).toHaveLength(1);
  expect(removals[0]!.deleteBranch).toBe(true);
});

test("a branch the user named is never deleted with its copy", async () => {
  const removals: { checkoutId: string; deleteBranch?: boolean }[] = [];
  rig = makeRig({
    worktrees: {
      recordFor: async (_p, id) => rig.records.get(id),
      remove: async (a: { checkoutId: string; deleteBranch?: boolean }) => {
        removals.push(a);
        rig.removed.push(a.checkoutId);
      },
    },
  });
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "fix the login bug on a branch called fix/login" } as never, LOCAL);
  const msgId = String(said.messageId);
  const made = await rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" }, expects: "the commit" }],
    newBranch: { name: "fix/login", userMessageId: msgId },
  });
  expect(made.ok).toBe(true);
  const taskId = rig.svc.state().tasks[0]!.id;
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
  expect(rig.svc.state().workers[0]!.branch).toBe("fix/login");
  await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
  await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
  expect(removals).toHaveLength(1);
  expect(removals[0]!.deleteBranch).toBe(false);
  expect(git(rig.repo, "branch", "--list", "fix/login")).toContain("fix/login");
});
