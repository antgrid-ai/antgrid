import { afterEach, describe, expect, setDefaultTimeout, spyOn, test } from "bun:test";
import { appendFileSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DAY_MS, MAX_FINISHED_TASKS_KEPT, MAX_WORKERS_PER_LEAD, MAX_WORKERS_STORED, type LeadStoreState, type LeadTask } from "../../src/lead/contracts";
import { autoCloseFinished } from "../../src/lead/commands/tasks";
import type { LeadService } from "../../src/lead/service";
import { leadStorePath, ring } from "../../src/lead/store";
import {
  LOCAL, ctxOf, draftTask, git, handedOver, makeRig, openLeadRow, restartedService, stopEverything, until, userSession, working,
  type Again, type Rig, type SessionPlace, type UserSession,
} from "./support";

// Nearly all the time here is git starting up, which a loaded machine can stretch past the default 5 s limit.
setDefaultTimeout(60_000);

const START = 10 * DAY_MS;
const HOUR = 3_600_000;
const clock = { t: START };
const PLACES: SessionPlace[] = ["folder", "copy"];

let rig: Rig;
let extras: LeadService[] = [];
afterEach(() => {
  for (const x of extras) x.dispose();
  extras = [];
  rig?.cleanup();
});

/** Removes for real, so what is left on disk is what a user would find. */
const copies = () => ({
  recordFor: async (_p: string, id: string) => rig.records.get(id),
  remove: async ({ checkoutId, deleteBranch }: { checkoutId: string; deleteBranch?: boolean }) => {
    rig.calls.push(`worktrees.remove:${checkoutId}`);
    const record = rig.records.get(checkoutId)!;
    rmSync(record.path, { recursive: true, force: true });
    git(rig.repo, "worktree", "prune");
    if (deleteBranch) git(rig.repo, "branch", "-D", record.branch!);
    rig.records.delete(checkoutId);
  },
});

function fresh(over: Parameters<typeof makeRig>[0] = {}): Rig {
  clock.t = START;
  rig = makeRig({ now: () => clock.t, worktrees: copies(), ...over });
  appendFileSync(join(rig.repo, ".git", "config"), "[core]\n\tautocrlf = false\n");
  return rig;
}

const setup = async (where: SessionPlace) => {
  fresh();
  const h = await handedOver(rig, where);
  rig.calls.length = 0;
  return h;
};

const request = (body: object, svc = rig.svc): Promise<any> => svc.request(body as never, LOCAL) as Promise<any>;
const mutate = (fn: (d: LeadStoreState) => void) => ctxOf(rig.svc).mutate(fn);
const taskOf = (id: string, svc = rig.svc): LeadTask => svc.state().tasks.find((t) => t.id === id)!;
const finish = (taskId: string) => mutate((d) => {
  const t = d.tasks.find((x) => x.id === taskId)!;
  t.state = "done";
  t.finishedAt = clock.t;
});

/** A pass of the timer by a bridge that was up an hour ago too, so nothing gets extra days. */
const pass = async (): Promise<void> => {
  await mutate((d) => { d.cleanup = { ...d.cleanup, lastPassAt: clock.t - HOUR }; });
  await autoCloseFinished(ctxOf(rig.svc), () => false);
};

/** The session is the user's again, with everything it had. */
function survives(s: UserSession): void {
  const row = rig.rows.get(s.id);
  expect(row).toBeDefined();
  expect(row!.archived).not.toBe(true);
  expect(row!.leadTaskId).toBeUndefined();
  expect(row!.leadHandedOver).toBeUndefined();
  expect(row!.agentSessionId).toBe(`conversation-${s.id}`);
  expect(git(s.folder, "rev-parse", "HEAD")).toBe(s.commit);
  expect(git(rig.repo, "rev-parse", `refs/heads/${s.branch}`)).toBe(s.commit);
  expect(readFileSync(s.dirty.path, "utf8")).toBe(s.dirty.text);
  const lost = [`delete:${s.id}`, `archive:${s.id}`, `worktrees.remove:${s.checkoutId}`];
  expect(rig.calls.filter((c) => lost.includes(c))).toEqual([]);
}

