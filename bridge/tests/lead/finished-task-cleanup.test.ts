import { afterEach, describe, expect, test } from "bun:test";
import { appendFileSync, existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { LEAD_TOOL_SPECS, DAY_MS, CLEANUP_HELD_CARD_MS, MAX_FINISHED_TASKS_KEPT, MAX_WORKERS_STORED, type LeadStoreState } from "../../src/lead/contracts";
import { raiseNeedsYou, autoCloseFinished, closeFinishedTask, setCleanupAfter } from "../../src/lead/commands/tasks";
import type { LeadCtx } from "../../src/lead/service";
import { LeadService } from "../../src/lead/service";
import { LOCAL, REMOTE, commitIn, draftTask, git, makeRig, openLeadRow, restartedService, until, working, type Rig } from "./support";

const START = 10 * DAY_MS;
const HOUR = 3_600_000;
const clock = { t: START };
const holds: { fail: string | null; wipeGit: string | null; onRemove?: () => void } = { fail: null, wipeGit: null };
const removals: { checkoutId: string; deleteBranch?: boolean }[] = [];
/** Whether each removal attempt, held or not, may kill what holds the folder. */
const evicts: (boolean | undefined)[] = [];

let rig: Rig;
let extras: LeadService[] = [];
afterEach(() => {
  for (const x of extras) x.dispose();
  extras = [];
  rig?.cleanup();
});

const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;
const mutate = (fn: (d: LeadStoreState) => void) => ctxOf().mutate(fn);
const taskOf = (id: string) => rig.svc.state().tasks.find((t) => t.id === id)!;
const closesAtOf = (id: string) => (rig.svc.wire().tasks.find((t) => t.id === id) as { closesAt?: number } | undefined)?.closesAt;
const rawPass = () => autoCloseFinished(ctxOf(), () => false);
/** A bridge that has been up all along: its last pass was an hour ago, so nothing gets extra days. */
const passedLately = () => mutate((d) => {
  d.cleanup = { ...d.cleanup, lastPassAt: clock.t - HOUR };
});
const pass = async () => {
  await passedLately();
  await rawPass();
};

const worktrees = () => ({
  recordFor: async (_p: string, id: string) => rig.records.get(id),
  remove: async (a: { checkoutId: string; deleteBranch?: boolean; evictHolders?: boolean }) => {
    evicts.push(a.evictHolders);
    holds.onRemove?.();
    // Git deletes the checkout's `.git` even when it cannot delete the folder the machine holds.
    if (holds.fail && holds.wipeGit) rmSync(join(holds.wipeGit, ".git"), { force: true });
    if (holds.fail) throw Object.assign(new Error("held"), { code: holds.fail });
    removals.push({ checkoutId: a.checkoutId, deleteBranch: a.deleteBranch });
    rig.removed.push(a.checkoutId);
    rig.records.delete(a.checkoutId);
  },
});

/** The setting starts a pass of its own, which must be over before the test moves the clock. */
async function setPeriod(days: 1 | 3 | 5 | 7 | null) {
  await rig.svc.request({ kind: "set_cleanup_after", days } as never, LOCAL);
  await (rig.svc as unknown as { autoClosing: Promise<void> | null }).autoClosing;
}

type Worker = LeadStoreState["workers"][number];

/** A finished task with one worker. `done` leaves the worker row running, as finishing does. */
async function finished(opts: { how?: "cancel" | "done" | "none";before?: (w: Worker) => void } = {}) {
  clock.t = START;
  holds.fail = null;
  holds.wipeGit = null;
  delete holds.onRemove;
  removals.length = 0;
  evicts.length = 0;
  rig = makeRig({ now: () => clock.t, worktrees: worktrees() });
  appendFileSync(join(rig.repo, ".git", "config"), "[core]\n\tautocrlf = false\n");
  const { id, taskId, workerId } = await working(rig);
  const w = rig.svc.state().workers[0]!;
  opts.before?.(w);
  if (opts.how === "none") return { id, taskId, workerId, w };
  if ((opts.how ?? "cancel") === "cancel") {
    await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
  } else {
    await mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId)!;
      t.state = "done";
      t.finishedAt = clock.t;
    });
  }
  return { id, taskId, workerId, w };
}

const heldCards = () => rig.svc.state().needsYou.filter((n) => n.kind === "cleanup_held" && !n.resolvedAt);

