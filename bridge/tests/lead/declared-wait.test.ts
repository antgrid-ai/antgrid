import { afterEach, describe, expect, test } from "bun:test";
import { assignSlots } from "../../src/lead/commands/tasks";
import type { LeadTask } from "../../src/lead/contracts";
import type { LeadCtx } from "../../src/lead/service";
import { buildLeadStateWire } from "../../src/lead/wire";
import { LOCAL, draftTask, makeRig, openLeadRow, restartedService, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = (r: Rig) => (r.svc as unknown as { ctx: LeadCtx }).ctx;
const task = (id: string): LeadTask => rig.svc.state().tasks.find((t) => t.id === id)!;
const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error!.code);
const lines = (needle: string) => rig.injected.filter((l) => l.text.includes(needle));

/** A rig with `limit` slots and n tasks staged in the given states, in order. */
async function setup(limit: number, states: LeadTask["state"][]) {
  rig = makeRig();
  const lead = await openLeadRow(rig);
  const ids: string[] = [];
  for (let i = 0; i < states.length; i++) ids.push((await draftTask(rig, lead, i + 1)).taskId);
  await ctxOf(rig).mutate((d) => {
    d.lead!.concurrency = limit;
    states.forEach((s, i) => {
      const t = d.tasks.find((x) => x.id === ids[i])!;
      t.state = s;
      if (s === "working") t.startedAt = Date.now();
    });
  });
  const pause = (id: string, on: string, extra: object = {}) =>
    rig.call(lead, "change_task", { taskId: id, op: "pause", waitingOnTaskId: on, ...extra });
  const finish = async (id: string) => {
    await ctxOf(rig).mutate((d) => {
      const t = d.tasks.find((x) => x.id === id)!;
      t.state = "done";
      t.finishedAt = Date.now();
    });
    await assignSlots(ctxOf(rig));
  };
  return { lead, ids, pause, finish };
}

describe("a declared wait frees the slot and comes back through the queue", () => {
  test("limit 1: the waiter's pause lets the queued task it waits for start", async () => {
    const { ids, pause } = await setup(1, ["working", "queued"]);
    const r = await pause(ids[0]!, ids[1]!, { waitingOn: "needs Bug 2" });
    expect(r.ok).toBe(true);
    expect(r.ok && r.result).toMatchObject({ waitsFor: "Fix bug 2", waitsForState: "queued" });
    expect(task(ids[0]!)).toMatchObject({ state: "paused", waitingOn: "needs Bug 2" });
    expect(task(ids[1]!).state).toBe("working");
  });

  test("limit 3: the hold-and-wait deadlock clears, and each waiter is told when it is queued again", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    await ctxOf(rig).mutate((d) => {
      d.lead!.concurrency = 3;
    });
    const ids: string[] = [];
    for (let n = 1; n <= 4; n++) {
      const id = (await draftTask(rig, lead, n)).taskId;
      ids.push(id);
      await rig.svc.request({ kind: "start_task", taskId: id } as never, LOCAL);
    }
    const pause = (id: string, on: string) => rig.call(lead, "change_task", { taskId: id, op: "pause", waitingOnTaskId: on });
    const finish = async (id: string) => {
      await ctxOf(rig).mutate((d) => {
        const t = d.tasks.find((x) => x.id === id)!;
        t.state = "done";
        t.finishedAt = Date.now();
      });
      await assignSlots(ctxOf(rig));
    };
    // Without a declaration the three waiters keep every slot and the queued task cannot start.
    await assignSlots(ctxOf(rig));
    expect(ids.slice(0, 3).map((i) => task(i).state)).toEqual(["working", "working", "working"]);
    expect(task(ids[3]!).state).toBe("queued");
    await pause(ids[0]!, ids[3]!);
    expect(task(ids[3]!).state).toBe("working");
    await pause(ids[1]!, ids[3]!);
    await pause(ids[2]!, ids[3]!);
    await finish(ids[3]!);
    for (const i of [0, 1, 2]) expect(task(ids[i]!)).toMatchObject({ state: "working" });
    expect(task(ids[0]!).waitingOnTaskId).toBeUndefined();
    expect(lines("which is done. It is queued again")).toHaveLength(3);
  });

  test("the user's limit still holds when more waiters come back than there are slots", async () => {
    const { ids, pause, finish } = await setup(2, ["working", "working", "queued", "queued"]);
    await pause(ids[0]!, ids[2]!);
    await pause(ids[1]!, ids[2]!);
    // The awaited task and the unrelated queued one now hold the two slots.
    expect(task(ids[2]!).state).toBe("working");
    expect(task(ids[3]!).state).toBe("working");
    await finish(ids[2]!);
    const states = [0, 1, 3].map((i) => task(ids[i]!).state);
    expect(states.filter((s) => s === "working")).toHaveLength(2);
    expect(states.filter((s) => s === "queued")).toHaveLength(1);
    const queued = [0, 1, 3].map((i) => task(ids[i]!)).find((t) => t.state === "queued")!;
    expect(queued.now?.text).toBe("Queued · No free slot (2 of 2 in use), starts when one frees up");
  });

  test("a requeued task keeps its first start time and says it started again", async () => {
    const { ids, pause, finish } = await setup(1, ["working", "queued"]);
    const first = task(ids[0]!).startedAt;
    await pause(ids[0]!, ids[1]!);
    await finish(ids[1]!);
    expect(task(ids[0]!).startedAt).toBe(first);
    const started = task(ids[0]!).history.filter((h) => h.kind === "task_started");
    expect(started.map((h) => h.text)).toEqual(["Task started again from the queue."]);
  });

  test("a waiter that was busy when its wait ended comes back on the next write, with no other event", async () => {
    const { ids, pause } = await setup(2, ["working", "working"]);
    await pause(ids[0]!, ids[1]!);
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((x) => x.id === ids[0]!)!.busy = { op: "restart_worker", attemptId: "a1", since: Date.now() };
      const on = d.tasks.find((x) => x.id === ids[1]!)!;
      on.state = "done";
      on.finishedAt = Date.now();
    });
    expect(task(ids[0]!).state).toBe("paused");
    await ctxOf(rig).mutate((d) => {
      delete d.tasks.find((x) => x.id === ids[0]!)!.busy;
    });
    await until(() => task(ids[0]!).state === "working", "the waiter to come back");
    expect(lines("which is done. It is queued again")).toHaveLength(1);
  });

  test("a requeued task that has an agent keeps it: no second row, no repeated lines", async () => {
    const { ids, pause, finish, lead } = await setup(1, ["working", "queued"]);
    await rig.call(lead, "start_worker", { taskId: ids[0]!, tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
    expect(rig.svc.state().workers).toHaveLength(1);
    await pause(ids[0]!, ids[1]!);
    await finish(ids[1]!);
    expect(task(ids[0]!).state).toBe("working");
    expect(rig.svc.state().workers.filter((w) => w.taskId === ids[0]!)).toHaveLength(1);
    expect(lines("Its agent and its folder were kept")).toHaveLength(1);
    const startedLine = lines(`Task "Fix bug 1" started`);
    expect(startedLine).toHaveLength(1);
    expect(startedLine[0]!.text).toContain("Its agent is still in its copy");
    expect(startedLine[0]!.text).not.toContain("You may start agents");
    expect(task(ids[0]!).history.some((h) => h.kind === "task_resumed" && h.text.startsWith("Queued again"))).toBe(true);
    const before = rig.injected.length;
    await assignSlots(ctxOf(rig));
    await assignSlots(ctxOf(rig));
    expect(rig.injected.length).toBe(before);
  });
});