/** The store no longer counts it among the agents. */
function released(taskId: string, s: UserSession, svc = rig.svc): void {
  expect(svc.state().workers.filter((w) => w.sessionId === s.id && !w.gone)).toEqual([]);
  expect(taskOf(taskId, svc).handOver?.step).toBe("released");
}

const callsOf = (s: UserSession, kind: string): number => rig.calls.filter((c) => c === `${kind}:${s.id}`).length;
const sentTo = (s: UserSession, lines: readonly { sessionId: string; text: string }[] = rig.injected): string[] =>
  lines.filter((l) => l.sessionId === s.id).map((l) => l.text);
const queue = (s: UserSession, id: string): unknown =>
  ctxOf(rig.svc).outbox.queue({ id, sessionId: s.id, kind: "lead-instruction", text: id } as never);

/** Runs `work` up to the moment the session is given back and nothing is recorded yet, and leaves it there. */
async function crashAtRelease(work: () => Promise<unknown>, atCrash: () => void = () => {}): Promise<void> {
  let reached = false;
  rig.handOver.at = (point) => {
    if (point !== "released") return;
    atCrash();
    reached = true;
    return new Promise(() => {});
  };
  const running = work();
  let early: unknown;
  running.catch((err) => { early = err; });
  await until(() => reached || early !== undefined, "the session to be given back");
  if (early) throw early;
  delete rig.handOver.at;
  rig.svc.dispose();
  stopEverything(rig);
}

async function restart(): Promise<Again> {
  const again = restartedService(rig, { now: () => clock.t, worktrees: copies() }, extras);
  await again.svc.start();
  return again;
}

/** The write after the session was given back is lost. */
function loseReleaseWrite(): void {
  const ctx = ctxOf(rig.svc);
  const real = ctx.mutate;
  rig.handOver.at = (point) => {
    if (point !== "released") return;
    delete rig.handOver.at;
    ctx.mutate = async () => {
      ctx.mutate = real;
      throw new Error("disk full");
    };
  };
}