describe("what a close does with a copy", () => {
  test("a merged copy loses its folder and its branch, and its row and task close", async () => {
    const { taskId, workerId } = await finished();
    expect(taskOf(taskId).state).toBe("cancelled");
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 1, branchesKept: [], kept: [], asks: [] });
    const out = await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(out.removed).toBe(1);
    expect(removals).toHaveLength(1);
    expect(removals[0]!.deleteBranch).toBe(true);
    expect(rig.svc.state().workers.find((w) => w.sessionId === workerId)!.gone).toBe(true);
    expect(taskOf(taskId).closedAt).toBeDefined();
    expect(taskOf(taskId).history.at(-1)!.text).toBe("Task closed.");
  });

  test("a clean unmerged copy loses its folder and keeps its branch", async () => {
    const { taskId, w } = await finished({ before: (x) => commitIn(x.profile.checkoutPath, "b.txt") });
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 1, branchesKept: [w.branch!], kept: [], asks: [] });
    const out = await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(out).toMatchObject({ removed: 1, kept: [] });
    expect(removals[0]!.deleteBranch).toBe(false);
    expect(git(rig.repo, "branch", "--list", w.branch!)).toContain(w.branch!);
  });

  test("a change that is only line endings does not keep the copy", async () => {
    const { taskId } = await finished({ before: (x) => writeFileSync(join(x.profile.checkoutPath, "a.txt"), "a\r\n") });
    expect((await rig.svc.closePreview(taskId)).removable).toBe(1);
  });

  test("an untracked file keeps the copy whole", async () => {
    const { taskId, w } = await finished({ before: (x) => writeFileSync(join(x.profile.checkoutPath, "new.txt"), "x\n") });
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 0, branchesKept: [], kept: [{ branch: w.branch!, reason: "uncommitted" }], asks: [] });
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(removals).toHaveLength(0);
  });

  test("a copy another task owns is kept", async () => {
    const { taskId, w } = await finished({
      before: (x) => {
        const checkoutId = rig.rows.get(x.sessionId)!.checkoutId!;
        rig.records.get(checkoutId)!.leadOwnerTaskId = "other";
      },
    });
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 0, branchesKept: [], kept: [{ branch: w.branch!, reason: "unowned" }], asks: [] });
  });

  test("commits on a detached HEAD keep the copy", async () => {
    const { taskId, w } = await finished({
      before: (x) => {
        git(x.profile.checkoutPath, "checkout", "-q", "--detach");
        commitIn(x.profile.checkoutPath, "lost.txt");
      },
    });
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 0, branchesKept: [], kept: [{ branch: w.branch!, reason: "no_branch" }], asks: [] });
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(removals).toHaveLength(0);
  });

  test("a fresh hand-off shares one copy: it is removed once and both rows go", async () => {
    const { id, taskId, workerId } = await finished({ how: "none" });
    await rig.call(id, "stop_worker", { workerId });
    const r = await rig.call(id, "restart_worker", { workerId, fresh: true });
    expect(r.ok).toBe(true);
    expect(rig.svc.state().workers).toHaveLength(2);
    await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(removals).toHaveLength(1);
    expect(rig.svc.state().workers.every((w) => w.gone)).toBe(true);
    expect(heldCards()).toHaveLength(0);
  });
});

