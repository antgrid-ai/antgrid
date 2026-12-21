import { afterEach, describe, expect, test } from "bun:test";
import { rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { LEAD_TOOL_SPECS, DAY_MS, CLEANUP_HELD_CARD_MS, type LeadStoreState } from "../../src/lead/contracts";
import { raiseNeedsYou, autoCloseFinished, closeFinishedTask, setCleanupAfter } from "../../src/lead/commands/tasks";
import type { LeadCtx } from "../../src/lead/service";
import { LeadService } from "../../src/lead/service";
import { LOCAL, REMOTE, commitIn, git, makeRig, openLeadRow, restartedService, until, working, type Rig } from "./support";

const START = 1_000_000;
const HOUR = 3_600_000;
const clock = { t: START };
const holds: { fail: string | null; wipeGit: string | null } = { fail: null, wipeGit: null };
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
const pass = () => autoCloseFinished(ctxOf(), () => false);

const worktrees = () => ({
  recordFor: async (_p: string, id: string) => rig.records.get(id),
  remove: async (a: { checkoutId: string; deleteBranch?: boolean; evictHolders?: boolean }) => {
    evicts.push(a.evictHolders);
    // Git deletes the checkout's `.git` even when it cannot delete the folder the machine holds.
    if (holds.fail && holds.wipeGit) rmSync(join(holds.wipeGit, ".git"), { force: true });
    if (holds.fail) throw Object.assign(new Error("held"), { code: holds.fail });
    removals.push({ checkoutId: a.checkoutId, deleteBranch: a.deleteBranch });
    rig.removed.push(a.checkoutId);
    rig.records.delete(a.checkoutId);
  },
});

type Worker = LeadStoreState["workers"][number];

/** A finished task with one worker. `done` leaves the worker row running, as finishing does. */
async function finished(opts: { how?: "cancel" | "done" | "none";before?: (w: Worker) => void } = {}) {
  clock.t = START;
  holds.fail = null;
  holds.wipeGit = null;
  removals.length = 0;
  evicts.length = 0;
  rig = makeRig({ now: () => clock.t, worktrees: worktrees() });
  git(rig.repo, "config", "core.autocrlf", "false");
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
  test("a merged copy loses its folder and its branch", async () => {
    const { taskId } = await finished();
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 1, branchesKept: [], kept: [] });
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(removals).toHaveLength(1);
    expect(removals[0]!.deleteBranch).toBe(true);
  });

  test("a clean unmerged copy loses its folder and keeps its branch", async () => {
    const { taskId, w } = await finished({ before: (x) => commitIn(x.profile.checkoutPath, "b.txt") });
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 1, branchesKept: [w.branch!], kept: [] });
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
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 0, branchesKept: [], kept: [{ branch: w.branch!, reason: "uncommitted" }] });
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
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 0, branchesKept: [], kept: [{ branch: w.branch!, reason: "unowned" }] });
  });

  test("commits on a detached HEAD keep the copy", async () => {
    const { taskId, w } = await finished({
      before: (x) => {
        git(x.profile.checkoutPath, "checkout", "-q", "--detach");
        commitIn(x.profile.checkoutPath, "lost.txt");
      },
    });
    expect(await rig.svc.closePreview(taskId)).toEqual({ removable: 0, branchesKept: [], kept: [{ branch: w.branch!, reason: "no_branch" }] });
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

  test("a cancelled task closes by hand", async () => {
    const { taskId } = await finished();
    expect(taskOf(taskId).state).toBe("cancelled");
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect(taskOf(taskId).closedAt).toBeDefined();
    expect(taskOf(taskId).history.at(-1)!.text).toBe("Task closed.");
  });
});

