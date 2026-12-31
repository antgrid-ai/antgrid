import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import { leadStorePath } from "../../src/lead/store";
import { goal, needsYou as needsYouRow, store as storeFixture, task as taskRow } from "./wire-fixtures";
import type { ComposedPush } from "../../src/push/compose";
import { LeadPushPlanner } from "../../src/lead/push";
import { buildLeadStateWire } from "../../src/lead/wire";
import type { LeadService } from "../../src/lead/service";
import { handOverPort, makeRig, restartedService, stopEverything, until, working, type Rig } from "./support";

let realRig: Rig | undefined;
const extras: LeadService[] = [];
afterEach(() => {
  for (const s of extras.splice(0)) s.dispose();
  realRig?.cleanup();
  realRig = undefined;
});

interface FakeWire {
  quiet: boolean;
  storeUnreadable?: boolean;
  lead: { sessionId: string } | null;
  tasks: Record<string, unknown>[];
  approvals: Record<string, unknown>[];
  needsYou: Record<string, unknown>[];
  todos: { items: Record<string, unknown>[] };
  at: number;
}

function rig(projectLabel = "antgrid") {
  const wire: FakeWire = { quiet: false, lead: { sessionId: "LEAD" }, tasks: [], approvals: [], needsYou: [], todos: { items: [] }, at: new Date(2030, 0, 1, 8, 0).getTime() };
  let listener: (() => void) | null = null;
  const sent: { c: ComposedPush; suffix: string }[] = [];
  let wireThrows = false;
  const api = {
    wire: () => {
      if (wireThrows) throw new Error("boom");
      return wire as never;
    },
    state: () => ({ tasks: wire.tasks, approvals: wire.approvals, needsYou: wire.needsYou, goals: [] }) as never,
    onChange: (fn: () => void) => {
      listener = fn;
      return () => { listener = null; };
    },
  };
  const planner = new LeadPushPlanner({ api, projectLabel: () => projectLabel, send: (c, suffix) => sent.push({ c, suffix }) });
  const fire = async () => {
    listener?.();
    await Promise.resolve();
    await Promise.resolve();
  };
  const task = (id: string, title: string, extra: Record<string, unknown> = {}) => {
    wire.tasks.push({ id, title, state: "working", ...extra });
  };
  const need = (id: string, kind: string, taskId: string | null, extra: Record<string, unknown> = {}) => {
    wire.needsYou.push({ id, kind, taskId, since: 1, ...extra });
  };
  const approval = (id: string, taskId: string) => {
    wire.approvals.push({ id, taskId, state: "open", createdAt: 1 });
  };
  return { wire, planner, sent, fire, task, need, approval, setThrows: (v: boolean) => { wireThrows = v; } };
}