describe("the timer", () => {
  test("a cancelled task closes once its period has passed, with its copy removed", async () => {
    const { taskId } = await finished();
    clock.t = START + 5 * DAY_MS + 1;
    await pass();
    const t = taskOf(taskId);
    expect(t.closedAt).toBe(clock.t);
    expect(t.history.at(-1)!.text).toBe("Closed by itself 5 days after it finished.");
    expect(removals).toHaveLength(1);
    expect(rig.svc.state().workers.every((w) => w.gone)).toBe(true);
  });

  test("a done task with an idle running agent closes and the agent is stopped", async () => {
    const { taskId, workerId } = await finished({ how: "done" });
    clock.t = START + 8 * DAY_MS;
    await pass();
    expect(taskOf(taskId).closedAt).toBeDefined();
    expect(rig.stopped).toContain(workerId);
  });

  test("inside the period nothing closes", async () => {
    const { taskId } = await finished();
    clock.t = START + 4 * DAY_MS;
    await pass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(removals).toHaveLength(0);
  });

  test("a shorter period closes sooner, and one day is singular", async () => {
    const { taskId } = await finished();
    await setPeriod(1);
    clock.t = START + DAY_MS;
    await pass();
    expect(taskOf(taskId).history.at(-1)!.text).toBe("Closed by itself 1 day after it finished.");
  });

  test("Never closes nothing and the wire shows no close date", async () => {
    const { taskId } = await finished();
    await setPeriod(null);
    clock.t = START + 90 * DAY_MS;
    await pass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(closesAtOf(taskId)).toBeUndefined();
  });

  test("a done task with no finish time is never closed by the timer", async () => {
    const { taskId } = await finished({ how: "done" });
    await mutate((d) => {
      delete d.tasks.find((t) => t.id === taskId)!.finishedAt;
    });
    clock.t = START + 90 * DAY_MS;
    await pass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(closesAtOf(taskId)).toBeUndefined();
  });

  test("it runs while the Lead is closed", async () => {
    const { taskId } = await finished();
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    clock.t = START + 8 * DAY_MS;
    await pass();
    expect(taskOf(taskId).closedAt).toBeDefined();
  });

  describe("every open thing on the task holds it until it clears", () => {
    const gates: [string, (taskId: string, workerId: string) => Promise<void>, (taskId: string, workerId: string) => Promise<void>][] = [
      [
        "an open approval",
        (taskId) => mutate((d) => {
          d.approvals.push({ id: "a1", taskId, kind: "worker_prompt", command: "x", hard: false, createdAt: 1, state: "open" });
        }),
        () => mutate((d) => {
          d.approvals.find((a) => a.id === "a1")!.state = "denied";
        }),
      ],
      [
        "a needs-you card",
        (taskId) => mutate((d) => {
          raiseNeedsYou(d, 1, { taskId, kind: "no_proof" });
        }),
        () => mutate((d) => {
          for (const n of d.needsYou) n.resolvedAt = 2;
        }),
      ],
      [
        "a worker question held with the Lead",
        (taskId, workerId) => mutate((d) => {
          raiseNeedsYou(d, 1, {
            taskId, workerId, kind: "worker_question", waitsOn: "lead",
            question: { questionId: "q", kind: "text", prompt: "Which?" },
          } as never);
        }),
        () => mutate((d) => {
          for (const n of d.needsYou) n.resolvedAt = 2;
        }),
      ],
      [
        "an agent mid-turn",
        async () => {
          rig.deliverable = new Set();
        },
        async () => {
          rig.deliverable = "all";
        },
      ],
      [
        "an agent the user stepped into",
        (_t, workerId) => mutate((d) => {
          d.workers.find((w) => w.sessionId === workerId)!.inControl = { since: 1, via: "typed" };
        }),
        (_t, workerId) => mutate((d) => {
          delete d.workers.find((w) => w.sessionId === workerId)!.inControl;
        }),
      ],
      [
        "a claim on the task",
        (taskId) => mutate((d) => {
          d.tasks.find((t) => t.id === taskId)!.busy = { op: "close_task", attemptId: "x", since: 1 };
        }),
        (taskId) => mutate((d) => {
          delete d.tasks.find((t) => t.id === taskId)!.busy;
        }),
      ],
    ];
    for (const [name, hold, release] of gates) {
      test(name, async () => {
        const { taskId, workerId } = await finished({ how: "done" });
        await hold(taskId, workerId);
        clock.t = START + 8 * DAY_MS;
        await pass();
        expect(taskOf(taskId).closedAt).toBeUndefined();
        expect(removals).toHaveLength(0);
        await release(taskId, workerId);
        await pass();
        expect(taskOf(taskId).closedAt).toBeDefined();
        expect(removals).toHaveLength(1);
      });
    }
  });

  test("a question from the orchestrator does not hold it, and closing the task withdraws the question", async () => {
    const { taskId } = await finished();
    await mutate((d) => {
      raiseNeedsYou(d, START, { taskId, kind: "lead_question" });
    });
    expect(closesAtOf(taskId)).toBe(START + 5 * DAY_MS);
    clock.t = START + 5 * DAY_MS + 1;
    await pass();
    expect(taskOf(taskId).closedAt).toBeDefined();
    expect(rig.svc.state().needsYou.filter((n) => n.kind === "lead_question" && !n.resolvedAt)).toHaveLength(0);
  });

  test("the claim re-checks under the lock: a card raised since the scan stops the close", async () => {
    const { taskId } = await finished();
    clock.t = START + 8 * DAY_MS;
    await mutate((d) => {
      raiseNeedsYou(d, 1, { taskId, kind: "no_proof" });
    });
    expect(await closeFinishedTask(ctxOf(), taskId, "timer")).toBeNull();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(taskOf(taskId).busy).toBeUndefined();
    expect(removals).toHaveLength(0);
  });

  test("the close date is on the wire and in get_state, and goes while something is open", async () => {
    const { id, taskId } = await finished();
    const due = START + 5 * DAY_MS;
    expect(closesAtOf(taskId)).toBe(due);
    const state = await rig.call(id, "get_state", {});
    const tasks = (state.ok ? (state.result as { tasks: { id: string; closesAt?: number }[] }).tasks : []);
    expect(tasks.find((t) => t.id === taskId)!.closesAt).toBe(due);
    await mutate((d) => {
      raiseNeedsYou(d, 1, { taskId, kind: "no_proof" });
    });
    expect(closesAtOf(taskId)).toBeUndefined();
  });
});

describe("a copy the machine will not release", () => {
  test("under the timer: no card for a day, then one card, once; a later success clears it", async () => {
    const { taskId, workerId } = await finished();
    holds.fail = "WORKTREE_DELETE_HELD";
    clock.t = START + 7 * DAY_MS;
    await pass();
    expect(taskOf(taskId).closedAt).toBeDefined();
    expect(heldCards()).toHaveLength(0);
    const row = () => rig.svc.state().workers.find((w) => w.sessionId === workerId)!;
    expect(row().cleanupHeldSince).toBe(clock.t);
    expect(row().gone).toBeFalsy();

    clock.t += 23 * HOUR;
    await pass();
    expect(heldCards()).toHaveLength(0);

    clock.t += 2 * HOUR;
    expect(clock.t - row().cleanupHeldSince!).toBeGreaterThanOrEqual(CLEANUP_HELD_CARD_MS);
    await pass();
    expect(heldCards()).toHaveLength(1);
    await pass();
    expect(heldCards()).toHaveLength(1);

    holds.fail = null;
    await pass();
    expect(removals).toHaveLength(1);
    expect(row().gone).toBe(true);
    expect(heldCards()).toHaveLength(0);
  });

  test("a manual close raises the card at once, and a timer pass retries it and resolves the card", async () => {
    const { taskId, workerId } = await finished();
    holds.fail = "WORKTREE_DELETE_HELD";
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(heldCards()).toHaveLength(1);
    expect(rig.svc.state().workers.find((w) => w.sessionId === workerId)!.cleanupHeldSince).toBeDefined();
    holds.fail = null;
    await pass();
    expect(removals).toHaveLength(1);
    expect(rig.svc.state().workers.find((w) => w.sessionId === workerId)!.gone).toBe(true);
    expect(heldCards()).toHaveLength(0);
  });

  test("only the user's own Retry may kill what holds the folder; a first close and the timer never do", async () => {
    const { taskId } = await finished();
    holds.fail = "WORKTREE_DELETE_HELD";
    clock.t = START + 7 * DAY_MS;
    await pass();
    clock.t += CLEANUP_HELD_CARD_MS;
    await pass();
    expect(evicts).toEqual([false, false]);
    await rig.svc.request({ kind: "answer_needs_you", needsYouId: heldCards()[0]!.id, choice: "retry" } as never, LOCAL);
    expect(evicts).toEqual([false, false, true]);

    const second = await finished();
    holds.fail = "WORKTREE_DELETE_HELD";
    await rig.svc.request({ kind: "close_task", taskId: second.taskId } as never, LOCAL);
    expect(evicts).toEqual([false]);
  });
});

