import { afterEach, describe, expect, test } from "bun:test";
import { appendFileSync, existsSync, mkdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DAY_MS, type LeadKeptCopies, type LeadStoreState } from "../../src/lead/contracts";
import { autoCloseFinished } from "../../src/lead/commands/tasks";
import type { LeadCtx } from "../../src/lead/service";
import { LOCAL, REMOTE, commitIn, git, makeRig, working, type Rig } from "./support";

const START = 10 * DAY_MS;
const HOUR = 3_600_000;
const clock = { t: START };
const holds: { fail: string | null } = { fail: null };
const removals: { checkoutId: string; deleteBranch?: boolean }[] = [];

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;
const mutate = (fn: (d: LeadStoreState) => void) => ctxOf().mutate(fn);
const taskOf = (id: string) => rig.svc.state().tasks.find((t) => t.id === id)!;
const workerOf = () => rig.svc.state().workers[0]!;
const heldCards = () => rig.svc.state().needsYou.filter((n) => n.kind === "cleanup_held" && !n.resolvedAt);
const rowOf = (workerId: string) => rig.rows.get(workerId)!;

const pass = async () => {
  await mutate((d) => {
    d.cleanup = { ...d.cleanup, lastPassAt: clock.t - HOUR };
  });
  await autoCloseFinished(ctxOf(), () => false);
};
const later = async (ms: number) => {
  clock.t += ms;
  await pass();
};

/** A closed task whose copy `before` left in the state under test. */
async function closed(before: (cwd: string) => void = () => {}, beforeClose: () => unknown = () => {}) {
  clock.t = START;
  holds.fail = null;
  removals.length = 0;
  rig = makeRig({
    now: () => clock.t,
    worktrees: {
      recordFor: async (_p, id) => rig.records.get(id),
      remove: async ({ checkoutId, deleteBranch }) => {
        if (holds.fail) throw Object.assign(new Error("held"), { code: holds.fail });
        const record = rig.records.get(checkoutId)!;
        removals.push({ checkoutId, deleteBranch });
        rmSync(record.path, { recursive: true, force: true });
        git(rig.repo, "worktree", "prune");
        if (deleteBranch) git(rig.repo, "branch", "-D", record.branch!);
        rig.records.delete(checkoutId);
      },
    },
  });
  appendFileSync(join(rig.repo, ".git", "config"), "[core]\n\tautocrlf = false\n");
  const { id, taskId, workerId } = await working(rig);
  const cwd = workerOf().profile.checkoutPath;
  const branch = workerOf().branch!;
  const checkoutId = rowOf(workerId).checkoutId!;
  before(cwd);
  await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
  await beforeClose();
  await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
  return { id, taskId, workerId, cwd, branch, checkoutId };
}

const untracked = (cwd: string) => writeFileSync(join(cwd, "new.txt"), "x\n");
const detached = (cwd: string) => {
  git(cwd, "checkout", "-q", "--detach");
  commitIn(cwd, "lost.txt");
};
const branches = (name: string) => git(rig.repo, "branch", "--list", name);
const list = async (taskId: string, from = LOCAL) =>
  ((await rig.svc.request({ kind: "list_kept_copies", taskId } as never, from)) as unknown as LeadKeptCopies).copies;
const remove = (taskId: string, copyId: string, seen: string, from = LOCAL) =>
  rig.svc.request({ kind: "remove_kept_copy", taskId, copyId, seen } as never, from) as Promise<any>;
const doneRow = async () =>
  ((await rig.svc.request({ kind: "list_done", offset: 0, limit: 5 } as never, LOCAL)) as any).rows[0];