for (const place of PLACES) {
  describe(`a handed-over session in ${place === "folder" ? "the project folder" : "a copy of the user's own"}`, () => {
    test("survives the user marking its task done, and its branch stays named", async () => {
      const { taskId, s } = await setup(place);
      await finish(taskId);
      expect(await request({ kind: "close_preview", taskId })).toMatchObject({ removable: 0, branchesKept: [], kept: [] });
      await request({ kind: "close_task", taskId });
      expect(taskOf(taskId).closedAt).toBe(clock.t);
      survives(s);
      released(taskId, s);
      expect(rig.rows.get(s.id)!.running).toBe(false);
      expect(taskOf(taskId).branchesLeft).toContain(s.branch);
      expect((await request({ kind: "list_done", offset: 0, limit: 5 })).rows[0].branches).toContain(s.branch);
    });

    test("survives the timer closing its task", async () => {
      const { taskId, s } = await setup(place);
      await finish(taskId);
      clock.t += 6 * DAY_MS;
      await pass();
      expect(taskOf(taskId).closedBy).toBe("timer");
      survives(s);
      released(taskId, s);
      expect(rig.rows.get(s.id)!.running).toBe(false);
    });

    test("survives a cancel", async () => {
      const { taskId, s } = await setup(place);
      expect(await request({ kind: "cancel_task", taskId, confirmed: false })).toEqual({ cancelled: true });
      expect(taskOf(taskId).state).toBe("cancelled");
      survives(s);
      released(taskId, s);
      expect(rig.rows.get(s.id)!.running).toBe(false);
    });

    test("taken back, it is running again and its task is over", async () => {
      const { lead, taskId, s } = await setup(place);
      const before = rig.injected.length;
      await request({ kind: "take_back", sessionId: s.id });
      await until(() => rig.injected.slice(before).some((l) => l.sessionId === lead && l.text.includes(s.name)), "the Lead to be told");
      survives(s);
      released(taskId, s);
      expect(taskOf(taskId)).toMatchObject({ state: "cancelled", handOver: { takenBack: true } });
      expect(taskOf(taskId).busy).toBeUndefined();
      expect(callsOf(s, "start")).toBe(1);
      expect(rig.rows.get(s.id)!.running).toBe(true);
    });

    test("survives the Orchestrator being closed", async () => {
      const { taskId, s } = await setup(place);
      await request({ kind: "close" });
      survives(s);
      released(taskId, s);
      expect(taskOf(taskId).state).toBe("paused");
      expect(rig.rows.get(s.id)!.running).toBe(false);
    });

    for (const [what, body] of [
      ["cancel", (taskId: string) => ({ kind: "cancel_task", taskId, confirmed: true })],
      ["take back", (_: string, s: UserSession) => ({ kind: "take_back", sessionId: s.id })],
    ] as const) {
      test(`a crash between giving it back and recording that, on a ${what}, is settled by the next start`, async () => {
        const { taskId, s } = await setup(place);
        await crashAtRelease(() => request(body(taskId, s)));
        const again = await restart();
        survives(s);
        released(taskId, s, again.svc);
        expect(["working", "queued"]).not.toContain(taskOf(taskId, again.svc).state);
        expect(again.started).not.toContain(s.id);
      });
    }

    for (const when of ["before", "after"] as const) {
      test(`a close by the user that crashed ${when} giving it back is finished by the next start`, async () => {
        const { taskId, s } = await setup(place);
        await finish(taskId);
        if (when === "after") await crashAtRelease(() => request({ kind: "close_task", taskId }));
        else {
          await mutate((d) => {
            d.tasks.find((t) => t.id === taskId)!.busy = { op: "close_task", attemptId: "stale", by: "user", since: clock.t };
          });
          stopEverything(rig);
        }
        const again = await restart();
        await until(() => taskOf(taskId, again.svc).closedAt !== undefined, "the close to finish");
        survives(s);
        released(taskId, s, again.svc);
      });
    }

    test("a reset of damaged data stops it and gives it back", async () => {
      const { s } = await setup(place);
      queue(s, "before the damage");
      rig.svc.dispose();
      const path = leadStorePath(rig.abDir, "p");
      writeFileSync(path, "{ torn");
      rmSync(`${path}.prev`, { force: true });
      const again = await restart();
      expect(again.svc.wire().storeUnreadable).toBe(true);
      expect(rig.rows.get(s.id)).toMatchObject({ leadHandedOver: true, running: true });
      await request({ kind: "reset_store" }, again.svc);
      survives(s);
      expect(rig.rows.get(s.id)!.running).toBe(false);
      expect(again.svc.state().workers).toEqual([]);
    });

    test("no later look at closed tasks touches it, and it is no kept copy", async () => {
      const { taskId, s } = await setup(place);
      await finish(taskId);
      await request({ kind: "close_task", taskId });
      rmSync(s.dirty.path);
      for (let i = 0; i < 3; i++) {
        clock.t += 2 * DAY_MS;
        await pass();
      }
      expect((await request({ kind: "list_kept_copies", taskId })).copies).toEqual([]);
      await expect(request({ kind: "remove_kept_copy", taskId, copyId: s.id, seen: s.commit })).rejects.toBeDefined();
      writeFileSync(s.dirty.path, s.dirty.text);
      survives(s);
    });

    test("a stop that never finishes still gives it back, without a second run", async () => {
      const { taskId, s } = await setup(place);
      rig.handOver.stopTimesOut.add(s.id);
      await request({ kind: "take_back", sessionId: s.id });
      survives(s);
      released(taskId, s);
      expect(callsOf(s, "start")).toBe(0);
    });
  });
}