describe("a held copy whose .git is already gone", () => {
  test("a retry removes it from the first decision instead of reading it as uncommitted work", async () => {
    const { taskId, workerId, w } = await finished();
    holds.fail = "WORKTREE_DELETE_HELD";
    holds.wipeGit = w.profile.checkoutPath;
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    const row = () => rig.svc.state().workers.find((x) => x.sessionId === workerId)!;
    await pass();
    expect(row().cleanupHeldSince).toBeDefined();
    expect(heldCards()).toHaveLength(1);
    holds.fail = null;
    await pass();
    expect(removals).toHaveLength(1);
    expect(removals[0]!.deleteBranch).toBe(true);
    expect(row().gone).toBe(true);
    expect(heldCards()).toHaveLength(0);
    // The held close had recorded the branch; the retry deleted it.
    expect(taskOf(taskId).branchesLeft).toEqual([]);
    const done = await rig.svc.request({ kind: "list_done", offset: 0, limit: 5 } as never, LOCAL) as unknown as { rows: { branches: string[] }[] };
    expect(done.rows[0]!.branches).toEqual([]);
  });

  test("a retry removes a copy Git had partly deleted, whose files are only missing", async () => {
    const { taskId, workerId, w } = await finished();
    holds.fail = "WORKTREE_DELETE_HELD";
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    rmSync(join(w.profile.checkoutPath, "a.txt"));
    holds.fail = null;
    await pass();
    expect(removals).toHaveLength(1);
    expect(rig.svc.state().workers.find((x) => x.sessionId === workerId)!.gone).toBe(true);
  });

  test("a retry keeps a copy the user edited after the first try, and does not ask again", async () => {
    const { taskId, workerId, w } = await finished();
    holds.fail = "WORKTREE_DELETE_HELD";
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    writeFileSync(join(w.profile.checkoutPath, "a.txt"), "the user's edit\n");
    holds.fail = null;
    await pass();
    expect(removals).toHaveLength(0);
    const row = rig.svc.state().workers.find((x) => x.sessionId === workerId)!;
    expect(row.gone).toBeFalsy();
    expect(row.cleanupHeldSince).toBeUndefined();
    expect(heldCards()).toHaveLength(0);
  });

  test("a retry keeps the branch the first decision kept", async () => {
    const { taskId, workerId } = await finished({ before: (x) => commitIn(x.profile.checkoutPath, "b.txt") });
    holds.fail = "WORKTREE_DELETE_HELD";
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    holds.fail = null;
    await pass();
    expect(removals[0]!.deleteBranch).toBe(false);
    expect(rig.svc.state().workers.find((x) => x.sessionId === workerId)!.gone).toBe(true);
  });
});

describe("the user's last word on a finished task", () => {
  test("an answer to an overdue card restarts the period, so the Lead can act on it first", async () => {
    const { taskId } = await finished();
    await mutate((d) => {
      raiseNeedsYou(d, START, { taskId, kind: "no_proof" });
    });
    clock.t = START + 10 * DAY_MS;
    await mutate((d) => {
      for (const n of d.needsYou) if (n.taskId === taskId) n.resolvedAt = clock.t;
    });
    await pass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(closesAtOf(taskId)).toBe(clock.t + 5 * DAY_MS);
    clock.t += 5 * DAY_MS + 1;
    await pass();
    expect(taskOf(taskId).closedAt).toBeDefined();
  });

  test("a message citing the task restarts the period", async () => {
    const { taskId } = await finished();
    clock.t = START + 4 * DAY_MS;
    await mutate((d) => {
      d.userMessages.push({ id: "um-late", at: clock.t, text: "merge it into development", via: "chat", taskId, binding: "explicit" });
    });
    clock.t = START + 8 * DAY_MS;
    await pass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    clock.t = START + 9 * DAY_MS + 1;
    await pass();
    expect(taskOf(taskId).closedAt).toBeDefined();
  });
});