describe("lead push planner", () => {
  test("two needs-you events produce two pushes", async () => {
    const r = rig();
    r.task("T1", "Rate limit on relay hello");
    r.task("T2", "Review PR #371");
    r.planner.seed();
    r.need("n1", "approval", "T1", { approvalId: "A1" });
    r.approval("A1", "T1");
    await r.fire();
    expect(r.sent).toHaveLength(1);
    expect(r.sent[0]!.c).toMatchObject({
      title: "Rate limit on relay hello needs you",
      body: "An agent wants to run a command. Tap to open.",
      leadEvent: "needs_you",
      kind: "lead",
      taskId: "T1",
      terminalId: "LEAD",
    });
    expect(r.sent[0]!.suffix).toBe("lead:T1");
    r.need("n2", "no_proof", "T2");
    await r.fire();
    expect(r.sent).toHaveLength(2);
    expect(r.sent[1]!.c.title).toBe("Review PR #371 needs you");
    expect(r.sent[1]!.c.body).toBe("No proof for this goal. Tap to open.");
    expect(r.sent[1]!.suffix).toBe("lead:T2");
  });

  test("quiet suppresses while a loopback lease is live", async () => {
    const r = rig();
    r.task("T1", "One");
    r.planner.seed();
    r.wire.quiet = true;
    r.need("n1", "no_proof", "T1");
    await r.fire();
    expect(r.sent).toHaveLength(0);
    r.wire.quiet = false;
    await r.fire();
    expect(r.sent).toHaveLength(0);
  });

  test("lease expiry ends quiet", async () => {
    const r = rig();
    r.task("A", "Alpha");
    r.task("B", "Beta");
    r.planner.seed();
    r.wire.quiet = true;
    r.need("n1", "no_proof", "A");
    await r.fire();
    expect(r.sent).toHaveLength(0);
    r.wire.quiet = false;
    r.need("n2", "no_proof", "B");
    await r.fire();
    expect(r.sent.map((s) => s.c.taskId)).toEqual(["B"]);
  });

  test("task started never pushes", async () => {
    const r = rig();
    r.task("T1", "One", { state: "queued", goals: [{ id: "g", state: "open" }] });
    r.planner.seed();
    r.wire.tasks[0]!.state = "working";
    await r.fire();
    (r.wire.tasks[0]!.goals as any[])[0].state = "done";
    r.wire.tasks[0]!.title = "One (replanned)";
    await r.fire();
    expect(r.sent).toHaveLength(0);
  });

  test("a report-only task's done push says Tap to read them.", async () => {
    const r = rig();
    r.task("T1", "Review PR #371", { reportOnly: true, doneSummary: "5 risks listed" });
    r.planner.seed();
    r.wire.tasks[0]!.state = "done";
    await r.fire();
    expect(r.sent[0]!.c.title).toBe("Review PR #371 is ready for review");
    expect(r.sent[0]!.c.body).toBe("5 risks listed. Tap to read them.");
    expect(r.sent[0]!.c.leadEvent).toBe("done");
  });

  test("an answered task's done push says the answer is ready", async () => {
    const r = rig();
    r.task("T1", "Slow reconnect", { noBranch: true, doneSummary: "The retry waits 30 seconds" });
    r.task("T2", "Flaky login", { noBranch: true });
    r.planner.seed();
    for (const t of r.wire.tasks) Object.assign(t, { state: "done", answeredAt: 5 });
    await r.fire();
    expect(r.sent.map((s) => [s.c.title, s.c.body, s.c.leadEvent])).toEqual([
      ["Slow reconnect: the answer is ready", "The retry waits 30 seconds. Tap to read it.", "done"],
      ["Flaky login: the answer is ready", "Tap to read it.", "done"],
    ]);
  });

  test("a task with a branch and a kept report is ready for review", async () => {
    const r = rig();
    r.task("T1", "Fix login", { doneSummary: "Login works" });
    r.planner.seed();
    Object.assign(r.wire.tasks[0]!, { state: "done", answeredAt: 5 });
    await r.fire();
    expect(r.sent.map((s) => [s.c.title, s.c.body])).toEqual([["Fix login is ready for review", "Login works. Tap to open."]]);
  });

  test("a follow-up that ends with nothing kept is not announced as an answer", async () => {
    const r = rig();
    r.task("T1", "Slow reconnect", { noBranch: true, answeredAt: 5, reopenedAt: 7 });
    r.task("T2", "Flaky login", { noBranch: true, answeredAt: 9, reopenedAt: 7 });
    r.planner.seed();
    for (const t of r.wire.tasks) t.state = "done";
    await r.fire();
    expect(r.sent.map((s) => [s.c.title, s.c.body, s.c.leadEvent])).toEqual([
      ["Slow reconnect is finished", "Tap to open.", "done"],
      ["Flaky login: the answer is ready", "Tap to read it.", "done"],
    ]);
  });

  test("a done task without a summary says Tap to open.", async () => {
    const r = rig();
    r.task("T1", "Ship it", { reportOnly: false, doneSummary: "   " });
    r.planner.seed();
    r.wire.tasks[0]!.state = "done";
    await r.fire();
    expect(r.sent[0]!.c.body).toBe("Tap to open.");
    await r.fire();
    expect(r.sent).toHaveLength(1);
  });

  test("a stopped-unexpectedly agent pushes on its own", async () => {
    const r = rig();
    r.task("T1", "Cache");
    r.planner.seed();
    r.need("n3", "worker_exited", "T1");
    await r.fire();
    expect(r.sent.map((s) => [s.c.leadEvent, s.c.title, s.c.body])).toEqual([
      ["worker_exited", "Cache stopped unexpectedly", "Its work is kept. Tap to open."],
    ]);
  });

  test("lead stopped names the project", async () => {
    const r = rig("antgrid");
    r.planner.seed();
    r.need("n1", "lead_stopped", null);
    await r.fire();
    expect(r.sent[0]!.c.title).toBe("The antgrid orchestrator stopped");
    expect(r.sent[0]!.c.body).toBe("Your tasks finish their current step, then wait. Tap to open.");
    expect(r.sent[0]!.c.taskId).toBeUndefined();
    expect(r.sent[0]!.suffix).toBe("lead:lead");
  });

  test("a cleanup hold pushes as needs you", async () => {
    const r = rig();
    r.task("T1", "T");
    r.planner.seed();
    r.need("n2", "cleanup_held", "T1");
    await r.fire();
    expect(r.sent.map((s) => [s.c.leadEvent, s.c.body])).toEqual([
      ["needs_you", "Couldn't clean up T. Tap to open."],
    ]);
  });

  test("a worker question pushes as needs you, and not while a local view is live", async () => {
    const r = rig();
    r.task("T1", "Dark mode");
    r.planner.seed();
    r.need("n1", "worker_question", "T1", { question: { prompt: "Which database?" } });
    await r.fire();
    expect(r.sent).toHaveLength(1);
    expect(r.sent[0]!.c).toMatchObject({ leadEvent: "needs_you", title: "Dark mode needs you" });
    expect(r.sent[0]!.c.body.endsWith(" Tap to open.")).toBe(true);
    r.wire.quiet = true;
    r.need("n2", "worker_question", "T1", { question: { prompt: "Again?" } });
    await r.fire();
    expect(r.sent).toHaveLength(1);
  });

  test("a held question never reaches the wire, and the hand-off pushes once with the plain prompt", async () => {
    const r = rig();
    r.task("T1", "Dark mode");
    r.planner.seed();
    await r.fire();
    expect(r.sent).toHaveLength(0);
    // A re-seed while the Lead still holds the question must not swallow the later hand-off.
    r.planner.seed();
    r.need("n1", "worker_question", "T1", {
      question: { prompt: "raw agent wording" },
      plain: { prompt: "Which database should it use?" },
    });
    await r.fire();
    await r.fire();
    expect(r.sent).toHaveLength(1);
    expect(r.sent[0]!.c).toMatchObject({ title: "Dark mode needs you", body: "Which database should it use? Tap to open." });
  });

  test("a question the Lead answered never pushes", async () => {
    const r = rig();
    r.task("T1", "Dark mode");
    r.planner.seed();
    r.wire.needsYou.push({ id: "n1", kind: "worker_question", taskId: "T1", since: 1, resolvedAt: 2, answeredBy: "lead" });
    await r.fire();
    expect(r.sent).toHaveLength(0);
  });

  test("a question from the lead pushes once and not again after a seed", async () => {
    const r = rig("antgrid");
    r.task("T1", "Dark mode");
    r.planner.seed();
    const ask = { questions: [{ id: "q1", text: "Ship dark mode first?", options: [] }, { id: "q2", text: "Other?", options: [] }] };
    r.need("n1", "lead_question", "T1", { ask });
    r.need("n2", "lead_question", null, { ask });
    await r.fire();
    expect(r.sent.map((s) => [s.c.leadEvent, s.c.title, s.c.body])).toEqual([
      ["needs_you", "Dark mode needs you", "Ship dark mode first? (+1 more). Tap to open."],
      ["needs_you", "The antgrid orchestrator needs you", "Ship dark mode first? (+1 more). Tap to open."],
    ]);
    r.planner.seed();
    await r.fire();
    expect(r.sent).toHaveLength(2);
  });

  test("an unavailable lead pushes once per card, worded by reason", async () => {
    const r = rig("antgrid");
    r.planner.seed();
    r.need("u1", "lead_unavailable", null, { detail: { reason: "usage_limit", tool: "claude-code", resetsAt: new Date(2030, 0, 1, 9, 5).getTime() } });
    r.need("u2", "lead_unavailable", null, { detail: { reason: "usage_limit", tool: "claude-code" } });
    r.need("u3", "lead_unavailable", null, { detail: { reason: "sign_in", tool: "Claude Code" } });
    r.need("u4", "lead_unavailable", null, { detail: { reason: "error", tool: "claude-code" } });
    await r.fire();
    expect(r.sent.map((s) => [s.c.leadEvent, s.c.title, s.c.body])).toEqual([
      ["lead_unavailable", "The antgrid orchestrator is unavailable", "Usage limit, resets 09:05. Your tasks wait. Tap to wake it."],
      ["lead_unavailable", "The antgrid orchestrator is unavailable", "Usage limit. Your tasks wait. Tap to wake it."],
      ["lead_unavailable", "The antgrid orchestrator can't sign in", "Sign in to Claude Code on this computer, then wake it."],
      ["lead_unavailable", "The antgrid orchestrator is unavailable", "It failed twice. Tap to see why."],
    ]);
    // The same card failing again is the same row.
    r.wire.needsYou[0]!.detail = { reason: "error", tool: "claude-code" };
    await r.fire();
    expect(r.sent).toHaveLength(4);
  });

  test("a task done says so, including one whose pull request goal is done", async () => {
    const r = rig();
    r.task("T1", "Dark mode");
    r.task("T2", "Fix login and open the pull request", { goals: [{ id: "g1", title: "Open it", ref: "G1", state: "done", proofKind: "pull_request", expects: "the link" }] });
    r.planner.seed();
    r.wire.tasks[0]!.state = "done";
    r.wire.tasks[1]!.state = "done";
    await r.fire();
    expect(r.sent.map((s) => s.c.title)).toEqual(["Dark mode is ready for review", "Fix login and open the pull request is ready for review"]);
    expect(r.sent[0]!.c).toMatchObject({ body: "Tap to open.", leadEvent: "done" });
  });

  test("a question about a to-do item names the item", async () => {
    const r = rig();
    r.wire.todos.items.push({ id: "item-1", title: "Export to CSV" });
    r.planner.seed();
    r.need("n1", "lead_question", "item-1", { ask: { questions: [{ id: "q1", text: "Which columns?", options: [] }] } });
    await r.fire();
    expect(r.sent[0]!.c.title).toBe("Export to CSV needs you");
  });

  test("a usage limit that resets on another day says which day", async () => {
    const r = rig();
    r.planner.seed();
    r.need("u1", "lead_unavailable", null, { detail: { reason: "usage_limit", tool: "claude-code", resetsAt: new Date(2030, 0, 3, 9, 5).getTime() } });
    await r.fire();
    expect(r.sent[0]!.c.body).toBe("Usage limit, resets 3 Jan 09:05. Your tasks wait. Tap to wake it.");
  });

  test("a failed agent pushes with its name", async () => {
    const r = rig();
    r.task("T1", "T");
    r.planner.seed();
    r.need("n1", "worker_failed", "T1", { detail: { agent: "Claude Code", reason: "sign_in" } });
    await r.fire();
    expect(r.sent[0]!.c.leadEvent).toBe("needs_you");
    expect(r.sent[0]!.c.body).toBe("Claude Code can't sign in. Tap to open.");
  });

  test("an approval and its mirror ring once", async () => {
    const r = rig();
    r.task("T1", "T");
    r.planner.seed();
    r.approval("A1", "T1");
    r.need("n1", "approval", "T1", { approvalId: "A1" });
    await r.fire();
    expect(r.sent).toHaveLength(1);
    r.wire.needsYou.length = 0;
    await r.fire();
    expect(r.sent).toHaveLength(1);
  });

  test("an approval with no mirror still rings", async () => {
    const r = rig();
    r.task("T1", "T");
    r.planner.seed();
    r.approval("A1", "T1");
    await r.fire();
    expect(r.sent).toHaveLength(1);
    expect(r.sent[0]!.c.body).toBe("An agent wants to run a command. Tap to open.");
  });

  test("seeding and a store reset never burst", async () => {
    const r = rig();
    r.task("T1", "T");
    r.need("n1", "no_proof", "T1");
    r.need("n2", "no_proof", "T1");
    r.need("n3", "no_proof", "T1");
    r.planner.seed();
    await r.fire();
    expect(r.sent).toHaveLength(0);
    r.wire.storeUnreadable = true;
    await r.fire();
    delete r.wire.storeUnreadable;
    for (const id of ["a", "b", "c", "d", "e"]) r.need(id, "no_proof", "T1");
    await r.fire();
    expect(r.sent).toHaveLength(0);
    r.need("z", "no_proof", "T1");
    await r.fire();
    expect(r.sent).toHaveLength(1);
  });

  test("nothing pushes before seed", async () => {
    const r = rig();
    r.task("T1", "T");
    r.need("n1", "no_proof", "T1");
    await r.fire();
    expect(r.sent).toHaveLength(0);
  });

  test("a throwing wire is logged, not thrown", async () => {
    const r = rig();
    r.planner.seed();
    r.setThrows(true);
    await r.fire();
    expect(r.sent).toHaveLength(0);
  });

  test("a seed that throws is logged, retried on the next change and never bursts", async () => {
    const r = rig();
    r.task("T1", "T");
    r.need("n1", "no_proof", "T1");
    r.setThrows(true);
    expect(() => r.planner.seed()).not.toThrow();
    await r.fire();
    expect(r.sent).toHaveLength(0);
    r.setThrows(false);
    await r.fire();
    expect(r.sent).toHaveLength(0);
    r.need("n2", "no_proof", "T1");
    await r.fire();
    expect(r.sent).toHaveLength(1);
  });

  test("a disposed planner sends nothing", async () => {
    const r = rig();
    r.task("T1", "T");
    r.planner.seed();
    r.planner.dispose();
    r.need("n1", "no_proof", "T1");
    await r.fire();
    expect(r.sent).toHaveLength(0);
  });
});