describe("a session of the user's in an agent's copy", () => {
  /** The copy is clean, so only the session in it can keep it. */
  const inAgentsCopy = async (handed: boolean) => {
    fresh();
    const { taskId, workerId } = await working(rig);
    const checkoutId = rig.rows.get(workerId)!.checkoutId!;
    const { path: folder, branch } = rig.records.get(checkoutId)!;
    const s: UserSession = {
      id: "u1", name: "My session", tool: "claude-code", place: "copy", folder, checkoutId, branch: branch!,
      commit: git(folder, "rev-parse", "HEAD"), dirty: { path: join(folder, "a.txt"), text: readFileSync(join(folder, "a.txt"), "utf8") },
    };
    rig.rows.set(s.id, { id: s.id, name: s.name, tool: s.tool, checkoutId, agentSessionId: "conversation-u1", running: true });
    const second = handed ? (await handedOver(rig, s)).taskId : undefined;
    await finish(taskId);
    rig.calls.length = 0;
    return { taskId, second, s };
  };

  for (const by of ["user", "timer"] as const) for (const handed of [true, false]) {
    test(`${handed ? "handed over" : "their own"}: a close by the ${by} leaves the copy, which goes once the session is archived`, async () => {
      const { taskId, second, s } = await inAgentsCopy(handed);
      if (by === "user") await request({ kind: "close_task", taskId });
      else {
        clock.t += 6 * DAY_MS;
        await pass();
      }
      expect(taskOf(taskId).closedBy).toBe(by);
      expect(git(s.folder, "rev-parse", "HEAD")).toBe(s.commit);
      expect(rig.calls).not.toContain(`worktrees.remove:${s.checkoutId}`);
      expect(callsOf(s, "stop")).toBe(0);
      expect(rig.rows.get(s.id)).toMatchObject({ running: true, ...(handed ? { leadHandedOver: true } : {}) });

      if (second) {
        await request({ kind: "cancel_task", taskId: second, confirmed: true });
        survives(s);
      }
      Object.assign(rig.rows.get(s.id)!, { running: false, archived: true });
      await pass();
      clock.t += 25 * HOUR;
      await pass();
      expect(rig.calls).toContain(`worktrees.remove:${s.checkoutId}`);
    });
  }

  test("opened while the close is already under way: the copy stays", async () => {
    const { taskId, s } = await inAgentsCopy(false);
    const row = rig.rows.get(s.id)!;
    rig.rows.delete(s.id);
    const ctx = ctxOf(rig.svc);
    const run = ctx.git;
    spyOn(ctx, "git").mockImplementation((...args) => {
      // Set just before the folder goes, after every copy was inspected.
      if (ctx.read().workers.some((w) => w.cleanupHeldSince !== undefined)) rig.rows.set(s.id, row);
      return run(...args);
    });
    await request({ kind: "close_task", taskId });
    expect(rig.rows.has(s.id)).toBe(true);
    expect(rig.calls).not.toContain(`worktrees.remove:${s.checkoutId}`);
    expect(git(s.folder, "rev-parse", "HEAD")).toBe(s.commit);
    expect(taskOf(taskId).closedBy).toBe("user");
    expect(ctx.read().workers.filter((w) => w.taskId === taskId).map((w) => [w.gone, w.cleanupHeldSince])).toEqual([[undefined, undefined]]);
  });
});