describe("the cleanup period setting", () => {
  test("a new Lead has 5 days, which an older app reads as 7; the user sets 1, 3 and never from the desktop and the phone", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    expect(rig.svc.state().lead!.cleanupAfterDays).toBe(7);
    expect(rig.svc.wire().lead).toMatchObject({ cleanupAfterDays: 7, markDoneAfterDays: 5 });
    await rig.svc.request({ kind: "set_cleanup_after", days: 7 } as never, REMOTE);
    expect(rig.svc.state().lead).toMatchObject({ cleanupAfterDays: 7, markDoneAfterDays: 5 });
    await rig.svc.request({ kind: "set_cleanup_after", days: 1 } as never, LOCAL);
    expect(rig.svc.state().lead!.cleanupAfterDays).toBe(1);
    await rig.svc.request({ kind: "set_cleanup_after", days: 3 } as never, REMOTE);
    expect(rig.svc.wire().lead!.cleanupAfterDays).toBe(3);
    await rig.svc.request({ kind: "set_cleanup_after", days: null } as never, REMOTE);
    expect(rig.svc.state().lead!.cleanupAfterDays).toBeNull();
    expect(rig.svc.wire().lead).toMatchObject({ cleanupAfterDays: null, markDoneAfterDays: null });
  });

  test("it is the user's alone: the Lead is refused and no tool carries it", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    await expect(setCleanupAfter(ctxOf(), "lead", { days: 1 })).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
    expect(rig.svc.state().lead!.cleanupAfterDays).toBe(7);
    expect(LEAD_TOOL_SPECS.map((s) => s.name as string)).not.toContain("set_cleanup_after");
  });

  test("it is refused once the Lead is closed", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    await expect(rig.svc.request({ kind: "set_cleanup_after", days: 1 } as never, LOCAL)).rejects.toMatchObject({ code: "LEAD_NOT_OPEN" });
  });

  test("it survives a close and open, never included", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    for (const days of [3, null] as const) {
      await rig.svc.request({ kind: "set_cleanup_after", days } as never, LOCAL);
      await rig.svc.request({ kind: "close" } as never, LOCAL);
      await rig.svc.request({ kind: "open", tool: "claude-code", concurrency: 2 } as never, LOCAL);
      expect(rig.svc.state().lead!.cleanupAfterDays).toBe(days);
    }
  });

  test("changing it does not wake the Lead", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    const before = rig.injected.length;
    await rig.svc.request({ kind: "set_cleanup_after", days: 3 } as never, LOCAL);
    expect(rig.injected.length).toBe(before);
  });
});

describe("the service runs the pass", () => {
  /** A second service over the rig's files, as after a restart; the rig's own service never starts. */
  async function second(tickIntervalMs: number) {
    const again = restartedService(rig, { now: () => clock.t, tickIntervalMs, worktrees: worktrees() }, extras);
    return again.svc;
  }

  test("the hourly tick closes an eligible task", async () => {
    const { taskId } = await finished();
    clock.t = START + 4 * DAY_MS;
    const svc = await second(10);
    await svc.start();
    await new Promise((r) => setTimeout(r, 60));
    expect(svc.state().tasks.find((t) => t.id === taskId)!.closedAt).toBeUndefined();
    clock.t = START + 6 * DAY_MS;
    await until(() => svc.state().tasks.find((t) => t.id === taskId)?.closedAt !== undefined, "tick close");
    expect(removals).toHaveLength(1);
  });

  test("start-up alone closes an eligible task", async () => {
    const { taskId } = await finished();
    clock.t = START + 8 * DAY_MS;
    await passedLately();
    const svc = await second(10 * DAY_MS);
    await svc.start();
    await until(() => svc.state().tasks.find((t) => t.id === taskId)?.closedAt !== undefined, "start-up close");
  });

  test("two overlapping passes are one pass and remove each copy once", async () => {
    await finished();
    clock.t = START + 8 * DAY_MS;
    await passedLately();
    const svc = await second(10 * DAY_MS);
    const first = (svc as any).runAutoClose() as Promise<void>;
    const other = (svc as any).runAutoClose() as Promise<void>;
    expect(other).toBe(first);
    await first;
    expect(removals).toHaveLength(1);
  });

  test("a disposed service closes nothing", async () => {
    const { taskId } = await finished();
    clock.t = START + 8 * DAY_MS;
    const svc = await second(10);
    svc.dispose();
    await (svc as any).runAutoClose();
    expect(removals).toHaveLength(0);
    expect(rig.svc.state().tasks.find((t) => t.id === taskId)!.closedAt).toBeUndefined();
  });
});

