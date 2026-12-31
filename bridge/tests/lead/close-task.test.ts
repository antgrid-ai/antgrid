import { afterEach, expect, test } from "bun:test";
import { LOCAL, git, handOverPort, makeRig, openLeadRow, type Rig } from "./support";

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

const clock = { t: 1_000_000 };
const holds: { fail: string | null } = { fail: null };

async function cancelledWithWorker() {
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
  await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
  return { taskId };
}

const mutateOf = (r: Rig) => (r.svc as unknown as { ctx: { mutate(fn: (d: any) => void): Promise<void> } }).ctx.mutate;

test("close_task is TASK_BUSY under another claim", async () => {
  const { taskId } = await cancelledWithWorker();
  await mutateOf(rig)((d) => { d.tasks.find((t: any) => t.id === taskId).busy = { op: "close_task", attemptId: "x", since: 1 }; });
  await expect(rig.svc.request({ kind: "close_task", taskId } as never, LOCAL)).rejects.toMatchObject({ code: "TASK_BUSY" });
  expect(rig.removed).toHaveLength(0);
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

test("dispose clears the timer", async () => {
  rig = makeRig();
  rig.svc.dispose();
  const again = new (rig.svc.constructor as typeof import("../../src/lead/service").LeadService)({
    projectId: "p", projectPath: rig.repo, abDir: rig.abDir,
    sessions: { get: () => undefined, list: () => [], create: () => { throw new Error("no"); }, forkLead: () => { throw new Error("no"); }, start: () => {}, stop: () => {}, archive: () => {}, delete: () => true, isRunning: () => false, isLiveRun: () => false, ...handOverPort(rig, []) },
    worktrees: { recordFor: async () => undefined, remove: async () => {} },
    delivery: { busDeliverable: () => true }, inject: () => "submitted" as never, answerPermission: () => {}, answerQuestion: () => {},
    leadToolStatus: () => "ok", tickIntervalMs: 10,
  });
  await again.start();
  expect((again as unknown as { timer: unknown }).timer).not.toBeNull();
  again.dispose();
  expect((again as unknown as { timer: unknown }).timer).toBeNull();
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