describe("lines for a session that was given back", () => {
  test("one still queued is not delivered", async () => {
    const { lead, s } = await setup("folder");
    queue(s, "while handed over");
    expect(sentTo(s)).toEqual(["while handed over"]);
    rig.deliverable = new Set([lead]);
    queue(s, "too late");
    await request({ kind: "take_back", sessionId: s.id });
    rig.deliverable = "all";
    rig.svc.drainOutbox();
    expect(sentTo(s)).toEqual(["while handed over"]);
  });

  test("one queued, or freed by an answered card, before that is recorded is not delivered", async () => {
    const { lead, s } = await setup("folder");
    const held = await rig.call(lead, "send_to_worker", { workerId: s.id, text: "run mkfs.ext4 /dev/sda1 now" });
    const card = rig.svc.state().approvals.find((a) => a.state === "open" && a.workerId === s.id);
    expect({ held, card }).toMatchObject({ card: { workerId: s.id } });
    let answered = false;
    rig.handOver.at = async (point) => {
      if (point !== "released") return;
      queue(s, "in between");
      await request({ kind: "answer_approval", approvalId: card!.id, decision: "approve_once" }).catch(() => {});
      answered = true;
    };
    await request({ kind: "take_back", sessionId: s.id });
    expect(answered).toBe(true);
    rig.svc.drainOutbox();
    expect(sentTo(s)).toEqual([]);
    expect(ctxOf(rig.svc).outbox.lines.filter((l) => l.sessionId === s.id)).toEqual([]);
  });

  test("one left by a crash is gone after the start that gives the session back", async () => {
    const { lead, s } = await setup("folder");
    rig.deliverable = new Set([lead]);
    await crashAtRelease(() => request({ kind: "take_back", sessionId: s.id }), () => void queue(s, "in between"));
    const again = await restart();
    again.svc.drainOutbox();
    survives(s);
    expect(sentTo(s, again.injected)).toEqual([]);
    expect(ctxOf(again.svc).outbox.lines.filter((l) => l.sessionId === s.id)).toEqual([]);
  });

  test("one from before the data was damaged is gone after a reset", async () => {
    const { lead, s } = await setup("folder");
    rig.deliverable = new Set([lead]);
    queue(s, "from before");
    rig.svc.dispose();
    stopEverything(rig);
    const path = leadStorePath(rig.abDir, "p");
    writeFileSync(path, "{ torn");
    rmSync(`${path}.prev`, { force: true });
    const again = await restart();
    expect(ctxOf(again.svc).outbox.lines.map((l) => l.text)).toContain("from before");
    await request({ kind: "reset_store" }, again.svc);
    again.svc.drainOutbox();
    expect(sentTo(s, again.injected)).toEqual([]);
    expect(ctxOf(again.svc).outbox.lines.filter((l) => l.sessionId === s.id)).toEqual([]);
  });

  test("a marked session the store does not know gets none", async () => {
    const { s } = await setup("folder");
    await mutate((d) => { d.workers = d.workers.filter((w) => w.sessionId !== s.id); });
    queue(s, "from nobody");
    expect(sentTo(s)).toEqual([]);
  });
});

test("a full store never drops a session that is handed over", async () => {
  const { taskId, s } = await setup("copy");
  await mutate((d) => {
    const w = d.workers[0]!;
    w.wantRunning = false;
    const { handedOver: _, ...own } = structuredClone(w);
    while (d.workers.length < MAX_WORKERS_STORED) d.workers.push({ ...own, sessionId: `own-${d.workers.length}`, taskId: "other" });
  });
  await mutate((d) => {
    expect(ring.workerFits(d)).toBe(false);
    d.workers.find((w) => w.sessionId === "own-1")!.gone = true;
    ring.worker(d, { ...structuredClone(d.workers.find((w) => w.sessionId === "own-2")!), sessionId: "one more" });
  });
  await mutate((d) => {
    const t = d.tasks.find((x) => x.id === taskId)!;
    Object.assign(t, { state: "done", finishedAt: 1, closedAt: 1 });
    for (let i = 0; i <= MAX_FINISHED_TASKS_KEPT; i++) d.tasks.push({ ...structuredClone(t), id: `old-${i}`, closedAt: i + 2 });
  });
  // A closed task may go only once it is in the done record, which the write that closed it is followed by.
  await mutate(() => {});
  expect(rig.svc.state().tasks.length).toBeLessThanOrEqual(MAX_FINISHED_TASKS_KEPT);
  expect(taskOf(taskId)).toBeDefined();
  expect(rig.svc.state().workers.find((w) => w.sessionId === s.id)?.gone).toBeUndefined();
});

