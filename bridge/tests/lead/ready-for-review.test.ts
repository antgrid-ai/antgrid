import { afterEach, describe, expect, test } from "bun:test";
import { LEAD_TOOL_SPECS, MAX_TASKS_STORED, type LeadStoreState } from "../../src/lead/contracts";
import { leadAdvertSummary } from "../../src/lead/lead-advert";
import { queuedCause } from "../../src/lead/slots";
import { leadStateView } from "../../src/lead/state-header";
import { LEAD_EVENT, renderLeadStateBlock } from "../../src/lead/templates";
import { heldByCard } from "../../src/lead/todo-order";
import { LOCAL, draftTask, makeRig, openLeadRow, working, type Rig } from "./support";
import { approval, needsYou, store, task } from "./wire-fixtures";

let rig: Rig | undefined;
afterEach(() => {
  rig?.cleanup();
  rig = undefined;
});

const mutateOf = (r: Rig) => (r.svc as unknown as { ctx: { mutate(fn: (d: LeadStoreState) => void): Promise<void> } }).ctx.mutate;

test("opening a new orchestrator keeps the period and the muted pushes", async () => {
  rig = makeRig();
  await openLeadRow(rig);
  await mutateOf(rig)((d) => {
    d.lead!.cleanupAfterDays = null;
    d.lead!.markDoneAfterDays = null;
    d.lead!.quietPushes = ["done"];
  });
  await rig.svc.request({ kind: "close" } as never, LOCAL);
  await openLeadRow(rig);
  expect(rig.svc.state().lead).toMatchObject({ status: "running", cleanupAfterDays: null, markDoneAfterDays: null, quietPushes: ["done"] });
});

describe("cards that hold nothing for keep going", () => {
  const item = (dep: Record<string, unknown>, rows: Parameters<typeof needsYou>[0][], approvals = false) => {
    const before = task({ id: "before", ...dep });
    const next = task({ id: "next", state: "draft", afterTaskIds: ["before"] });
    return {
      state: store({
        tasks: [before, next],
        needsYou: rows.map((r) => needsYou({ taskId: "before", ...r })),
        approvals: approvals ? [approval({ taskId: "before" })] : [],
      }),
      next,
    };
  };
  const held = (dep: Record<string, unknown>, rows: Parameters<typeof needsYou>[0][], approvals = false) => {
    const s = item(dep, rows, approvals);
    return heldByCard(s.state, s.next);
  };

  test("a held cleanup, anything on a closed task and a question on a finished one", () => {
    expect(held({ state: "done", finishedAt: 2 }, [{ kind: "cleanup_held" }])).toBe(false);
    expect(held({ state: "done", finishedAt: 2, closedAt: 3 }, [{ kind: "worker_failed" }], true)).toBe(false);
    expect(held({ state: "done", finishedAt: 2 }, [{ kind: "lead_question" }])).toBe(false);
  });

  test("a question on a running task, and other cards on a finished one, still hold", () => {
    expect(held({ state: "working" }, [{ kind: "lead_question" }])).toBe(true);
    expect(held({ state: "done", finishedAt: 2 }, [{ kind: "worker_question" }])).toBe(true);
    expect(held({ state: "done", finishedAt: 2 }, [], true)).toBe(true);
  });
});