describe("a wait that cannot end is reported once and leaves the task paused", () => {
  test("a cancelled awaited task leaves the waiter paused, keeps its words and says so once", async () => {
    const { ids, pause } = await setup(2, ["working", "working"]);
    await pause(ids[0]!, ids[1]!, { waitingOn: "needs Bug 2" });
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((x) => x.id === ids[1]!)!.state = "cancelled";
    });
    for (let i = 0; i < 3; i++) await assignSlots(ctxOf(rig));
    expect(task(ids[0]!)).toMatchObject({ state: "paused", waitingOn: "needs Bug 2" });
    expect(task(ids[0]!).waitingOnTaskId).toBeUndefined();
    expect(lines("which was cancelled. It stays paused")).toHaveLength(1);
    expect(task(ids[0]!).history.some((h) => h.kind === "task_resumed")).toBe(false);
  });

  test("an awaited task that no longer exists is reported as removed", async () => {
    const { ids, pause } = await setup(2, ["working", "working"]);
    await pause(ids[0]!, ids[1]!);
    await ctxOf(rig).mutate((d) => {
      d.tasks = d.tasks.filter((x) => x.id !== ids[1]!);
    });
    await assignSlots(ctxOf(rig));
    await assignSlots(ctxOf(rig));
    expect(task(ids[0]!).state).toBe("paused");
    expect(lines("which was removed. It stays paused")).toHaveLength(1);
  });

  test("a done awaited task with the Lead paused does not requeue until the Lead resumes, even when closed", async () => {
    const { ids, pause, finish } = await setup(2, ["working", "working"]);
    await pause(ids[0]!, ids[1]!);
    await rig.svc.request({ kind: "pause_lead" } as never, LOCAL);
    await finish(ids[1]!);
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((x) => x.id === ids[1]!)!.closedAt = Date.now();
    });
    await assignSlots(ctxOf(rig));
    expect(task(ids[0]!)).toMatchObject({ state: "paused", waitingOnTaskId: ids[1]! });
    expect(lines("stays paused")).toHaveLength(0);
    await rig.svc.request({ kind: "resume_lead" } as never, LOCAL);
    await until(() => task(ids[0]!).state === "working", "the waiter to come back");
  });
});