describe("giving it back could not be recorded", () => {
  for (const [what, later, state] of [
    ["cancel", (taskId: string) => request({ kind: "cancel_task", taskId, confirmed: true }), "cancelled"],
    ["mark done", async (taskId: string) => { await finish(taskId); await request({ kind: "close_task", taskId }); }, "done"],
    ["close of the Orchestrator", () => request({ kind: "close" }), "paused"],
  ] as const) {
    test(`a later ${what} records it and leaves the user's running session alone`, async () => {
      const { lead, taskId, s } = await setup("copy");
      loseReleaseWrite();
      await expect(request({ kind: "take_back", sessionId: s.id })).rejects.toBeDefined();
      expect(await rig.call(lead, "stop_worker", { workerId: s.id })).toMatchObject({ ok: false, error: { code: "WORKER_GONE" } });
      expect(rig.errors.map(String)).toContain("Error: disk full");
      expect(rig.rows.get(s.id)!.running).toBe(true);
      rig.calls.length = 0;
      await later(taskId);
      expect(callsOf(s, "stop")).toBe(0);
      expect(rig.rows.get(s.id)!.running).toBe(true);
      expect(taskOf(taskId).state).toBe(state);
      survives(s);
      released(taskId, s);
    });
  }

  test("during a close by the user, the next start records it", async () => {
    const { taskId, s } = await setup("copy");
    await finish(taskId);
    loseReleaseWrite();
    await request({ kind: "close_task", taskId }).catch(() => {});
    expect(rig.errors.map(String)).toContain("Error: disk full");
    expect((await request({ kind: "list_kept_copies", taskId })).copies).toEqual([]);
    clock.t += 2 * DAY_MS;
    await pass();
    survives(s);
    rig.svc.dispose();
    stopEverything(rig);
    const again = await restart();
    survives(s);
    released(taskId, s, again.svc);
  });
});

for (const [what, body] of [
  ["cancel", (taskId: string) => ({ kind: "cancel_task", taskId, confirmed: true })],
  ["take back", (_: string, s: UserSession) => ({ kind: "take_back", sessionId: s.id })],
] as const) {
  test(`whichever write a ${what} got to before a crash, no task is left alive with nobody to run it`, async () => {
    const writes: { data: string; row: object }[] = [];
    let session: UserSession | undefined;
    const write = (path: string, data: string): void => {
      writeFileSync(path, data);
      if (session) writes.push({ data, row: structuredClone(rig.rows.get(session.id)!) });
    };
    fresh({ storeIo: { writeFile: write, writeFileDurable: write } });
    const { taskId, s } = await handedOver(rig, "copy");
    session = s;
    await request(body(taskId, s));
    session = undefined;
    rig.svc.dispose();
    const alive = (tasks: readonly LeadTask[]) => tasks.filter((t) => t.handOver?.step === "released" && (t.state === "working" || t.state === "queued"));
    expect(writes.map((w) => alive(JSON.parse(w.data).tasks))).toEqual(writes.map(() => []));
    expect(taskOf(taskId)).toMatchObject({ state: "cancelled", handOver: { step: "released" } });

    for (const w of writes) {
      writeFileSync(leadStorePath(rig.abDir, "p"), w.data);
      rig.rows.set(s.id, { ...(w.row as { id: string }), running: false });
      const again = await restart();
      const row = rig.rows.get(s.id)!;
      expect(alive(again.svc.state().tasks)).toEqual([]);
      expect(row.leadHandedOver === true).toBe(again.svc.state().workers.some((x) => x.sessionId === s.id && !x.gone));
      again.svc.dispose();
    }
  });
}

describe("a task whose session the user has back", () => {
  const refused = async (body: object): Promise<void> => {
    await expect(request(body)).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
  };

  test("cannot be resumed after the Orchestrator was closed, though it was queued then", async () => {
    const { taskId } = await setup("folder");
    await mutate((d) => { d.tasks.find((t) => t.id === taskId)!.state = "queued"; });
    await request({ kind: "close" });
    expect(taskOf(taskId).state).toBe("paused");
    await refused({ kind: "resume_task", taskId });
    expect(taskOf(taskId).state).toBe("paused");
  });

  test("cannot be reopened, and stays done", async () => {
    const { lead, taskId, s } = await setup("folder");
    await mutate((d) => { d.tasks.find((t) => t.id === taskId)!.goals[0]!.state = "done"; });
    await finish(taskId);
    await request({ kind: "take_back", sessionId: s.id });
    const goal = taskOf(taskId).goals[0]!;
    await refused({ kind: "reopen_goal", goalId: goal.id });
    const { messageId } = await request({ kind: "say", text: "merge it into development" });
    const added = await rig.call(lead, "add_goal", {
      taskId, title: "Merge it", quote: "merge it into development", userMessageId: messageId,
      proof: { kind: "merge", into: "development" }, expects: "the merge commit",
    });
    expect(added).toMatchObject({ ok: false, error: { code: "INVALID_ARGUMENT" } });
    expect(taskOf(taskId)).toMatchObject({ state: "done", goals: [{ id: goal.id, state: "done" }] });
  });

  test("is paused by a start that finds a marked session and no agent for it, and nothing is adopted", async () => {
    const { taskId, s } = await setup("copy");
    await mutate((d) => { d.workers = []; });
    rig.svc.dispose();
    stopEverything(rig);
    const again = await restart();
    survives(s);
    released(taskId, s, again.svc);
    expect(again.svc.state().workers).toEqual([]);
    expect(taskOf(taskId, again.svc).state).toBe("paused");
    expect(again.started).not.toContain(s.id);
  });

  test("is not queued by the end of what it was waiting for", async () => {
    const { lead, taskId, s } = await setup("folder");
    const { taskId: other } = await draftTask(rig, lead, 7);
    await finish(other);
    await mutate((d) => { Object.assign(d.tasks.find((t) => t.id === taskId)!, { state: "paused", waitingOnTaskId: other }); });
    delete rig.rows.get(s.id)!.leadTaskId;
    delete rig.rows.get(s.id)!.leadHandedOver;
    rig.svc.dispose();
    stopEverything(rig);
    const again = await restart();
    released(taskId, s, again.svc);
    expect(taskOf(taskId, again.svc).state).toBe("paused");
  });
});

