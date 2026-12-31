import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { appendFileSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { LeadDoneLog, doneLogPath, doneRecordFor } from "../../src/lead/done-log";
import type { LeadStoreState, LeadTask } from "../../src/lead/contracts";
import { emptyLeadState, leadStorePath } from "../../src/lead/store";
import type { LeadCtx, LeadService } from "../../src/lead/service";
import { goal, task } from "./wire-fixtures";
import { LOCAL, REMOTE, commitIn, draftTask, makeRig, openLeadRow, restartedService, working, type Rig } from "./support";

type Goal = LeadTask["goals"][number];

const closed = (id: string, closedAt: number, over: Partial<LeadTask> = {}): LeadTask =>
  task({ id, title: `Task ${id}`, state: "done", startedAt: 1, finishedAt: closedAt - 1, closedAt, ...over });
const stateOf = (...tasks: LeadTask[]): LeadStoreState => ({ ...emptyLeadState("p"), tasks });

describe("the record file", () => {
  let dir: string;
  beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "antgrid-done-")); });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));
  const log = () => new LeadDoneLog(dir, "p");
  const ids = (l: LeadDoneLog) => l.page(0, 50).rows.map((r) => r.id);

  test("it lies in the project's own data folder, which goes with the project", () => {
    expect(doneLogPath(dir, "p")).toBe(join(dir, "agents", "p", "lead-done.jsonl"));
  });

  test("rows come newest first, in pages, and survive a restart", () => {
    log().reconcile(stateOf(closed("a", 10), closed("c", 30), closed("b", 20)));
    const again = log();
    expect(again.count).toBe(3);
    expect(ids(again)).toEqual(["c", "b", "a"]);
    expect(again.page(1, 1)).toMatchObject({ total: 3, rows: [{ id: "b" }] });
    expect(again.page(9, 5)).toEqual({ rows: [], total: 3 });
  });

  test("a task already recorded is not written twice", () => {
    const l = log();
    l.reconcile(stateOf(closed("a", 10)));
    const size = readFileSync(doneLogPath(dir, "p"), "utf8").length;
    l.reconcile(stateOf(closed("a", 10)));
    log().reconcile(stateOf(closed("a", 10)));
    expect(readFileSync(doneLogPath(dir, "p"), "utf8")).toHaveLength(size);
  });

  test("a bad line is skipped, the last row of an id wins, and a torn end does not swallow the next row", () => {
    log().reconcile(stateOf(closed("a", 10), closed("b", 20)));
    const path = doneLogPath(dir, "p");
    appendFileSync(path, `not json\n${JSON.stringify({ ...doneRecordFor(stateOf(), closed("a", 40))!, title: "Newer" })}\n{"id":"tor`);
    const l = log();
    expect(l.page(0, 9).rows.map((r) => r.title)).toEqual(["Newer", "Task b"]);
    l.reconcile(stateOf(closed("c", 50)));
    expect(ids(log())).toEqual(["c", "a", "b"]);
  });

  test("a failed append is not counted and the next pass writes it", () => {
    let fail = true;
    const l = new LeadDoneLog(dir, "p", {
      appendFile: (p, data) => {
        if (fail) throw Object.assign(new Error("full"), { code: "ENOSPC" });
        appendFileSync(p, data);
      },
      readFile: () => { throw Object.assign(new Error("none"), { code: "ENOENT" }); },
    });
    log().reconcile(stateOf(closed("seed", 1)));
    expect(l.reconcile(stateOf(closed("a", 10)))).toBe(false);
    expect(l.count).toBe(0);
    fail = false;
    expect(l.reconcile(stateOf(closed("a", 10)))).toBe(true);
    expect(ids(log())).toContain("a");
  });

  test("what was never work gets no row", () => {
    expect(doneRecordFor(stateOf(), closed("a", 10, { startedAt: undefined }))).toBeUndefined();
    expect(doneRecordFor(stateOf(), closed("a", 10, { state: "draft" }))).toBeUndefined();
    expect(doneRecordFor(stateOf(), task({ id: "a", state: "done", startedAt: 1 }))).toBeUndefined();
  });

  test("a row says when an answer is kept", () => {
    expect(doneRecordFor(stateOf(), closed("a", 10, { noBranch: true, answeredAt: 8 }))).toMatchObject({ noBranch: true, answer: true });
    expect(doneRecordFor(stateOf(), closed("a", 10, { noBranch: true }))!.answer).toBeUndefined();
  });

  test("a row of a task with a branch says it too", () => {
    const row = doneRecordFor(stateOf(), closed("a", 10, { answeredAt: 8 }))!;
    expect(row.answer).toBe(true);
    expect(row.noBranch).toBeUndefined();
  });

  test("a row says the user's own session did it, and whether taking it back is what ended the task", () => {
    const handOver = { sessionId: "s1", name: "Login", tool: "claude", step: "released" as const, since: 2 };
    const row = (over: Partial<LeadTask>) => doneRecordFor(stateOf(), closed("a", 10, over))!;
    expect(row({ handOver })).toMatchObject({ handedOver: true });
    expect(row({ handOver }).takenBack).toBeUndefined();
    expect(row({ state: "cancelled", handOver: { ...handOver, takenBack: true } }).takenBack).toBe(true);
    expect(row({ handOver: { ...handOver, takenBack: true } }).takenBack).toBeUndefined();
    expect(row({ state: "cancelled", handOver: { ...handOver, step: "waiting" } }).handedOver).toBeUndefined();
  });

  test("a row says what the task came to", () => {
    const row = doneRecordFor(stateOf(), closed("a", 10, {
      doneSummary: "Login works", closedBy: "user", branchesLeft: ["fix/login"],
      goals: [
        goal({ id: "g1", state: "done", proof: { kind: "merge", into: "main" } }) as Goal,
        goal({ id: "g2", state: "active", proof: { kind: "report" } }) as Goal,
        goal({ id: "g3", state: "dropped", proof: { kind: "report" } }) as Goal,
      ],
    }));
    expect(row).toMatchObject({ summary: "Login works", closedBy: "user", n: 1, m: 2, mergedInto: ["main"], branches: ["fix/login"] });
  });

  test("a task closed before the closer was kept is read from its history, or left unknown", () => {
    const old = (text: string) => doneRecordFor(stateOf(), closed("a", 10, { history: [{ id: "h", at: 10, kind: "task_closed", text }] }))!.closedBy;
    expect(old("Closed by itself 7 days after it finished.")).toBe("timer");
    expect(old("Task closed.")).toBeUndefined();
  });
});