describe("looking again at a kept copy", () => {
  test("committed since: it goes after a day at one commit, not before, and keeps an unmerged branch", async () => {
    const { taskId, cwd, branch } = await closed(untracked);
    commitIn(cwd, "new.txt", "x\n");
    await later(HOUR);
    expect(workerOf().copyFreeSince).toEqual({ at: clock.t, head: git(cwd, "rev-parse", "HEAD") });
    await later(23 * HOUR);
    expect(removals).toHaveLength(0);
    await later(HOUR);
    expect(removals).toEqual([{ checkoutId: expect.any(String) as never, deleteBranch: false }]);
    expect(workerOf().gone).toBe(true);
    expect(taskOf(taskId).branchesLeft).toEqual([branch]);
    expect(await doneRow()).toMatchObject({ branches: [branch] });
    expect((await doneRow()).copiesKept).toBeUndefined();
  });

  test("a change that is only line endings goes too, and a merged branch leaves the record", async () => {
    const { taskId, cwd, branch } = await closed(untracked);
    expect(await doneRow()).toMatchObject({ copiesKept: 1, branches: [branch] });
    rmSync(join(cwd, "new.txt"));
    writeFileSync(join(cwd, "a.txt"), "a\r\n");
    await later(HOUR);
    await later(DAY_MS);
    expect(removals).toHaveLength(1);
    expect(removals[0]!.deleteBranch).toBe(true);
    expect(taskOf(taskId).branchesLeft).toEqual([]);
    const row = await doneRow();
    expect(row.branches).toEqual([]);
    expect(row.copiesKept).toBeUndefined();
  });

  test("a new commit starts the day again, and so does a time it was not clean", async () => {
    const { cwd } = await closed(untracked);
    rmSync(join(cwd, "new.txt"));
    await later(HOUR);
    await later(20 * HOUR);
    commitIn(cwd, "more.txt");
    await later(5 * HOUR);
    expect(removals).toHaveLength(0);
    expect(workerOf().copyFreeSince!.at).toBe(clock.t);
    untracked(cwd);
    await later(HOUR);
    expect(workerOf().copyFreeSince).toBeUndefined();
    rmSync(join(cwd, "new.txt"));
    await later(DAY_MS);
    expect(removals).toHaveLength(0);
    await later(DAY_MS);
    expect(removals).toHaveLength(1);
  });

  test("a copy stays while its agent's session is open again, running, or the user has stepped in", async () => {
    const { cwd, workerId } = await closed(untracked);
    rmSync(join(cwd, "new.txt"));
    const uses: [() => unknown, () => unknown][] = [
      [() => (rowOf(workerId).archived = false), () => (rowOf(workerId).archived = true)],
      [() => (rowOf(workerId).running = true), () => (rowOf(workerId).running = false)],
      [
        () => mutate((d) => { d.workers[0]!.inControl = { since: 1, via: "typed" }; }),
        () => mutate((d) => { delete d.workers[0]!.inControl; }),
      ],
    ];
    for (const [use, release] of uses) {
      await release();
      await later(HOUR);
      expect(workerOf().copyFreeSince).toBeDefined();
      await use();
      await later(2 * DAY_MS);
      expect(removals).toHaveLength(0);
      expect(workerOf().copyFreeSince).toBeUndefined();
      await release();
    }
  });

  test("a person's own session on the copy keeps it, though no agent owns that session", async () => {
    const { cwd, checkoutId } = await closed(untracked);
    rmSync(join(cwd, "new.txt"));
    rig.rows.set("mine", { id: "mine", name: "Mine", checkoutId } as never);
    await later(HOUR);
    await later(2 * DAY_MS);
    expect(removals).toHaveLength(0);
    rig.rows.get("mine")!.archived = true;
    await later(HOUR);
    await later(DAY_MS);
    expect(removals).toHaveLength(1);
  });

  test("a session opened after the claim still keeps the copy, and nothing is left marked", async () => {
    const { taskId, cwd, workerId } = await closed(untracked);
    rmSync(join(cwd, "new.txt"));
    await later(HOUR);
    const ctx = ctxOf();
    const real = ctx.git;
    (ctx as { git: typeof real }).git = async (dir, args, ...rest) => {
      if (taskOf(taskId).busy && args[0] === "merge-base") rowOf(workerId).archived = false;
      return real(dir, args, ...rest);
    };
    await later(DAY_MS);
    expect(rowOf(workerId).archived).toBe(false);
    expect(removals).toHaveLength(0);
    expect(workerOf().cleanupHeldSince).toBeUndefined();
    expect(workerOf().gone).toBeFalsy();
    expect(taskOf(taskId).busy).toBeUndefined();
  });

  test("a held copy is not removed under a session somebody opened on it, and goes once that is closed", async () => {
    const { cwd, checkoutId } = await closed(untracked);
    rmSync(join(cwd, "new.txt"));
    await later(HOUR);
    holds.fail = "WORKTREE_DELETE_HELD";
    await later(DAY_MS);
    expect(workerOf().cleanupHeldSince).toBeDefined();
    holds.fail = null;
    rig.rows.set("mine", { id: "mine", name: "Mine", checkoutId, running: true } as never);
    await later(HOUR);
    expect(removals).toHaveLength(0);
    expect(workerOf().cleanupHeldSince).toBeDefined();
    Object.assign(rig.rows.get("mine")!, { running: false, archived: true });
    await later(HOUR);
    expect(removals).toHaveLength(1);
  });

  test("a branch that gets a commit while its copy is being removed is kept", async () => {
    const { cwd, branch, taskId } = await closed(untracked);
    rmSync(join(cwd, "new.txt"));
    git(cwd, "checkout", "-q", "--detach");
    await later(HOUR);
    const ctx = ctxOf();
    const real = ctx.git;
    let commit = "";
    (ctx as { git: typeof real }).git = async (dir, args, ...rest) => {
      if (commit === "" && workerOf().cleanupHeldSince !== undefined) {
        git(rig.repo, "checkout", "-q", branch);
        commit = commitIn(rig.repo, "late.txt");
        git(rig.repo, "checkout", "-q", "-");
      }
      return real(dir, args, ...rest);
    };
    await later(DAY_MS);
    expect(removals).toEqual([{ checkoutId: expect.any(String) as never, deleteBranch: false }]);
    expect(git(rig.repo, "rev-parse", branch)).toBe(commit);
    expect(taskOf(taskId).branchesLeft).toEqual([branch]);
  });

  test("control the user took does not outlive the close, where it could not be given back", async () => {
    const { taskId, workerId, cwd } = await closed(untracked, () =>
      mutate((d) => { d.workers[0]!.inControl = { since: 1, via: "typed" }; }));
    expect(workerOf().inControl).toBeUndefined();
    rig.svc.onUserPromptToWorker(workerId, "one more thing");
    await new Promise((r) => setTimeout(r, 200));
    expect(workerOf().inControl).toBeUndefined();
    expect((await list(taskId))[0]).toMatchObject({ path: cwd, inUse: false });
  });

  for (const [name, before] of [["uncommitted", untracked], ["no_branch", detached]] as const) {
    test(`a ${name} copy stays for good`, async () => {
      await closed(before);
      for (let i = 0; i < 3; i++) await later(10 * DAY_MS);
      expect(removals).toHaveLength(0);
      expect(workerOf().copyFreeSince).toBeUndefined();
    });
  }

  test("an unowned copy stays for good", async () => {
    const { checkoutId, cwd } = await closed(untracked);
    rmSync(join(cwd, "new.txt"));
    rig.records.get(checkoutId)!.leadOwnerTaskId = "other";
    await later(HOUR);
    await later(10 * DAY_MS);
    expect(removals).toHaveLength(0);
    expect(existsSync(cwd)).toBe(true);
  });

  test("a pass that changes nothing writes only its own start", async () => {
    await closed(untracked);
    await later(HOUR);
    const ctx = ctxOf();
    const real = ctx.mutate.bind(ctx);
    let writes = 0;
    (ctx as { mutate: unknown }).mutate = (fn: never, opts: never) => {
      writes += 1;
      return real(fn, opts);
    };
    clock.t += HOUR;
    await autoCloseFinished(ctx, () => false);
    expect(writes).toBe(1);
  });

  test("a folder and record that are both gone need no wait", async () => {
    const { taskId, cwd } = await closed(untracked);
    rig.records.clear();
    rmSync(cwd, { recursive: true, force: true });
    await later(HOUR);
    expect(workerOf().gone).toBe(true);
    expect(await list(taskId)).toEqual([]);
  });

  test("a missing folder whose record still exists stays", async () => {
    const { cwd } = await closed(untracked);
    rmSync(cwd, { recursive: true, force: true });
    await later(HOUR);
    await later(10 * DAY_MS);
    expect(removals).toHaveLength(0);
    expect(workerOf().gone).toBeFalsy();
  });
});