describe("what a declared wait refuses", () => {
  test("itself, an unknown task and a loop", async () => {
    const { ids, pause, lead } = await setup(3, ["working", "working", "done", "draft", "cancelled"]);
    expect(code(await pause(ids[0]!, ids[0]!))).toBe("BAD_DEPENDENCY");
    expect(code(await pause(ids[0]!, "nope"))).toBe("BAD_DEPENDENCY");
    expect(task(ids[0]!).state).toBe("working");
    expect((await pause(ids[0]!, ids[1]!)).ok).toBe(true);
    // Task 2 is working, so it can still be paused, but not on a task that waits for it.
    expect(code(await pause(ids[1]!, ids[0]!))).toBe("BAD_DEPENDENCY");
    expect(task(ids[1]!).state).toBe("working");
    // A dependency chain counts as waiting too.
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((x) => x.id === ids[3]!)!.state = "working";
      d.tasks.find((x) => x.id === ids[1]!)!.afterTaskIds = [ids[3]!];
    });
    expect(code(await pause(ids[3]!, ids[1]!))).toBe("BAD_DEPENDENCY");
    // The id field belongs to pause alone.
    const bad = await rig.call(lead, "change_task", { taskId: ids[1]!, op: "resume", waitingOnTaskId: ids[0]! } as never);
    expect(code(bad)).toBe("INVALID_ARGUMENT");
  });

  test("a wait on a task that is already done is accepted and the waiter goes back through the queue", async () => {
    const { ids, pause } = await setup(1, ["working", "done"]);
    const r = await pause(ids[0]!, ids[1]!);
    expect(r.ok).toBe(true);
    expect(r.ok && r.result).toMatchObject({ waitsFor: "Fix bug 2", waitsForState: "done", taskState: "working" });
    expect(r.ok && String((r.result as { note: string }).note)).toContain("already done");
    expect(r.ok && String((r.result as { note: string }).note)).toContain("This task is now working");
    expect(task(ids[0]!).waitingOnTaskId).toBeUndefined();
    expect(task(ids[0]!).history.some((h) => h.kind === "task_resumed" && h.text.startsWith("Queued again"))).toBe(true);
  });

  test("a done wait still goes through the user's limit", async () => {
    const { ids, pause } = await setup(1, ["working", "done", "working"]);
    const r = await pause(ids[0]!, ids[1]!);
    expect(r.ok).toBe(true);
    expect(task(ids[0]!).state).toBe("queued");
    expect(r.ok && (r.result as { taskState: string }).taskState).toBe("queued");
  });

  test("a wait on a draft is accepted and says it has not started", async () => {
    const { ids, pause, finish } = await setup(2, ["working", "draft"]);
    const r = await pause(ids[0]!, ids[1]!);
    expect(r.ok).toBe(true);
    expect(r.ok && r.result).toMatchObject({ waitsFor: "Fix bug 2", waitsForState: "draft" });
    expect(r.ok && String((r.result as { note: string }).note)).toContain("has not started yet");
    expect(task(ids[0]!)).toMatchObject({ state: "paused", waitingOnTaskId: ids[1]! });
    // The wait ends only once the draft is started and done.
    await assignSlots(ctxOf(rig));
    expect(task(ids[0]!).state).toBe("paused");
    await finish(ids[1]!);
    expect(task(ids[0]!).state).toBe("working");
  });

  test("a wait on a cancelled task is accepted, stays paused and tells the Lead once", async () => {
    const { ids, pause } = await setup(2, ["working", "cancelled"]);
    const r = await pause(ids[0]!, ids[1]!, { waitingOn: "needs Bug 2" });
    expect(r.ok).toBe(true);
    expect(r.ok && String((r.result as { note: string }).note)).toContain("cannot end");
    expect(task(ids[0]!)).toMatchObject({ state: "paused", waitingOn: "needs Bug 2" });
    expect(task(ids[0]!).waitingOnTaskId).toBeUndefined();
    expect(lines("which was cancelled. It stays paused")).toHaveLength(1);
  });

  test("a wait on a draft cannot close a loop either", async () => {
    const { ids, pause } = await setup(3, ["working", "working", "draft"]);
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((x) => x.id === ids[2]!)!.afterTaskIds = [ids[0]!];
    });
    expect(code(await pause(ids[0]!, ids[2]!))).toBe("BAD_DEPENDENCY");
    expect(task(ids[0]!).state).toBe("working");
  });

  test("add_dep cannot close a loop through a declared wait", async () => {
    const { ids, pause, lead } = await setup(3, ["working", "working"]);
    await pause(ids[0]!, ids[1]!);
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((x) => x.id === ids[1]!)!.state = "draft";
    });
    // The draft would wait on the paused task that waits on it.
    const r = await rig.call(lead, "update_todos", {
      changes: [{ op: "add_dep", taskId: ids[1]!, afterTaskId: ids[0]!, why: "x" }],
    } as never);
    expect(r.ok).toBe(false);
    expect(task(ids[1]!).afterTaskIds).not.toContain(ids[0]!);
  });
});