describe("the service keeps it", () => {
  let rig: Rig;
  let extras: LeadService[] = [];
  afterEach(() => {
    for (const x of extras) x.dispose();
    extras = [];
    rig?.cleanup();
  });
  const mutate = (fn: (d: LeadStoreState) => void) => (rig.svc as unknown as { ctx: LeadCtx }).ctx.mutate(fn);
  const list = (from = LOCAL, args: object = {}) => rig.svc.request({ kind: "list_done", offset: 0, limit: 20, ...args } as never, from) as Promise<any>;

  async function closeOne(commit = false) {
    rig = makeRig();
    const w = await working(rig);
    const worker = rig.svc.state().workers[0]!;
    if (commit) commitIn(worker.profile.checkoutPath, "b.txt");
    await rig.svc.request({ kind: "cancel_task", taskId: w.taskId, confirmed: true } as never, LOCAL);
    await rig.svc.request({ kind: "close_task", taskId: w.taskId } as never, LOCAL);
    return { ...w, branch: worker.branch! };
  }

  test("a close writes one row with the closer and the branch that was kept, and the frame counts it", async () => {
    const { taskId, branch } = await closeOne(true);
    const page = await list();
    expect(page).toMatchObject({ total: 1, rows: [{ id: taskId, state: "cancelled", closedBy: "user", branches: [branch] }] });
    expect(rig.svc.wire().doneCount).toBe(1);
  });

  test("a merged branch, deleted with its copy, is not named", async () => {
    await closeOne();
    expect((await list()).rows[0].branches).toEqual([]);
  });

  test("a copy kept for its uncommitted changes is counted, and no longer once it is gone", async () => {
    rig = makeRig();
    const { taskId } = await working(rig);
    writeFileSync(join(rig.svc.state().workers[0]!.profile.checkoutPath, "unsaved.txt"), "x");
    await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    expect((await list()).rows[0].copiesKept).toBe(1);
    await mutate((d) => { for (const w of d.workers) w.gone = true; });
    const page = await list();
    expect(page.total).toBe(1);
    expect(page.rows[0].copiesKept).toBeUndefined();
  });

  test("a copy that was deleted is not counted as kept", async () => {
    await closeOne(true);
    expect((await list()).rows[0].copiesKept).toBeUndefined();
  });

  test("the frame that drops the task already carries the new count", async () => {
    rig = makeRig();
    const { taskId } = await working(rig);
    await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
    const seen: [boolean, number][] = [];
    const off = rig.svc.onChange(() => {
      const w = rig.svc.wire();
      seen.push([w.tasks.some((t) => t.id === taskId), w.doneCount]);
    });
    await rig.svc.request({ kind: "close_task", taskId } as never, LOCAL);
    off();
    expect(seen.length).toBeGreaterThan(0);
    for (const [shown, count] of seen) expect(count).toBe(shown ? 0 : 1);
  });

  test("the phone reads it too, and it works while the orchestrator is closed", async () => {
    await closeOne();
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    expect((await list(REMOTE)).total).toBe(1);
  });

  test("a discarded draft leaves no row", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    await rig.svc.request({ kind: "discard_draft", taskId } as never, LOCAL);
    expect((await list()).total).toBe(0);
    expect(rig.svc.state().tasks.some((t) => t.id === taskId && t.closedAt === undefined)).toBe(false);
  });

  test("a reset leaves the record alone", async () => {
    await closeOne();
    const store = leadStorePath(rig.abDir, "p");
    writeFileSync(store, "not json");
    writeFileSync(`${store}.prev`, "not json");
    const again = restartedService(rig, {}, extras);
    await again.svc.start();
    expect(again.svc.wire()).toMatchObject({ storeUnreadable: true, doneCount: 1 });
    await again.svc.request({ kind: "reset_store" } as never, LOCAL);
    expect(again.svc.state().tasks).toHaveLength(0);
    expect(await again.svc.request({ kind: "list_done", offset: 0, limit: 5 } as never, LOCAL)).toMatchObject({ total: 1 });
  });

  test("a task closed with no row, by an older version or before a crash, gets one at start-up", async () => {
    await closeOne();
    rmSync(doneLogPath(rig.abDir, "p"));
    const again = restartedService(rig, {}, extras);
    await again.svc.start();
    await again.svc.request({ kind: "list_done", offset: 0, limit: 5 } as never, LOCAL);
    expect(existsSync(doneLogPath(rig.abDir, "p"))).toBe(true);
    expect(again.svc.wire().doneCount).toBe(1);
  });

  test("closed tasks the first write after start-up prunes are recorded before it", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    const path = leadStorePath(rig.abDir, "p");
    const stored = JSON.parse(readFileSync(path, "utf8")) as LeadStoreState;
    for (let i = 0; i < 120; i++) stored.tasks.push(closed(`t${i}`, 10 + i));
    writeFileSync(path, JSON.stringify(stored));
    const again = restartedService(rig, {}, extras);
    await again.svc.start();
    await again.svc.request({ kind: "set_cleanup_after", days: 3 } as never, LOCAL);
    expect(again.svc.state().tasks.length).toBeLessThan(120);
    expect(again.svc.wire().doneCount).toBe(120);
  });

  test("more closed tasks than the store keeps are all still in the record", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    for (let round = 0; round < 3; round++) {
      await mutate((d) => {
        for (let i = 0; i < 50; i++) d.tasks.push(closed(`t${round}-${i}`, 10 + round * 50 + i));
      });
    }
    expect(rig.svc.state().tasks.length).toBeLessThan(150);
    expect((await list()).total).toBe(150);
  });
});