describe("lead push planner over the real wire", () => {
  test("a question the Lead holds rings only when it is handed to the user, even across a re-seed", async () => {
    const plain = {
      prompt: "Which database should it use?",
      options: [{ label: "Postgres", answer: { optionIds: ["a"] } }, { label: "SQLite", answer: { optionIds: ["b"] } }],
      recommended: 0,
    };
    const held = needsYouRow({
      id: "n1", kind: "worker_question", taskId: "t1", waitsOn: "lead", since: 5, plain,
      question: { questionId: "q", kind: "text", prompt: "raw agent wording" },
    });
    let state = storeFixture({ projectId: "p", tasks: [taskRow({ id: "t1", title: "Dark mode" })], needsYou: [held] });
    let listener: (() => void) | undefined;
    const api = {
      wire: () => buildLeadStateWire({ doneCount: 0, state, projectId: "p", now: 10, storeUnreadable: false, storeWriteFailing: false, quiet: false, running: () => true }),
      state: () => state,
      onChange: (fn: () => void) => { listener = fn; return () => {}; },
    };
    const sent: ComposedPush[] = [];
    const planner = new LeadPushPlanner({ api: api as never, projectLabel: () => "p", send: (c) => sent.push(c) });
    const fire = async () => { listener?.(); await Promise.resolve(); await Promise.resolve(); };

    planner.seed();
    await fire();
    planner.seed();
    await fire();
    expect(sent).toHaveLength(0);

    state = { ...state, needsYou: [{ ...held, waitsOn: "user", handedReason: "lead_passed" }] };
    await fire();
    await fire();
    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({ title: "Dark mode needs you", body: "Which database should it use? Tap to open.", taskId: "t1" });

    // A second question the Lead answers while it holds it never reaches the owner.
    const second = { ...held, id: "n2", since: 30 };
    state = { ...state, needsYou: [...state.needsYou, second] };
    await fire();
    state = { ...state, needsYou: [state.needsYou[0]!, { ...second, resolvedAt: 40, answeredBy: "lead" as const }] };
    await fire();
    expect(sent).toHaveLength(1);
    planner.dispose();
  });
});