describe("listing the kept copies", () => {
  test("says what would be lost", async () => {
    const { taskId, cwd, branch, checkoutId } = await closed(untracked);
    expect(await list(taskId)).toEqual([
      { copyId: checkoutId, path: cwd, branch, reason: "uncommitted", changedFiles: 1, inUse: false, removable: true, seen: expect.any(String) },
    ]);
  });

  test("names the commit no branch has, also for an uncommitted copy", async () => {
    const { taskId, cwd } = await closed(detached);
    const head = git(cwd, "rev-parse", "HEAD");
    expect((await list(taskId))[0]).toMatchObject({ reason: "no_branch", looseCommit: head });
    untracked(cwd);
    expect((await list(taskId))[0]).toMatchObject({ reason: "uncommitted", looseCommit: head });
    git(rig.repo, "branch", "saved", head);
    expect((await list(taskId))[0]!.looseCommit).toBeUndefined();
  });

  test("a held copy says what would be lost, and files its removal already deleted are not counted", async () => {
    const { taskId, cwd, workerId } = await closed(untracked);
    rmSync(join(cwd, "new.txt"));
    await mutate((d) => { d.workers[0]!.cleanupHeldSince = clock.t; });
    rmSync(join(cwd, "a.txt"));
    expect((await list(taskId))[0]).toMatchObject({ reason: "held", removable: true });
    untracked(cwd);
    expect((await list(taskId))[0]).toMatchObject({ reason: "uncommitted", changedFiles: 1 });
    rmSync(join(cwd, "new.txt"));
    detached(cwd);
    expect((await list(taskId))[0]).toMatchObject({ reason: "no_branch", looseCommit: git(cwd, "rev-parse", "HEAD") });
    rmSync(join(cwd, ".git"));
    expect((await list(taskId))[0]!.reason).toBe("unreadable");
    expect(rowOf(workerId)).toBeDefined();
  });

  test("names the commit no branch has when the folder is missing", async () => {
    const { taskId, cwd } = await closed(detached);
    const head = git(cwd, "rev-parse", "HEAD");
    rmSync(cwd, { recursive: true, force: true });
    const [copy] = await list(taskId);
    expect(copy).toMatchObject({ reason: "missing", looseCommit: head, removable: true });
    git(rig.repo, "branch", "saved", head);
    expect((await list(taskId))[0]!.looseCommit).toBeUndefined();
  });

  test("a missing folder whose commits are on its branch names no loose commit", async () => {
    const { taskId, cwd } = await closed((c) => { commitIn(c, "b.txt"); untracked(c); });
    rmSync(cwd, { recursive: true, force: true });
    const [copy] = await list(taskId);
    expect(copy!.reason).toBe("missing");
    expect(copy!.looseCommit).toBeUndefined();
  });

  test("a repository inside the copy changes what was seen when a file or commit in it does, and gives no file count", async () => {
    const { taskId, cwd } = await closed((c) => {
      const nested = join(c, "nested");
      mkdirSync(join(nested, "src"), { recursive: true });
      git(nested, "init", "-q");
      writeFileSync(join(nested, "src", "a.txt"), "one\n");
    });
    const nested = join(cwd, "nested");
    const seen = async () => (await list(taskId))[0]!;
    const first = await seen();
    expect(first.reason).toBe("uncommitted");
    expect(first.changedFiles).toBeUndefined();
    expect((await seen()).seen).toBe(first.seen);
    writeFileSync(join(nested, "src", "a.txt"), "one and more\n");
    const second = await seen();
    expect(second.seen).not.toBe(first.seen);
    await expect(remove(taskId, first.copyId, first.seen)).rejects.toMatchObject({ code: "COPY_CHANGED" });
    commitIn(nested, "b.txt");
    const third = await seen();
    git(nested, "branch", "other");
    expect(new Set([first.seen, second.seen, third.seen, (await seen()).seen]).size).toBe(4);
  });

  test("missing, unowned, free and in use", async () => {
    const { taskId, cwd, workerId, checkoutId } = await closed(untracked);
    rmSync(join(cwd, "new.txt"));
    expect((await list(taskId))[0]).toMatchObject({ reason: "free", inUse: false, removable: true });
    rowOf(workerId).archived = false;
    expect((await list(taskId))[0]).toMatchObject({ inUse: true, removable: true });
    rig.records.get(checkoutId)!.leadOwnerTaskId = "other";
    expect((await list(taskId))[0]).toMatchObject({ reason: "unowned", removable: false });
    rig.records.get(checkoutId)!.leadOwnerTaskId = taskId;
    rmSync(cwd, { recursive: true, force: true });
    expect((await list(taskId))[0]).toMatchObject({ reason: "missing", removable: true });
  });

  test("works from the phone with the orchestrator closed, and refuses other tasks", async () => {
    const { taskId } = await closed();
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    expect(await list(taskId, REMOTE)).toEqual([]);
    await expect(list("nope")).rejects.toMatchObject({ code: "UNKNOWN_TASK" });
    await mutate((d) => { delete d.tasks[0]!.closedAt; });
    await expect(list(taskId)).rejects.toMatchObject({ code: "TASK_NOT_FINISHED" });
    await expect(remove(taskId, "x", "y")).rejects.toMatchObject({ code: "TASK_NOT_FINISHED" });
  });
});