describe("a declared wait does not outlive what ends it", () => {
  test("a resume clears it, and the Lead's resume goes through the queue", async () => {
    const { ids, pause, lead } = await setup(1, ["working", "queued"]);
    await pause(ids[0]!, ids[1]!);
    expect(task(ids[1]!).state).toBe("working");
    const r = await rig.call(lead, "change_task", { taskId: ids[0]!, op: "resume" });
    expect(r.ok).toBe(true);
    expect(task(ids[0]!).waitingOnTaskId).toBeUndefined();
    // The only slot is held by the awaited task, so a resume does not take a second one.
    expect(task(ids[0]!).state).toBe("queued");
  });

  test("the user's own resume clears both fields and takes the task straight back", async () => {
    const { ids, pause } = await setup(2, ["working", "working"]);
    await pause(ids[0]!, ids[1]!, { waitingOn: "x" });
    await rig.svc.request({ kind: "resume_task", taskId: ids[0]! } as never, LOCAL);
    expect(task(ids[0]!)).toMatchObject({ state: "working" });
    expect(task(ids[0]!).waitingOn).toBeUndefined();
    expect(task(ids[0]!).waitingOnTaskId).toBeUndefined();
  });

  test("stop all drops the declaration, so finishing the awaited task brings nothing back", async () => {
    const { ids, pause, finish } = await setup(2, ["working", "working"]);
    await pause(ids[0]!, ids[1]!);
    await rig.svc.request({ kind: "stop_all" } as never, LOCAL);
    expect(task(ids[0]!).waitingOnTaskId).toBeUndefined();
    await rig.svc.request({ kind: "resume_lead" } as never, LOCAL);
    await finish(ids[1]!);
    expect(task(ids[0]!).state).toBe("paused");
  });

  test("closing the orchestrator drops it, so reopening later brings nothing back", async () => {
    const { ids, pause, finish } = await setup(2, ["working", "working"]);
    await pause(ids[0]!, ids[1]!);
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    expect(rig.svc.state().lead?.status).toBe("closed");
    expect(task(ids[0]!).waitingOnTaskId).toBeUndefined();
    await finish(ids[1]!);
    expect(task(ids[0]!).state).toBe("paused");
  });

  test("a user pause carries no declaration, and the wire shows only the declared one", async () => {
    const { ids, pause } = await setup(2, ["working", "working"]);
    await rig.svc.request({ kind: "pause_task", taskId: ids[0]!, waitingOn: "lunch" } as never, LOCAL);
    expect(task(ids[0]!).waitingOnTaskId).toBeUndefined();
    await pause(ids[1]!, ids[0]!);
    const wire = buildLeadStateWire({
    doneCount: 0,
      state: ctxOf(rig).read(), projectId: "p", now: Date.now(), storeUnreadable: false, storeWriteFailing: false, quiet: false, running: () => false,
    });
    expect(ctxOf(rig).read().tasks.find((x) => x.id === ids[1]!)!.waitingOnTaskId).toBe(ids[0]!);
    expect(wire.tasks.find((x) => x.id === ids[0]!)!.waitingOnTaskId).toBeUndefined();
    expect(wire.tasks.find((x) => x.id === ids[1]!)!.waitingOnTaskId).toBe(ids[0]!);
  });

  test("a cancelled waiter loses the declaration", async () => {
    const { ids, pause } = await setup(2, ["working", "working"]);
    await pause(ids[0]!, ids[1]!);
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((x) => x.id === ids[0]!)!.state = "cancelled";
    });
    expect(ctxOf(rig).read().tasks.find((x) => x.id === ids[0]!)!.waitingOnTaskId).toBeUndefined();
  });
});

describe("a declared wait survives a restart", () => {
  test("it persists, and a wait that ended during downtime requeues at boot", async () => {
    const { ids, pause } = await setup(2, ["working", "working"]);
    await pause(ids[0]!, ids[1]!);
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((x) => x.id === ids[1]!)!.state = "done";
    });
    const again = restartedService(rig);
    try {
      await again.svc.start();
      const t = again.svc.state().tasks.find((x) => x.id === ids[0]!)!;
      expect(t.state).toBe("working");
      expect(t.waitingOnTaskId).toBeUndefined();
    } finally {
      again.svc.dispose();
    }
  });
});