describe("lead push planner over a real service", () => {
  test("an exit after beginShutdown never pushes", async () => {
    realRig = makeRig();
    const { workerId } = await working(realRig);
    const sent: ComposedPush[] = [];
    const planner = new LeadPushPlanner({ api: realRig.svc, projectLabel: () => "p", send: (c) => sent.push(c) });
    planner.seed();
    planner.dispose();
    realRig.svc.beginShutdown();
    realRig.svc.onWorkerExited(workerId, { exitCode: 1 });
    const leadId = realRig.svc.state().lead!.sessionId;
    realRig.svc.onLeadExited({ exitCode: 1 });
    expect(leadId).toBeTruthy();
    await new Promise((r) => setTimeout(r, 50));
    expect(sent).toHaveLength(0);
    expect(realRig.svc.wire().needsYou.filter((n) => n.resolvedAt === undefined)).toHaveLength(0);
  });

  test("a needs-you raised during the recovery pass is pushed", async () => {
    realRig = makeRig();
    const { workerId } = await working(realRig);
    const rig2 = realRig;
    stopEverything(rig2);
    const sent: ComposedPush[] = [];
    let planner: LeadPushPlanner | undefined;
    const a = restartedService(rig2, {
      onStoreLoaded: () => planner?.seed(),
      sessions: {
        get: (i) => rig2.rows.get(i), list: () => [...rig2.rows.values()], create: () => { throw new Error("no"); }, forkLead: () => { throw new Error("no"); },
        start: (i) => { if (i === workerId) throw new Error("will not start"); rig2.rows.get(i)!.running = true; },
        stop: () => {}, archive: () => {}, delete: () => true,
        isRunning: (i) => rig2.rows.get(i)?.running === true, isLiveRun: () => false,
        ...handOverPort(rig2, []),
      },
    }, extras);
    planner = new LeadPushPlanner({ api: a.svc, projectLabel: () => "p", send: (c) => sent.push(c) });
    await a.svc.start();
    await new Promise((r) => setTimeout(r, 50));
    expect(sent).toHaveLength(1);
    expect(sent[0]!.title).toEndWith(" stopped unexpectedly");
    expect(sent[0]!.taskId).toBe(a.svc.state().tasks[0]!.id);
    planner.dispose();
  });
});