describe("removing a kept copy", () => {
  test("removes uncommitted work the user has seen, keeps the branch and settles the record", async () => {
    const { taskId, cwd, branch } = await closed(untracked);
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    const [copy] = await list(taskId);
    expect(await remove(taskId, copy!.copyId, copy!.seen, REMOTE)).toEqual({ removed: 1, copies: [] });
    expect(existsSync(cwd)).toBe(false);
    expect(removals[0]!.deleteBranch).toBe(false);
    expect(branches(branch)).toContain(branch);
    expect(workerOf().gone).toBe(true);
    expect(workerOf().cleanupHeldSince).toBeUndefined();
    expect(taskOf(taskId).busy).toBeUndefined();
    expect(await doneRow()).toMatchObject({ branches: [branch] });
    expect((await doneRow()).copiesKept).toBeUndefined();
  });

  test("an edit to a file that is already changed refuses the removal", async () => {
    const { taskId, cwd } = await closed(untracked);
    const [copy] = await list(taskId);
    writeFileSync(join(cwd, "new.txt"), "more work\n");
    await expect(remove(taskId, copy!.copyId, copy!.seen)).rejects.toMatchObject({ code: "COPY_CHANGED" });
    expect(removals).toHaveLength(0);
    expect(taskOf(taskId).busy).toBeUndefined();
    const [again] = await list(taskId);
    expect(await remove(taskId, again!.copyId, again!.seen)).toMatchObject({ removed: 1 });
  });

  test("an edit made just before the folder is touched still refuses", async () => {
    const { taskId, cwd, workerId } = await closed(untracked);
    const [copy] = await list(taskId);
    const ctx = ctxOf();
    const real = ctx.git;
    (ctx as { git: typeof real }).git = async (dir, args, ...rest) => {
      if (workerOf().cleanupHeldSince !== undefined) writeFileSync(join(cwd, "new.txt"), "typed just now\n");
      return real(dir, args, ...rest);
    };
    await expect(remove(taskId, copy!.copyId, copy!.seen)).rejects.toMatchObject({ code: "COPY_CHANGED" });
    expect(removals).toHaveLength(0);
    expect(workerOf().cleanupHeldSince).toBeUndefined();
    expect(rig.rows.has(workerId)).toBe(true);
    expect(taskOf(taskId).busy).toBeUndefined();
  });

  test("refuses a copy in use, one that is not this task's and one that is not there", async () => {
    const { taskId, workerId, checkoutId } = await closed(untracked);
    const [copy] = await list(taskId);
    rowOf(workerId).archived = false;
    await expect(remove(taskId, copy!.copyId, copy!.seen)).rejects.toMatchObject({ code: "COPY_IN_USE" });
    rowOf(workerId).archived = true;
    rig.records.get(checkoutId)!.leadOwnerTaskId = "other";
    await expect(remove(taskId, copy!.copyId, copy!.seen)).rejects.toMatchObject({ code: "COPY_NOT_OWNED" });
    await expect(remove(taskId, "nope", copy!.seen)).rejects.toMatchObject({ code: "COPY_NOT_FOUND" });
    expect(removals).toHaveLength(0);
    expect(taskOf(taskId).busy).toBeUndefined();
  });

  test("a failed removal leaves the copy listed and removable, with no card", async () => {
    const { taskId, workerId } = await closed(untracked);
    const [copy] = await list(taskId);
    holds.fail = "WORKTREE_DELETE_HELD";
    await expect(remove(taskId, copy!.copyId, copy!.seen)).rejects.toMatchObject({ code: "COPY_HELD" });
    expect(heldCards()).toHaveLength(0);
    expect(workerOf().cleanupHeldSince).toBeUndefined();
    expect(workerOf().gone).toBeFalsy();
    expect(rig.rows.has(workerId)).toBe(true);
    expect(taskOf(taskId).busy).toBeUndefined();
    expect((await list(taskId))[0]).toEqual(copy!);
    holds.fail = null;
    expect(await remove(taskId, copy!.copyId, copy!.seen)).toMatchObject({ removed: 1 });
  });

  test("a held copy can be removed, which clears its card", async () => {
    const { taskId, cwd } = await closed(untracked);
    rmSync(join(cwd, "new.txt"));
    holds.fail = "WORKTREE_DELETE_HELD";
    await later(HOUR);
    await later(DAY_MS);
    await later(DAY_MS);
    expect(heldCards()).toHaveLength(1);
    const [copy] = await list(taskId);
    expect(copy).toMatchObject({ reason: "held", removable: true });
    holds.fail = null;
    await remove(taskId, copy!.copyId, copy!.seen);
    expect(heldCards()).toHaveLength(0);
    expect(workerOf().gone).toBe(true);
  });

  test("a missing folder can be removed", async () => {
    const { taskId, cwd, branch } = await closed(untracked);
    rmSync(cwd, { recursive: true, force: true });
    const [copy] = await list(taskId);
    expect(await remove(taskId, copy!.copyId, copy!.seen)).toMatchObject({ removed: 1 });
    expect(removals[0]!.deleteBranch).toBe(false);
    expect(branches(branch)).toContain(branch);
  });
});