test("a hand over a crash cut short waits again, with the session the user's meanwhile", async () => {
  const { taskId, s } = await setup("copy");
  await mutate((d) => {
    const t = d.tasks.find((x) => x.id === taskId)!;
    t.handOver!.step = "restarting";
    t.busy = { op: "start_worker", attemptId: "stale", since: clock.t };
    // Otherwise the restarted bridge takes the session at once.
    d.lead!.status = "paused";
  });
  rig.svc.dispose();
  stopEverything(rig);
  const again = await restart();
  survives(s);
  expect(taskOf(taskId, again.svc)).toMatchObject({ state: "working", handOver: { step: "waiting" } });
  expect(again.svc.state().workers).toEqual([]);
  expect(again.svc.state().userMessages.some((m) => m.handOver?.ended)).toBe(false);
  expect(again.started).not.toContain(s.id);
});

test("the branch of a handed-over session stays the user's: another task may merge into it", async () => {
  const { lead, taskId, s } = await setup("folder");
  const listed = async () => ((await request({ kind: "list_branches" })).agentBranches ?? []).map((b: { branch: string }) => b.branch);
  expect(await listed()).not.toContain(s.branch);
  const text = `fix the footer and merge it into ${s.branch}`;
  const { messageId } = await request({ kind: "say", text });
  const made = await rig.call(lead, "create_task", {
    title: "Footer", short: "Footer", areas: ["ui"], userMessageIds: [messageId],
    goals: [{ title: "Merge it", quote: text, userMessageId: messageId, proof: { kind: "merge", into: s.branch }, expects: "the merge commit" }],
  });
  expect(made).toMatchObject({ ok: true });
  await request({ kind: "cancel_task", taskId, confirmed: true });
  expect(await listed()).not.toContain(s.branch);
});

test("only a session the Orchestrator has can be taken back, and not while its task is busy", async () => {
  const { taskId, s } = await setup("folder");
  const other = userSession(rig, { place: "folder" });
  await expect(request({ kind: "take_back", sessionId: other.id })).rejects.toMatchObject({ code: "UNKNOWN_WORKER" });
  await mutate((d) => { d.tasks.find((t) => t.id === taskId)!.busy = { op: "restart_worker", attemptId: "a", since: clock.t }; });
  await expect(request({ kind: "take_back", sessionId: s.id })).rejects.toMatchObject({ code: "TASK_BUSY" });
  expect(rig.rows.get(s.id)).toMatchObject({ running: true, leadHandedOver: true });
  expect(rig.calls).toEqual([]);
});