describe("what the Lead reads about finished and dead tasks", () => {
  const head = (s: LeadStoreState) =>
    renderLeadStateBlock(leadStateView(s, ["t"], 1000)!).split("\n").find((l) => l.includes("(task t)"))!;

  test("a finished task reads Ready for review until it is closed", () => {
    expect(head(store({ tasks: [task({ id: "t", state: "done", finishedAt: 2 })] }))).toContain(" · Ready for review");
    expect(head(store({ tasks: [task({ id: "t", state: "done", finishedAt: 2, closedAt: 3 })] }))).toContain(" · done · closed");
  });

  test("a finished task with a kept answer reads Answered until it is closed", () => {
    const answered = { id: "t", state: "done", finishedAt: 2, noBranch: true, answeredAt: 2 } as const;
    expect(head(store({ tasks: [task(answered)] }))).toContain(" · Answered");
    expect(head(store({ tasks: [task({ ...answered, closedAt: 3 })] }))).toContain(" · done · closed");
    expect(head(store({ tasks: [task({ ...answered, state: "working" })] }))).toContain(" · working");
    expect(head(store({ tasks: [task({ ...answered, answeredAt: undefined })] }))).toContain(" · Ready for review");
  });

  test("a kept report leaves a task with a branch Ready for review", () => {
    expect(head(store({ tasks: [task({ id: "t", state: "done", finishedAt: 2, answeredAt: 2 })] }))).toContain(" · Ready for review");
  });

  test("get_state tells the Lead how the user sees a done task", () => {
    expect(LEAD_TOOL_SPECS.find((t) => t.name === "get_state")!.description).toContain("shown to the user as Ready for review, or as Answered when its answer is kept, until they or the timer mark it Done");
  });

  test("the finished-task event names who marks it Done", () => {
    expect(LEAD_EVENT.task_done({ t: "Fix" })).toContain("Ready for review until they, or the timer, mark it Done.");
    const answered = LEAD_EVENT.task_done({ t: "Fix", noBranch: 1, answered: "now" });
    expect(answered).toContain("is done. Its answer is kept, and the user sees the task as Answered until they, or the timer, mark it Done.");
    expect(answered).not.toContain("Ready for review");
    const older = LEAD_EVENT.task_done({ t: "Fix", noBranch: 1, answered: "before" });
    expect(older).toContain("is done. Nothing was kept for what finished it now, so the user sees the task as Answered with its earlier answer until they");
  });

  test("a wait on a cancelled or removed task says it cannot end", () => {
    const cancelled = task({ id: "dep", title: "Schema", state: "cancelled" });
    const queued = (over: Record<string, unknown>, deps = [cancelled]) =>
      store({ tasks: [task({ id: "t", state: "queued", ...over }), ...deps] });
    expect(head(queued({ afterTaskIds: ["dep"] }))).toContain("waits on Schema, which was cancelled and will not finish");
    expect(head(queued({ afterTaskIds: ["gone"] }, []))).toContain("waits on a task that was removed and will not finish");
    expect(head(queued({ state: "paused", waitingOnTaskId: "dep" }))).toContain("declared wait cannot end: Schema was cancelled");
    const s = queued({ afterTaskIds: ["dep"] });
    expect(queuedCause(s, s.tasks[0]!)).toEqual({ cause: "dependency", on: "Schema (cancelled)" });
    const none = queued({ afterTaskIds: ["gone"] }, []);
    expect(queuedCause(none, none.tasks[0]!)).toEqual({ cause: "dependency", on: "a task that was removed" });
  });
});

test("the advert leaves a cancelled task out, so tasks minus unfinished is what waits for review", () => {
  const a = leadAdvertSummary(store({
    tasks: [task({ state: "working" }), task({ state: "done" }), task({ state: "cancelled" })],
  }))!;
  expect([a.tasks, a.unfinished]).toEqual([2, 1]);
});