describe("the timer", () => {
  test("a cancelled task closes once its period has passed, with its copy removed", async () => {
    const { taskId } = await finished();
    clock.t = START + 7 * DAY_MS + 1;
    await pass();
    const t = taskOf(taskId);
    expect(t.closedAt).toBe(clock.t);
    expect(t.history.at(-1)!.text).toBe("Closed by itself 7 days after it finished.");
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
    clock.t = START + 6 * DAY_MS;
    await pass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(removals).toHaveLength(0);
  });

  test("a shorter period closes sooner, and one day is singular", async () => {
    const { taskId } = await finished();
    await rig.svc.request({ kind: "set_cleanup_after", days: 1 } as never, LOCAL);
    clock.t = START + DAY_MS;
    await pass();
    expect(taskOf(taskId).history.at(-1)!.text).toBe("Closed by itself 1 day after it finished.");
  });

  test("Never closes nothing and the wire shows no close date", async () => {
    const { taskId } = await finished();
    await rig.svc.request({ kind: "set_cleanup_after", days: null } as never, LOCAL);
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
        "a Lead question",
        (taskId) => mutate((d) => {
          raiseNeedsYou(d, 1, { taskId, kind: "lead_question" });
        }),
        () => mutate((d) => {
          for (const n of d.needsYou) n.resolvedAt = 2;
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

  test("the claim re-checks under the lock: a card raised since the scan stops the close", async () => {
    const { taskId } = await finished();
    clock.t = START + 8 * DAY_MS;
    await mutate((d) => {
      raiseNeedsYou(d, 1, { taskId, kind: "lead_question" });
    });
    expect(await closeFinishedTask(ctxOf(), taskId, "timer")).toBeNull();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(taskOf(taskId).busy).toBeUndefined();
    expect(removals).toHaveLength(0);
  });

  test("the close date is on the wire and in get_state, and goes while something is open", async () => {
    const { id, taskId } = await finished();
    const due = START + 7 * DAY_MS;
    expect(closesAtOf(taskId)).toBe(due);
    const state = await rig.call(id, "get_state", {});
    const tasks = (state.ok ? (state.result as { tasks: { id: string; closesAt?: number }[] }).tasks : []);
    expect(tasks.find((t) => t.id === taskId)!.closesAt).toBe(due);
    await mutate((d) => {
      raiseNeedsYou(d, 1, { taskId, kind: "lead_question" });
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

  test("only the user's own Close or Retry may kill what holds the folder; the timer and its retries never do", async () => {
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
    expect(evicts).toEqual([true]);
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
      raiseNeedsYou(d, START, { taskId, kind: "lead_question" });
    });
    clock.t = START + 10 * DAY_MS;
    await mutate((d) => {
      for (const n of d.needsYou) if (n.taskId === taskId) n.resolvedAt = clock.t;
    });
    await pass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    expect(closesAtOf(taskId)).toBe(clock.t + 7 * DAY_MS);
    clock.t += 7 * DAY_MS + 1;
    await pass();
    expect(taskOf(taskId).closedAt).toBeDefined();
  });

  test("a message citing the task restarts the period", async () => {
    const { taskId } = await finished();
    clock.t = START + 6 * DAY_MS;
    await mutate((d) => {
      d.userMessages.push({ id: "um-late", at: clock.t, text: "merge it into development", via: "chat", taskId, binding: "explicit" });
    });
    clock.t = START + 8 * DAY_MS;
    await pass();
    expect(taskOf(taskId).closedAt).toBeUndefined();
    clock.t = START + 13 * DAY_MS + 1;
    await pass();
    expect(taskOf(taskId).closedAt).toBeDefined();
  });
});

describe("the cleanup period setting", () => {
  test("a new Lead has 7 on the store and the wire; the user sets 1, 3 and never from the desktop and the phone", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    expect(rig.svc.state().lead!.cleanupAfterDays).toBe(7);
    expect(rig.svc.wire().lead!.cleanupAfterDays).toBe(7);
    await rig.svc.request({ kind: "set_cleanup_after", days: 1 } as never, LOCAL);
    expect(rig.svc.state().lead!.cleanupAfterDays).toBe(1);
    await rig.svc.request({ kind: "set_cleanup_after", days: 3 } as never, REMOTE);
    expect(rig.svc.wire().lead!.cleanupAfterDays).toBe(3);
    await rig.svc.request({ kind: "set_cleanup_after", days: null } as never, REMOTE);
    expect(rig.svc.state().lead!.cleanupAfterDays).toBeNull();
    expect(rig.svc.wire().lead!.cleanupAfterDays).toBeNull();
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
    clock.t = START + 6 * DAY_MS;
    const svc = await second(10);
    await svc.start();
    await new Promise((r) => setTimeout(r, 60));
    expect(svc.state().tasks.find((t) => t.id === taskId)!.closedAt).toBeUndefined();
    clock.t = START + 8 * DAY_MS;
    await until(() => svc.state().tasks.find((t) => t.id === taskId)?.closedAt !== undefined, "tick close");
    expect(removals).toHaveLength(1);
  });

  test("start-up alone closes an eligible task", async () => {
    const { taskId } = await finished();
    clock.t = START + 8 * DAY_MS;
    const svc = await second(10 * DAY_MS);
    await svc.start();
    await until(() => svc.state().tasks.find((t) => t.id === taskId)?.closedAt !== undefined, "start-up close");
  });

  test("two overlapping passes are one pass and remove each copy once", async () => {
    await finished();
    clock.t = START + 8 * DAY_MS;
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
