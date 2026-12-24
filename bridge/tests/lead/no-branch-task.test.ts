import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { ensureEvidenceInbox, evidenceInboxDir } from "../../src/lead/evidence";
import { LOCAL, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);
type Mutator = { mutate<T>(fn: (d: any) => T, opts?: unknown): Promise<T> };
const ctxOf = () => (rig.svc as unknown as { ctx: Mutator }).ctx;

const TEXT = "look into why the login test is flaky, change nothing";

async function say(): Promise<string> {
  return String((await rig.svc.request({ kind: "say", text: TEXT } as never, LOCAL)).messageId);
}

const reportGoal = (msgId: string, over: object = {}) => ({
  title: "Find the cause", quote: "why the login test is flaky", userMessageId: msgId, proof: { kind: "report" }, expects: "the cause named in the report", ...over,
});

async function create(id: string, msgId: string, over: object = {}) {
  return rig.call(id, "create_task", {
    title: "Flaky login", short: "Flaky", areas: ["auth"], userMessageIds: [msgId], goals: [reportGoal(msgId)], noBranch: true, ...over,
  });
}

async function noBranchTask() {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const msgId = await say();
  const made = await create(id, msgId);
  if (!made.ok) throw new Error(`create_task refused: ${JSON.stringify(made)}`);
  const taskId = String((made.result as { taskId: string }).taskId);
  const task = () => rig.svc.state().tasks.find((t) => t.id === taskId)!;
  return { id, msgId, taskId, task };
}

/** A worker row in the project folder, the way a started no-branch worker is recorded. */
async function addProjectWorker(taskId: string, sessionId = "pw1") {
  rig.rows.set(sessionId, { id: sessionId, name: "Reader", tool: "claude-code", leadTaskId: taskId, checkoutId: "main", running: false } as never);
  await ctxOf().mutate((d) => {
    d.workers.push({
      sessionId, taskId, tool: "claude-code", name: "Reader", branch: null, checkoutKind: "project",
      startedAt: 1, wantRunning: false, profile: { checkoutPath: rig.repo },
    });
  });
}