describe("lead push planner and the service's start-up", () => {
  test("a seed that throws does not stop the service starting", async () => {
    realRig = makeRig();
    let planner: LeadPushPlanner | undefined;
    const a = restartedService(realRig, { onStoreLoaded: () => planner?.seed() }, extras);
    const api = {
      onChange: a.svc.onChange.bind(a.svc),
      state: () => a.svc.state(),
      wire: () => { throw new Error("boom"); },
    };
    planner = new LeadPushPlanner({ api: api as never, projectLabel: () => "p", send: () => {} });
    await a.svc.start();
    expect(a.errors).toEqual([]);
    planner.dispose();
  });

  test("a store that loads after a transient read failure does not ring what was already waiting", async () => {
    realRig = makeRig();
    const path = leadStorePath(realRig.abDir, "p");
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, JSON.stringify(storeFixture({
      projectId: "p",
      tasks: [taskRow({ id: "t1", state: "done", goals: [goal()] })],
      needsYou: [needsYouRow({ id: "n1", kind: "no_proof", taskId: "t1" })],
    })));
    let locked = true;
    const sent: ComposedPush[] = [];
    let planner: LeadPushPlanner | undefined;
    const a = restartedService(realRig, {
      onStoreLoaded: () => planner?.seed(),
      storeIo: {
        sleepMs: () => {},
        readFile: (p: string) => {
          if (locked) throw Object.assign(new Error("busy"), { code: "EBUSY" });
          return readFileSync(p, "utf8");
        },
      },
    }, extras);
    planner = new LeadPushPlanner({ api: a.svc, projectLabel: () => "p", send: (c) => sent.push(c) });
    await a.svc.start();
    locked = false;
    await (a.svc as unknown as { retryTransientLoad(): Promise<void> }).retryTransientLoad();
    await new Promise((r) => setTimeout(r, 50));
    expect(a.svc.state().tasks).toHaveLength(1);
    expect(sent).toEqual([]);
    planner.dispose();
  });
});