describe("time to look before a task is marked done", () => {
  test("the first pass ever gives a task already due one day, and the app is told the new date", async () => {
    const { taskId } = await finished();
    clock.t = START + 30 * DAY_MS;
    let told = 0;
    const off = rig.svc.onChange(() => { told += 1; });
    await rawPass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(closesAtOf(taskId)).toBe(clock.t + DAY_MS);
    expect(told).toBe(1);
    clock.t += HOUR;
    await rawPass();
    expect(told).toBe(1);
    off();
    clock.t += 23 * HOUR;
    await rawPass();
    expect(taskOf(taskId).closedAt).toBeDefined();
  });

  test("a task that came due while the machine was off gets a day; one already due before does not", async () => {
    const { taskId } = await finished();
    clock.t = START + 4 * DAY_MS;
    await pass();
    clock.t = START + 20 * DAY_MS;
    await rawPass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(closesAtOf(taskId)).toBe(clock.t + DAY_MS);

    await finished();
    clock.t = START + 20 * DAY_MS;
    await mutate((d) => { d.cleanup = { lastPassAt: START + 6 * DAY_MS }; });
    await rawPass();
    expect(rig.svc.state().tasks[0]!.closedAt).toBeDefined();
  });

  test("a grace cut short by an absence is given again, however old the task", async () => {
    const { taskId } = await finished();
    clock.t = START + 6 * DAY_MS;
    await rawPass();
    clock.t += 49 * HOUR;
    await rawPass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(closesAtOf(taskId)).toBe(clock.t + DAY_MS);

    const { taskId: other } = await finished();
    clock.t = START + 3 * DAY_MS;
    await passedLately();
    await setPeriod(1);
    clock.t += 49 * HOUR;
    await rawPass();
    expect(taskOf(other).closedAt).toBeUndefined();
  });

  test("a gap of two days or less is not an absence", async () => {
    const { taskId } = await finished();
    clock.t = START + 6 * DAY_MS;
    await mutate((d) => { d.cleanup = { lastPassAt: START + 4 * DAY_MS }; });
    await rawPass();
    expect(taskOf(taskId).closedAt).toBeDefined();
  });

  test("a shorter period gives tasks it makes due a day; a longer one does not", async () => {
    const { taskId } = await finished();
    clock.t = START + 3 * DAY_MS;
    await passedLately();
    await setPeriod(1);
    expect(closesAtOf(taskId)).toBe(clock.t + DAY_MS);
    await pass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    clock.t += DAY_MS;
    await pass();
    expect(taskOf(taskId).closedAt).toBeDefined();

    const { taskId: other } = await finished();
    await setPeriod(1);
    clock.t = START + 2 * DAY_MS;
    await mutate((d) => { d.cleanup = { lastPassAt: clock.t }; });
    await setPeriod(3);
    expect(rig.svc.state().cleanup!.graceUntil).toBeUndefined();
    expect(closesAtOf(other)).toBe(START + 3 * DAY_MS);
  });

  test("turning the timer back on counts as shorter", async () => {
    const { taskId } = await finished();
    await setPeriod(null);
    clock.t = START + 60 * DAY_MS;
    await passedLately();
    await setPeriod(5);
    expect(closesAtOf(taskId)).toBe(clock.t + DAY_MS);
  });

  test("a project that never had an orchestrator gets no store file", async () => {
    clock.t = START;
    rig = makeRig({ now: () => clock.t });
    await rawPass();
    expect(existsSync(join(rig.abDir, "agents", "p", "lead.json"))).toBe(false);
  });
});

describe("a branch another task builds on", () => {
  test("a merged branch stays while an open task starts from it, and goes once that task is closed", async () => {
    for (const otherClosed of [false, true]) {
      const { taskId, w } = await finished();
      await mutate((d) => {
        const copy = structuredClone(d.tasks.find((t) => t.id === taskId)!);
        d.tasks.push({ ...copy, id: "next", state: "working", base: { branch: w.branch!, by: "lead", at: 1 }, ...(otherClosed ? { closedAt: 5 } : {}) } as never);
      });
      expect((await rig.svc.closePreview(taskId)).branchesKept).toEqual(otherClosed ? [] : [w.branch!]);
      await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
      expect(removals[0]!.deleteBranch).toBe(otherClosed);
      if (!otherClosed) rig.cleanup();
    }
  });
});

describe("a branch taken as a base while the copy is being closed", () => {
  test("is kept: the check runs again just before the removal", async () => {
    const { taskId, w } = await finished();
    const ctx = ctxOf();
    const real = ctx.git;
    let hooked = false;
    // The merge check is the last thing the inspection asks Git about the copy.
    (ctx as { git: typeof real }).git = async (cwd, args, ...rest) => {
      const out = await real(cwd, args, ...rest);
      if (!hooked && cwd === rig.repo && args[0] === "merge-base") {
        hooked = true;
        await mutate((d) => {
          const copy = structuredClone(d.tasks.find((t) => t.id === taskId)!);
          delete copy.busy;
          d.tasks.push({ ...copy, id: "next", state: "working", base: { branch: w.branch!, by: "lead", at: 1 } } as never);
        });
      }
      return out;
    };
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(hooked).toBe(true);
    expect(removals).toEqual([{ checkoutId: expect.any(String) as never, deleteBranch: false }]);
  });
});