describe("a task without a branch", () => {
  test("is stored with the flag and no base, and start needs no branch check", async () => {
    const { taskId, task } = await noBranchTask();
    expect(task().noBranch).toBe(true);
    expect(task().base).toBeUndefined();
    expect(task().newBranch).toBeUndefined();
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    expect(task().state).toBe("working");
    expect(task().base).toBeUndefined();
  });

  test("start does not mind that the default base branch is gone", async () => {
    const { taskId, task } = await noBranchTask();
    // A detached HEAD has no default base; a branch task could not start from it.
    const { git } = await import("./support");
    git(rig.repo, "checkout", "-q", "--detach");
    git(rig.repo, "branch", "-D", "development");
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    expect(task().state).toBe("working");
  });

  test("refuses base, newBranch and goals that end in a branch", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msgId = await say();
    const base = { branch: "development", quote: "look into", userMessageId: msgId };
    expect(code(await create(id, msgId, { base }))).toBe("NO_BRANCH_TASK");
    expect(code(await create(id, msgId, { newBranch: { name: "scratch" } }))).toBe("NO_BRANCH_TASK");
    expect(code(await create(id, msgId, { goals: [reportGoal(msgId, { proof: { kind: "merge", into: "development" } })] }))).toBe("NO_BRANCH_TASK");
    expect(code(await create(id, msgId, { goals: [reportGoal(msgId, { proof: { kind: "pull_request" } })] }))).toBe("NO_BRANCH_TASK");
    expect(rig.svc.state().tasks).toHaveLength(0);
  });

  test("a branch task is unchanged: it still gets the default base", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msgId = await say();
    const made = await create(id, msgId, { noBranch: undefined });
    expect(made.ok).toBe(true);
    const t = rig.svc.state().tasks[0]!;
    expect(t.noBranch).toBeUndefined();
    expect(t.base?.branch).toBe("development");
  });

  test("add_goal and replace_goal refuse an ending, and so does reopening a done task for one", async () => {
    const { id, msgId, taskId, task } = await noBranchTask();
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const merge = { title: "Merge it", quote: "change nothing", userMessageId: msgId, proof: { kind: "merge", into: "development" }, expects: "merge commit" };
    expect(code(await rig.call(id, "add_goal", { taskId, ...merge }))).toBe("NO_BRANCH_TASK");
    expect(code(await rig.call(id, "replace_goal", { goalId: task().goals[0]!.id, ...merge }))).toBe("NO_BRANCH_TASK");
    await ctxOf().mutate((d) => {
      const t = d.tasks[0];
      t.state = "done";
      t.finishedAt = 5;
      t.goals[0].state = "done";
    });
    const pr = { ...merge, proof: { kind: "pull_request" } };
    expect(code(await rig.call(id, "add_goal", { taskId, ...pr }))).toBe("NO_BRANCH_TASK");
    expect(task().state).toBe("done");
    expect(task().goals).toHaveLength(1);
  });

  test("a report goal can still be added", async () => {
    const { id, msgId, taskId, task } = await noBranchTask();
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const r = await rig.call(id, "add_goal", { taskId, title: "Also this", quote: "change nothing", userMessageId: msgId, proof: { kind: "report" }, expects: "a line" });
    expect(r.ok).toBe(true);
    expect(task().goals).toHaveLength(2);
  });

  test("to-do changes and the user's OK cannot reach it, so it gets no ending and no place in the to-do list", async () => {
    const { id, msgId, taskId, task } = await noBranchTask();
    const merge = { title: "Merge it", quote: "change nothing", userMessageId: msgId, proof: { kind: "merge", into: "development" }, expects: "merge commit" };
    const scope = await rig.call(id, "update_todos", { changes: [{ op: "change_scope", taskId, goals: [merge], why: "w" }] });
    expect(code(scope)).toBe("NO_BRANCH_TASK");
    const split = await rig.call(id, "update_todos", {
      changes: [{ op: "split", taskId, into: [{ title: "A", short: "A", goals: [merge] }, { title: "B", short: "B", goals: [reportGoal(msgId)] }], why: "w" }],
    });
    expect(code(split)).toBe("NO_BRANCH_TASK");
    await expect(rig.svc.request({ kind: "todo_ok", taskId } as never, LOCAL)).rejects.toMatchObject({ code: "NO_BRANCH_TASK" });
    expect(task().goals.map((g) => g.proof.kind)).toEqual(["report"]);
    expect(task().todos?.confirmed).toBeUndefined();
    expect(task().todos?.pending).toBeUndefined();
  });

  test("rewriting a draft whose branch the user picked on the card into one in their folder is refused", async () => {
    rig = makeRig();
    const { git } = await import("./support");
    git(rig.repo, "branch", "feature-x");
    const id = await openLeadRow(rig);
    const msgId = await say();
    const made = await create(id, msgId, { noBranch: undefined });
    if (!made.ok) throw new Error(`create_task refused: ${JSON.stringify(made)}`);
    const taskId = String((made.result as { taskId: string }).taskId);
    await rig.svc.request({ kind: "edit_draft", taskId, base: "feature-x" } as never, LOCAL);
    expect(rig.svc.state().tasks[0]!.base).toMatchObject({ branch: "feature-x", by: "user" });
    expect(code(await create(id, msgId, { replaceDraftId: taskId }))).toBe("NO_BRANCH_TASK");
    const t = rig.svc.state().tasks[0]!;
    expect(t.noBranch).toBeUndefined();
    expect(t.base).toMatchObject({ branch: "feature-x", by: "user" });
  });

  test("the draft card cannot pick a base for it", async () => {
    const { taskId } = await noBranchTask();
    await expect(rig.svc.request({ kind: "edit_draft", taskId, base: "development" } as never, LOCAL)).rejects.toMatchObject({ code: "NO_BRANCH_TASK" });
  });

  test("get_state names the folder and leaves out ahead, behind and dirty counts", async () => {
    const { id, taskId } = await noBranchTask();
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    await addProjectWorker(taskId);
    writeFileSync(join(rig.repo, "mine.txt"), "the user's own edit");
    const r = await rig.call(id, "get_state");
    if (!r.ok) throw new Error("get_state refused");
    const t = (r.result as any).tasks[0];
    expect(t.noBranch).toBe(true);
    expect(t.base).toBeNull();
    expect(t.folder).toContain("project folder");
    const w = t.workers[0];
    expect(w.branch).toBeNull();
    expect(w.folder).toContain("project folder");
    expect(w).not.toHaveProperty("dirtyFiles");
    expect(w).not.toHaveProperty("aheadOfBase");
  });
});

describe("cancelling and closing a task whose worker is in the user's folder", () => {
  async function finished(how: "cancel" | "done") {
    const t = await noBranchTask();
    await rig.svc.request({ kind: "start_task", taskId: t.taskId } as never, LOCAL);
    await addProjectWorker(t.taskId);
    // The user's own uncommitted work in the folder.
    writeFileSync(join(rig.repo, "mine.txt"), "mine");
    if (how === "cancel") {
      const r = await rig.svc.request({ kind: "cancel_task", taskId: t.taskId, confirmed: false } as never, LOCAL);
      expect(r).not.toHaveProperty("needsConfirm");
    } else {
      await ctxOf().mutate((d) => {
        d.tasks[0].state = "done";
        d.tasks[0].finishedAt = 5;
      });
    }
    return t;
  }

  test("cancel does not ask about the user's own changes", async () => {
    const t = await finished("cancel");
    expect(t.task().state).toBe("cancelled");
  });

  test("the close preview counts no copy and keeps nothing", async () => {
    const t = await finished("cancel");
    expect(await rig.svc.closePreview(t.taskId)).toEqual({ removable: 0, branchesKept: [], kept: [], asks: [] });
  });

  test("closing deletes the row, never touches the folder or a worktree, and removes the evidence inbox", async () => {
    const t = await finished("done");
    const inbox = await ensureEvidenceInbox("p", t.taskId);
    expect(inbox).toBe(evidenceInboxDir("p", t.taskId));
    const r = await rig.svc.request({ kind: "close_task", taskId: t.taskId } as never, LOCAL);
    expect(r).toMatchObject({ removed: 0, kept: [] });
    expect(rig.rows.has("pw1")).toBe(false);
    expect(rig.removed).toEqual([]);
    expect(rig.svc.state().workers[0]!.gone).toBe(true);
    expect(rig.svc.state().tasks[0]!.closedAt).toBeDefined();
    expect(existsSync(join(rig.repo, "mine.txt"))).toBe(true);
    expect(existsSync(inbox)).toBe(false);
  });
});