test("the user's Retry on a held copy goes on when the open session is on another of the task's copies", async () => {
  const { taskId, workerId, cwd } = await closed(() => {}, () => void (holds.fail = "WORKTREE_DELETE_HELD"));
  const card = heldCards()[0]!;
  holds.fail = null;
  rig.rows.set("other", { ...rowOf(workerId), id: "other", checkoutId: "other-copy", archived: false });
  await mutate((d) => {
    const { cleanupHeldSince: _, ...row } = d.workers[0]!;
    d.workers.push({ ...row, sessionId: "other", profile: { ...row.profile, checkoutPath: join(cwd, "..", "other") } });
  });
  await rig.svc.request({ kind: "answer_needs_you", needsYouId: card.id, choice: "retry" } as never, LOCAL);
  expect(existsSync(cwd)).toBe(false);
  expect(heldCards()).toHaveLength(0);
  expect(rig.svc.state().workers.find((w) => w.sessionId === "other" && w.taskId === taskId)!.gone).toBeFalsy();
});

test("the user's Retry on a held copy waits for a session that is open on it", async () => {
  const { workerId, cwd } = await closed(() => {}, () => void (holds.fail = "WORKTREE_DELETE_HELD"));
  const card = heldCards()[0]!;
  holds.fail = null;
  rowOf(workerId).archived = false;
  const retry = () => rig.svc.request({ kind: "answer_needs_you", needsYouId: card.id, choice: "retry" } as never, LOCAL);
  await expect(retry()).rejects.toMatchObject({ code: "COPY_IN_USE" });
  expect(existsSync(cwd)).toBe(true);
  expect(heldCards()).toHaveLength(1);
  rowOf(workerId).archived = true;
  await retry();
  expect(existsSync(cwd)).toBe(false);
  expect(heldCards()).toHaveLength(0);
});