for (const [what, starts, end] of [
  ["pauses its task", 0, (taskId: string) => request({ kind: "pause_task", taskId })],
  ["cancels its task", 0, (taskId: string) => request({ kind: "cancel_task", taskId, confirmed: true })],
  ["takes it back", 1, (_: string, s: UserSession) => request({ kind: "take_back", sessionId: s.id })],
  ["takes it back and that cannot be recorded", 1, (_: string, s: UserSession) => {
    loseReleaseWrite();
    return request({ kind: "take_back", sessionId: s.id }).catch(() => {});
  }],
] as const) {
  test(`a restart by the Lead starts nothing when the user ${what} while room is made for it`, async () => {
    const { lead, taskId, s } = await setup("copy");
    await rig.call(lead, "stop_worker", { workerId: s.id });
    await mutate((d) => {
      const { handedOver: _h, ...own } = structuredClone(d.workers.find((w) => w.sessionId === s.id)!);
      for (let i = 0; i < MAX_WORKERS_PER_LEAD; i++) {
        d.workers.push({ ...own, sessionId: `idle-${i}`, taskId: "over", checkoutKind: "project", branch: null, wantRunning: true });
        rig.rows.set(`idle-${i}`, { id: `idle-${i}`, name: "Idle", tool: s.tool, leadTaskId: "over", running: true });
      }
      const { handOver: _o, busy: _b, ...task } = structuredClone(d.tasks.find((t) => t.id === taskId)!);
      d.tasks.push({ ...task, id: "over", order: 99, state: "done", finishedAt: clock.t });
    });
    const { sessions } = ctxOf(rig.svc).deps;
    const stop = sessions.stop;
    let ended = false;
    sessions.stop = async (id) => {
      await stop(id);
      if (!id.startsWith("idle-") || ended) return;
      ended = true;
      await end(taskId, s);
    };
    expect(await rig.call(lead, "restart_worker", { workerId: s.id })).toMatchObject({ ok: false });
    expect(ended).toBe(true);
    // Only the user's own start, when they took it back.
    expect(callsOf(s, "start")).toBe(starts);
  });
}

test("a handed-over session is never replaced by a fresh agent", async () => {
  const { lead, taskId, s } = await setup("copy");
  rig.rows.get(s.id)!.running = false;
  rig.svc.onWorkerExited(s.id, { exitCode: 2 });
  const card = () => rig.svc.state().needsYou.find((n) => n.kind === "worker_exited");
  await until(() => card() !== undefined, "the exit to be raised");
  for (const over of [{ fresh: true }, { fresh: true, tool: "codex" }, { tool: "codex" }]) {
    expect(await rig.call(lead, "restart_worker", { workerId: s.id, ...over })).toMatchObject({ ok: false, error: { code: "INVALID_ARGUMENT" } });
  }
  await expect(request({ kind: "restart_worker", workerId: s.id, fresh: true })).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
  await expect(request({ kind: "answer_needs_you", needsYouId: card()!.id, choice: "hand_to_fresh" })).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
  expect(card()!.resolvedAt).toBeUndefined();
  expect(rig.svc.state().workers.filter((w) => w.taskId === taskId).map((w) => w.sessionId)).toEqual([s.id]);
  expect(await rig.call(lead, "restart_worker", { workerId: s.id })).toMatchObject({ ok: true });
  expect(rig.rows.get(s.id)).toMatchObject({ running: true, leadHandedOver: true });
});

test("cancelling a task that only waited for a session lets go of it; one given back earlier keeps its new promise", async () => {
  const { taskId, s } = await setup("folder");
  const waitFor = (id: string, step: "waiting" | "released") => mutate((d) => {
    d.workers = [];
    d.tasks.find((t) => t.id === id)!.handOver!.step = step;
    for (const m of d.userMessages) if (m.handOver) delete m.handOver.ended;
  });
  const held = () => rig.svc.state().userMessages.some((m) => m.handOver?.sessionId === s.id && !m.handOver.ended);
  await waitFor(taskId, "waiting");
  await request({ kind: "cancel_task", taskId, confirmed: true });
  expect(held()).toBe(false);
  await mutate((d) => { d.tasks.find((t) => t.id === taskId)!.state = "paused"; });
  await waitFor(taskId, "released");
  await request({ kind: "cancel_task", taskId, confirmed: true });
  expect(taskOf(taskId).state).toBe("cancelled");
  expect(held()).toBe(true);
});