describe("a close cut short by a restart", () => {
  async function restartedMidClose(by: "user" | "timer") {
    const f = await finished();
    await mutate((d) => {
      const t = d.tasks.find((x) => x.id === f.taskId)!;
      t.busy = { op: "close_task", attemptId: "old", by, since: clock.t };
    });
    const again = restartedService(rig, { now: () => clock.t, tickIntervalMs: 10 * DAY_MS, worktrees: worktrees() }, extras);
    await again.svc.start();
    return { ...f, svc: again.svc };
  }

  test("the user's close is finished after start-up, as the user's", async () => {
    const { svc, taskId } = await restartedMidClose("user");
    await until(() => svc.state().tasks.find((t) => t.id === taskId)?.closedAt !== undefined, "the resumed close");
    const t = svc.state().tasks.find((x) => x.id === taskId)!;
    expect(t.closedBy).toBe("user");
    expect(t.history.at(-1)!.text).toBe("Task closed.");
    expect(removals).toHaveLength(1);
  });

  test("the timer's close is dropped and waits for its period", async () => {
    const { svc, taskId } = await restartedMidClose("timer");
    await (svc as any).runAutoClose();
    const t = svc.state().tasks.find((x) => x.id === taskId)!;
    expect(t.closedAt).toBeUndefined();
    expect(t.closedBy).toBeUndefined();
    expect(t.busy).toBeUndefined();
  });

  test("a copy is marked before its folder is touched, so files a crash left missing are not read as the user's work", async () => {
    const { taskId, workerId, w } = await finished();
    let marked: unknown;
    holds.onRemove = () => {
      const stored = JSON.parse(readFileSync(join(rig.abDir, "agents", "p", "lead.json"), "utf8")) as LeadStoreState;
      marked = stored.workers.find((x) => x.sessionId === workerId)!.cleanupHeldSince;
    };
    rmSync(join(w.profile.checkoutPath, "a.txt"));
    expect((await rig.svc.closePreview(taskId)).kept).toEqual([{ branch: w.branch!, reason: "uncommitted" }]);
    git(w.profile.checkoutPath, "checkout", "--", "a.txt");
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(marked).toBe(START);
  });

  test("a copy whose removal had already finished only loses its row", async () => {
    const { taskId, workerId, w } = await finished();
    await mutate((d) => { d.workers.find((x) => x.sessionId === workerId)!.cleanupHeldSince = START; });
    rig.records.clear();
    rmSync(w.profile.checkoutPath, { recursive: true, force: true });
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 0, branchesKept: [], kept: [], asks: [] });
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(removals).toHaveLength(0);
    expect(rig.svc.state().workers[0]!.gone).toBe(true);
  });
});

describe("a removal that started but did not finish", () => {
  const mark = (workerId: string) => mutate((d) => { d.workers.find((x) => x.sessionId === workerId)!.cleanupHeldSince = START; });

  test("a record that cannot be read while the folder is there keeps the row and its session, and the next pass tries again", async () => {
    const { taskId, workerId, w } = await finished();
    await mark(workerId);
    const records = new Map(rig.records);
    rig.records.clear();
    writeFileSync(join(w.profile.checkoutPath, "new.txt"), "x\n");
    expect((await rig.svc.closePreview(taskId)).kept).toEqual([{ branch: w.branch!, reason: "unowned" }]);
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    const row = () => rig.svc.state().workers.find((x) => x.sessionId === workerId)!;
    expect(row().gone).toBeFalsy();
    expect(row().cleanupHeldSince).toBe(START);
    expect(rig.rows.has(workerId)).toBe(true);
    expect(heldCards()).toHaveLength(1);

    for (const [k, v] of records) rig.records.set(k, v);
    rmSync(join(w.profile.checkoutPath, "new.txt"));
    await pass();
    expect(removals).toHaveLength(1);
    expect(row().gone).toBe(true);
    expect(heldCards()).toHaveLength(0);
  });

  test("work done after the task was reopened is judged by the full checks again", async () => {
    const reopen: ((id: string, taskId: string) => Promise<unknown>)[] = [
      (_id, taskId) => rig.svc.request({ kind: "reopen_goal", goalId: taskOf(taskId).goals[0]!.id } as never, LOCAL),
      async (id, taskId) => {
        const said = await rig.svc.request({ kind: "say", text: "merge it into main", targetTaskId: taskId } as never, LOCAL);
        const r = await rig.call(id, "add_goal", {
          taskId, title: "Merge it", quote: "merge it into main", userMessageId: said.messageId,
          proof: { kind: "merge", into: "main" }, expects: "the merge commit on main",
        });
        expect(r).toMatchObject({ ok: true });
      },
    ];
    for (const back of reopen) {
      const { id, taskId, workerId, w } = await finished({ how: "done" });
      await mutate((d) => { d.tasks.find((t) => t.id === taskId)!.goals[0]!.state = "done"; });
      await mark(workerId);
      await back(id, taskId);
      expect(taskOf(taskId).state).not.toBe("done");
      expect(rig.svc.state().workers[0]!.cleanupHeldSince).toBeUndefined();
      await mutate((d) => {
        const t = d.tasks.find((x) => x.id === taskId)!;
        t.state = "done";
        t.finishedAt = clock.t;
      });
      writeFileSync(join(w.profile.checkoutPath, "a.txt"), "the agent's edit\n");
      rmSync(join(w.profile.checkoutPath, ".git"), { force: true });
      expect(await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL)).toMatchObject({
        removed: 0, kept: [{ branch: w.branch!, reason: "uncommitted" }],
      });
      if (back !== reopen.at(-1)) rig.cleanup();
    }
  });
});