describe("starting an agent at the limit", () => {
  /** Eight wanted agents: the real one on a running task, plus seven on tasks finished at 100, 101, ... */
  async function full(r: Rig, over: { state?: "done" | "working"; inControl?: boolean } = {}) {
    const started = await working(r);
    await mutateOf(r)((d) => {
      for (let i = 0; i < 7; i++) {
        d.tasks.push(task({ id: `old-${i}`, state: over.state ?? "done", finishedAt: 106 - i, order: i + 5 }));
        d.workers.push({
          ...d.workers[0]!, sessionId: `pad-${i}`, taskId: `old-${i}`, wantRunning: true,
          ...(over.inControl ? { inControl: { since: 1, via: "typed" as const } } : {}),
        });
      }
    });
    for (let i = 0; i < 7; i++) r.rows.set(`pad-${i}`, { id: `pad-${i}`, running: true } as never);
    await r.call(started.id, "stop_worker", { workerId: started.workerId });
    await mutateOf(r)((d) => {
      d.workers.push({ ...d.workers[1]!, sessionId: "pad-7", taskId: "old-0", wantRunning: true });
    });
    r.rows.set("pad-7", { id: "pad-7", running: true } as never);
    return started;
  }
  const wanted = (r: Rig, id: string) => r.svc.state().workers.find((w) => w.sessionId === id)!.wantRunning;
  const restart = (r: Rig, s: { id: string; workerId: string }) => r.call(s.id, "restart_worker", { workerId: s.workerId });

  test("the idle agent of the task finished longest ago gives way, keeping its row", async () => {
    rig = makeRig();
    const s = await full(rig);
    expect((await restart(rig, s)).ok).toBe(true);
    expect(wanted(rig, "pad-6")).toBe(false);
    expect(rig.stopped).toContain("pad-6");
    expect(rig.svc.state().workers.find((w) => w.sessionId === "pad-6")!.gone).toBeUndefined();
    expect(wanted(rig, "pad-5")).toBe(true);
  });

  test("an agent mid-turn or in the user's control never gives way", async () => {
    rig = makeRig();
    const s = await full(rig);
    rig.deliverable = new Set([s.id]);
    const busy = await restart(rig, s);
    expect(!busy.ok && busy.error.code).toBe("WORKER_LIMIT");
    rig.deliverable = "all";
    await mutateOf(rig)((d) => {
      for (const w of d.workers) if (w.sessionId.startsWith("pad-")) w.inControl = { since: 1, via: "typed" };
    });
    const held = await restart(rig, s);
    expect(!held.ok && held.error.code).toBe("WORKER_LIMIT");
    expect(rig.stopped.filter((id) => id.startsWith("pad-"))).toEqual([]);
  });

  test("agents of unfinished tasks never give way", async () => {
    rig = makeRig();
    const s = await full(rig, { state: "working" });
    const r = await restart(rig, s);
    expect(!r.ok && r.error.code).toBe("WORKER_LIMIT");
  });
});

describe("a full task store and the to-do list", () => {
  async function fill(r: Rig, closed: boolean) {
    const id = await openLeadRow(r);
    await draftTask(r, id);
    await mutateOf(r)((d) => {
      for (let i = d.tasks.length; i < MAX_TASKS_STORED; i++) {
        d.tasks.push(task({ id: `old-${i}`, state: "done", finishedAt: 1, order: i, ...(closed && i < 50 ? { closedAt: 2 + i } : {}) }));
      }
    });
    const said = await r.svc.request({ kind: "say", text: "add a to-do: tidy the readme" } as never, LOCAL);
    const msg = String(said.messageId);
    return () =>
      r.call(id, "update_todos", {
        changes: [{ op: "add", title: "Tidy readme", short: "Readme", why: "asked", goals: [{ title: "Tidy it", quote: "tidy the readme", proof: { kind: "report" }, expects: "the commit" }] }],
        userMessageId: msg,
        quote: "add a to-do",
      });
  }

  test("an old closed task makes way for a new item", async () => {
    rig = makeRig();
    const add = await fill(rig, true);
    const out = await add();
    expect(out.ok).toBe(true);
    expect(rig.svc.state().tasks).toHaveLength(MAX_TASKS_STORED);
    const ids = rig.svc.state().tasks.map((t) => t.id);
    expect(rig.svc.state().tasks.some((t) => t.title === "Tidy readme")).toBe(true);
    expect(ids).not.toContain("old-1");
    expect(ids).toContain("old-2");
  });

  test("with nothing prunable the Lead is told what to ask for", async () => {
    rig = makeRig();
    const add = await fill(rig, false);
    const out = await add();
    expect(!out.ok && out.error.code).toBe("TODOS_FULL");
    expect(!out.ok && out.error.message).toContain("mark finished ones done");
  });
});