describe("limits of the store", () => {
  test("a task closed while every older closed one is still needed keeps its done record", async () => {
    const { taskId } = await finished();
    await mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId)!;
      const w = d.workers[0]!;
      for (let i = 0; i < MAX_FINISHED_TASKS_KEPT; i++) {
        d.tasks.push({ ...structuredClone(t), id: `old-${i}`, closedAt: i + 1 });
        d.workers.push({ ...structuredClone(w), sessionId: `old-w-${i}`, taskId: `old-${i}`, wantRunning: false });
      }
    });
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    const page = await rig.svc.request({ kind: "list_done", offset: 0, limit: 50 } as never, LOCAL) as unknown as { rows: { id: string }[]; total: number };
    expect(page.total).toBe(MAX_FINISHED_TASKS_KEPT + 1);
    expect(page.rows[0]!.id).toBe(taskId);
  });

  test("at start-up an agent that does not fit is skipped and the ones that do are still adopted", async () => {
    const { taskId, workerId } = await finished({ how: "none" });
    await mutate((d) => {
      while (d.workers.length < MAX_WORKERS_STORED - 1) {
        d.workers.push({ ...structuredClone(d.workers[0]!), sessionId: `pad-${d.workers.length}`, taskId: "pad", wantRunning: false });
      }
    });
    const known = rig.rows.get(workerId)!;
    for (const id of ["orphan-1", "orphan-2"]) rig.rows.set(id, { ...known, id, leadTaskId: taskId, running: false });
    const again = restartedService(rig, { now: () => clock.t, worktrees: worktrees() }, extras);
    await again.svc.start();
    expect(again.svc.state().workers.filter((w) => w.sessionId.startsWith("orphan-")).map((w) => w.sessionId)).toEqual(["orphan-1"]);
  });
});

describe("what a close would leave unanswered", () => {
  test("questions, approvals and messages nobody dealt with are listed, each on one short line", async () => {
    const { taskId } = await finished();
    clock.t = START + HOUR;
    await mutate((d) => {
      raiseNeedsYou(d, 2, { taskId, kind: "lead_question", ask: { questions: [{ id: "q1", text: "Merge into\n  main?", options: [{ id: "a", label: "Yes" }, { id: "b", label: "No" }] }], aboutMessageIds: [] } } as never);
      raiseNeedsYou(d, 2, { taskId, kind: "cleanup_held" });
      d.approvals.push({ id: "a1", taskId, kind: "worker_prompt", command: "git push", hard: false, createdAt: 1, state: "open" });
      const msg = (id: string, over: object) => d.userMessages.push({ id, at: clock.t, text: id, via: "chat", taskId, binding: "explicit", ...over } as never);
      msg("late", { text: "x".repeat(400) });
      msg("before it finished", { at: START - 1 });
      msg("already read", { triage: { outcome: "discussion", taskIds: [taskId], at: clock.t } });
      msg("for another task", { taskId: "other" });
    });
    const { asks } = await rig.svc.closePreview(taskId);
    expect(asks.map((a) => a.kind).sort()).toEqual(["approval", "message", "question"]);
    expect(asks.find((a) => a.kind === "question")!.text).toBe("Merge into main?");
    expect(asks.find((a) => a.kind === "approval")!.text).toBe("git push");
    expect(asks.find((a) => a.kind === "message")!.text).toHaveLength(200);
  });
});

describe("a closed task takes nothing more", () => {
  test("a tool call on it, or on one of its goals, is refused with the branch it left", async () => {
    const { id, taskId, w } = await finished({ before: (x) => commitIn(x.profile.checkoutPath, "b.txt") });
    const goalId = taskOf(taskId).goals[0]!.id;
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    const byTask = await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Again", instruction: "More." });
    const byGoal = await rig.call(id, "change_task", { taskId, op: "drop_goal", goalId });
    for (const r of [byTask, byGoal]) {
      expect(r.ok).toBe(false);
      expect(JSON.stringify(r)).toContain(w.branch!);
    }
  });
});

describe("a store with 300 tasks", () => {
  async function full(state: "done" | "closed") {
    const { id, taskId } = await finished();
    await mutate((d) => {
      const copy = structuredClone(d.tasks.find((t) => t.id === taskId)!);
      while (d.tasks.length < 300) {
        const n = d.tasks.length;
        // Few enough closed ones that the usual pruning leaves them all.
        d.tasks.push({ ...copy, id: `t${n}`, state: "done", ...(state === "closed" && n <= 50 ? { closedAt: n } : {}) });
      }
    });
    expect(rig.svc.state().tasks).toHaveLength(300);
    return draftTask(rig, id, 2);
  }

  test("a new task takes the place of the oldest closed one", async () => {
    const { r } = await full("closed");
    expect(r.ok).toBe(true);
    expect(rig.svc.state().tasks).toHaveLength(300);
    expect(rig.svc.state().tasks.some((t) => t.id === "t1")).toBe(false);
  });

  test("a new task is refused in words when none is closed", async () => {
    const { r } = await full("done");
    expect(r).toMatchObject({ ok: false, error: { code: "TODOS_FULL" } });
  });
});
