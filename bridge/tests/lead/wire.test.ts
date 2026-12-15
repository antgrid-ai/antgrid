import { describe, expect, test } from "bun:test";
import { AbMessageSchema } from "../../src/protocol";
import { LeadStateWireSchema, LeadStoreStateSchema, LeadTaskDetailSchema, isReportOnly, LeadRefusal, USER_MESSAGE_PREVIEW_MAX, type LeadStoreState, type LeadTask } from "../../src/lead/contracts";
import { buildLeadStateWire, buildLeadTaskDetail, firstWords } from "../../src/lead/wire";
import { draftDigest } from "../../src/lead/draft-digest";
import { approval, evidence, goal, message, needsYou, store, task } from "./wire-fixtures";

const H = 3_600_000;
const draft = (over: Record<string, unknown> = {}) => task({ state: "draft", ...over });
const meta = (over: Record<string, unknown> = {}) => ({ source: "user", handPlaced: false, changes: [], ...over });
const confirmed = { at: 1, by: "card", okMessageId: "ok1" };
const decision = (over: Record<string, unknown> = {}) => ({
  id: `d${Math.random().toString(36).slice(2)}`, text: "Use Postgres", quote: "use postgres", sourceMessageId: "m1", scope: "task",
  taskId: null, scopeBy: "lead", state: "live", at: 1, ...over,
});
const frame = (w: unknown) => AbMessageSchema.safeParse({ type: "lead:state", id: crypto.randomUUID(), timestamp: 1, ...(w as object) });
const heldRow = (taskId: string, over: Record<string, unknown> = {}) => needsYou({
  taskId, kind: "worker_question", waitsOn: "lead", since: 4, workerId: "w1",
  question: { questionId: "q", kind: "text", prompt: "Which database?" }, ...over,
});

function wire(state: LeadStoreState, over: Partial<Parameters<typeof buildLeadStateWire>[0]> = {}) {
  return buildLeadStateWire({
    state, projectId: "p1", now: 5_000, storeUnreadable: false, storeWriteFailing: false, quiet: false,
    running: () => false, ...over,
  });
}

describe("buildLeadStateWire", () => {
  test("a started task is a summary without quotes, citations or safeguard bodies", () => {
    const m = message({ id: "m1", text: "make the dark mode toggle work in settings please and also" });
    const t = task({
      id: "t1", firstMessageId: "m1",
      goals: [goal({ id: "g1", quote: "QUOTE-BODY", citation: "CITATION-BODY", state: "done", doneAt: 4 })],
      safeguards: [
        { id: "s1", at: 1, kind: "soft_warning", routine: false, command: "SAFEGUARD-CMD", description: "SAFEGUARD-DESC" },
        { id: "s2", at: 1, kind: "snapshot", routine: true, command: "x", description: "y" },
      ],
      allowedCommands: [{ command: "ALLOWED-CMD", sourceMessageId: "m1", at: 1 }],
      history: [{ id: "h1", at: 1, kind: "task_created", text: "HISTORY-TEXT" }],
    });
    const w = wire(store({ tasks: [t], userMessages: [m] }));
    const text = JSON.stringify(w);
    for (const secret of ["QUOTE-BODY", "CITATION-BODY", "SAFEGUARD-CMD", "SAFEGUARD-DESC", "ALLOWED-CMD", "HISTORY-TEXT"]) {
      expect(text).not.toContain(secret);
    }
    const tw = w.tasks[0] as any;
    expect(tw.goals).toEqual([{ id: "g1", title: "A goal", ref: "g1", state: "done", proofKind: "commands", fresh: true }]);
    expect(tw).toMatchObject({ n: 1, m: 1, safeguardCount: 2, routineCount: 1, reportOnly: false, busy: false, asked: 1 });
    expect(tw.firstWords).toBe("make the dark mode toggle work in settings");
  });

  test("a task carries firstMessageId, and finishedAt once done or cancelled", () => {
    const open = task({ id: "t1", firstMessageId: "m1" });
    const done = task({ id: "t2", firstMessageId: "m2", state: "done", finishedAt: 4_000 });
    const w = wire(store({ tasks: [open, done] })).tasks as any[];
    expect(w[0].firstMessageId).toBe("m1");
    expect("finishedAt" in w[0]).toBe(false);
    expect(w[1]).toMatchObject({ firstMessageId: "m2", finishedAt: 4_000, state: "done" });
  });

  test("a draft carries full detail", () => {
    const t = task({
      id: "t1", state: "draft",
      goals: [goal({ id: "g1", quote: "QUOTE-BODY" })],
      allowedCommands: [{ command: "bun test", sourceMessageId: "m1", at: 1 }],
      history: [{ id: "h1", at: 1, kind: "task_created", text: "HISTORY-TEXT" }],
    });
    const d = wire(store({ tasks: [t], userMessages: [message({ id: "m1", text: "first message here" })] })).tasks[0] as any;
    expect(d.state).toBe("draft");
    expect(d.goals[0]).toMatchObject({ quote: "QUOTE-BODY", sourceMessageId: "m1", dependsOn: [], proof: { kind: "commands" } });
    expect(d.allowedCommands[0].command).toBe("bun test");
    expect(d.firstWords).toBe("first message here");
    expect(d.needsYouIds).toEqual([]);
    expect("history" in d).toBe(false);
    expect("stall" in d).toBe(false);
    expect("integration" in d).toBe(false);
  });

  test("closed tasks are omitted", () => {
    const keep = task({ id: "t1" });
    const closed = task({ id: "t2", state: "done", finishedAt: 2, closedAt: 3 });
    const w = wire(store({ tasks: [keep, closed], workers: [] }));
    expect(w.tasks.map((t) => t.id)).toEqual(["t1"]);
  });

  test("approvals carry no permission or lineText", () => {
    const open = approval({
      id: "a1", taskId: "t1",
      permission: { permissionId: "PERM-ID", allowOnceOptionId: "o", rejectOptionId: "r" },
    });
    const hard = approval({ id: "a2", taskId: "t1", kind: "hard_line", command: "short", lineText: "x".repeat(800), hard: true });
    const answered = approval({ id: "a3", taskId: "t1", state: "denied" });
    const w = wire(store({ tasks: [task({ id: "t1" })], approvals: [open, hard, answered] }));
    expect(w.approvals.map((a) => a.id).sort()).toEqual(["a1", "a2"]);
    const text = JSON.stringify(w);
    expect(text).not.toContain("PERM-ID");
    expect(text).not.toContain("lineText");
    expect(w.approvals.find((a) => a.id === "a2")!.command).toBe("x".repeat(500));
  });

  test("history never appears on the wire", () => {
    const t = task({ id: "t1", history: [{ id: "h1", at: 1, kind: "stall", text: "HISTORY-TEXT" }] });
    const text = JSON.stringify(wire(store({ tasks: [t] })));
    expect(text).not.toContain("HISTORY-TEXT");
    expect(text).not.toContain("history");
  });

  test("an unreadable store sends storeUnreadable and nothing else", () => {
    const w = wire(store({ tasks: [task()], userMessages: [message()] }), { storeUnreadable: true, quiet: true });
    expect(w).toEqual({
      projectId: "p1", at: 5_000, storeUnreadable: true, lead: null, tasks: [], approvals: [], needsYou: [],
      workers: [], userMessages: [], quiet: true, leadAnswers: [], decisions: [], landings: [],
      backlog: { keepGoing: false, items: [], plans: [], leftOut: [], changeSets: [], dropped: [], droppedCount: 0 },
    });
  });

  test("the output parses with LeadStateMessage", () => {
    const t = task({ id: "t1", goals: [goal({ id: "g1" })], firstMessageId: "m1" });
    const draft = task({ id: "t2", state: "draft", order: 1 });
    const w = wire(
      store({
        tasks: [t, draft],
        userMessages: [message({ id: "m1", taskId: "t1", binding: "lead" })],
        approvals: [approval({ taskId: "t1" })],
        needsYou: [needsYou({ taskId: "t1" })],
        workers: [{
          sessionId: "w1", taskId: "t1", goalIds: ["g1"], tool: "claude-code", name: "w", branch: "b",
          checkoutKind: "managed-worktree", startedAt: 1, wantRunning: true,
          profile: { allowedCommands: [], routineGitBase: "d", checkoutPath: "/c", gitRoots: { common: "/g", worktreeId: "w", branchFamily: "f" } },
        }],
      }),
      { storeWriteFailing: true },
    );
    expect(LeadStateWireSchema.safeParse(w).success).toBe(true);
    const frame = AbMessageSchema.safeParse({ type: "lead:state", id: crypto.randomUUID(), timestamp: 1, ...w });
    expect(frame.success).toBe(true);
    expect(AbMessageSchema.safeParse({ type: "lead:state", id: crypto.randomUUID(), timestamp: 1, ...wire(store(), { storeUnreadable: true }) }).success).toBe(true);
  });

  test("a working task reads needs_you, then in_control, from its items and workers", () => {
    const base = {
      sessionId: "w1", taskId: "t1", goalIds: [], tool: "claude-code", name: "w", branch: "b", checkoutKind: "managed-worktree",
      startedAt: 1, wantRunning: true,
      profile: { allowedCommands: [], routineGitBase: "d", checkoutPath: "/c", gitRoots: { common: "/g", worktreeId: "w", branchFamily: "f" } },
    };
    const t = task({ id: "t1" });
    const stateOf = (s: LeadStoreState) => (wire(s).tasks[0] as any).state;
    expect(stateOf(store({ tasks: [t] }))).toBe("working");
    expect(stateOf(store({ tasks: [t], workers: [{ ...base, inControl: { since: 2, via: "step_in" } }] }))).toBe("in_control");
    const n = needsYou({ taskId: "t1" });
    expect(stateOf(store({ tasks: [t], workers: [{ ...base, inControl: { since: 2, via: "step_in" } }], needsYou: [n] }))).toBe("needs_you");
    expect(stateOf(store({ tasks: [t], needsYou: [{ ...n, resolvedAt: 3 }] }))).toBe("working");
    expect((wire(store({ tasks: [t], needsYou: [n] })).tasks[0] as any).needsYouIds).toEqual([n.id]);
  });

  test("workers report running from the callback and a stopped one carries its exit", () => {
    const profile = { allowedCommands: [], routineGitBase: "d", checkoutPath: "/c", gitRoots: { common: "/g", worktreeId: "w", branchFamily: "f" } };
    const mk = (id: string) => ({ sessionId: id, taskId: "t1", goalIds: [], tool: "claude-code", name: id, branch: "b", checkoutKind: "managed-worktree", startedAt: 1, wantRunning: true, profile });
    const n = needsYou({ taskId: "t1", kind: "worker_exited", workerId: "w2", detail: { code: 3, during: "bun test" } });
    const w = wire(store({ tasks: [task({ id: "t1" })], workers: [mk("w1"), mk("w2")], needsYou: [n] }), { running: (id) => id === "w1" });
    const byId = Object.fromEntries(w.workers.map((x) => [x.sessionId, x]));
    expect(byId.w1).toMatchObject({ running: true });
    expect(byId.w1!.exited).toBeUndefined();
    expect(byId.w2).toMatchObject({ running: false, exited: { code: 3, during: "bun test" } });
  });

  test("user messages are the newest hundred with a word-boundary preview", () => {
    const long = `${"word ".repeat(100)}end`;
    const msgs = Array.from({ length: 130 }, (_, i) => message({ id: `m${i}`, at: i, text: i === 129 ? long : `msg ${i}` }));
    const w = wire(store({ userMessages: msgs }));
    expect(w.userMessages).toHaveLength(100);
    expect(w.userMessages[0]!.id).toBe("m30");
    const last = w.userMessages[99]!;
    expect(last.preview.endsWith("…")).toBe(true);
    expect(last.preview.length).toBeLessThanOrEqual(USER_MESSAGE_PREVIEW_MAX + 1);
    expect(last.preview.slice(0, -1).endsWith("word")).toBe(true);
    expect(w.userMessages[98]!.preview).toBe("msg 128");
  });

  test("lastActivityAt is carried when the state has one and the lead keeps its status and since", () => {
    const s = store({
      lead: { sessionId: "lead1", tool: "claude-code", concurrency: 2, workerMode: "auto", status: "paused", pausedAt: 77, openedAt: 1 },
      tasks: [task({ id: "t1", lastActivityAt: 123 })],
    });
    const w = wire(s);
    expect((w.tasks[0] as any).lastActivityAt).toBe(123);
    expect(w.lead).toEqual({ sessionId: "lead1", tool: "claude-code", status: "paused", concurrency: 2, workerMode: "auto", since: 77 });
  });
});

describe("firstWords", () => {
  test("cuts at the eighth word without an ellipsis", () => {
    expect(firstWords("  one two three four five six seven eight nine ten ")).toBe("one two three four five six seven eight");
    expect(firstWords("short one")).toBe("short one");
    expect(firstWords("")).toBe("");
    expect(firstWords("a\n\nb\tc")).toBe("a b c");
  });
});

describe("buildLeadTaskDetail", () => {
  test("returns the full task with its evidence minus output, never history or stall", () => {
    const t = task({
      id: "t1", goals: [goal({ id: "g1", quote: "QUOTE-BODY", citation: "CITE" })],
      history: [{ id: "h1", at: 1, kind: "stall", text: "HISTORY-TEXT" }],
    });
    const d = buildLeadTaskDetail(store({ tasks: [t], evidence: [evidence({ id: "e1", taskId: "t1" }), evidence({ id: "e2", taskId: "other" })] }), "t1");
    expect(LeadTaskDetailSchema.safeParse(d).success).toBe(true);
    expect(d.goals[0]!.quote).toBe("QUOTE-BODY");
    expect(d.evidence.map((e) => e.id)).toEqual(["e1"]);
    const text = JSON.stringify(d);
    expect(text).not.toContain("secret output");
    expect(text).not.toContain("HISTORY-TEXT");
    expect("stall" in d).toBe(false);
  });

  test("an unknown task is UNKNOWN_TASK", () => {
    try {
      buildLeadTaskDetail(store(), "nope");
      throw new Error("expected a refusal");
    } catch (e) {
      expect((e as LeadRefusal).code).toBe("UNKNOWN_TASK");
    }
  });
});

describe("lead state wire details", () => {
  const profile = { allowedCommands: [], routineGitBase: "d", checkoutPath: "/c", gitRoots: { common: "/g", worktreeId: "w", branchFamily: "f" } };
  const worker = (over: Record<string, unknown> = {}) => ({
    sessionId: "w1", taskId: "t1", goalIds: [], tool: "claude-code", name: "w", branch: "b",
    checkoutKind: "managed-worktree", startedAt: 1, wantRunning: true, profile, ...over,
  });

  test("a held worker says how the user took control", () => {
    const t = task({ id: "t1" });
    const w = wire(store({
      tasks: [t],
      workers: [
        worker({ sessionId: "a", startedAt: 5, inControl: { since: 2, via: "typed" } }),
        worker({ sessionId: "b", startedAt: 4, inControl: { since: 2, via: "step_in" } }),
        worker({ sessionId: "c", startedAt: 3 }),
      ],
    }));
    const by = Object.fromEntries(w.workers.map((x) => [x.sessionId, x]));
    expect(by.a!.inControlVia).toBe("typed");
    expect(by.b!.inControlVia).toBe("step_in");
    expect("inControlVia" in by.c!).toBe(false);
    expect(LeadStateWireSchema.safeParse(w).success).toBe(true);
    expect(AbMessageSchema.safeParse({ type: "lead:state", id: crypto.randomUUID(), timestamp: 1, ...w }).success).toBe(true);
  });

  test("a worker_question needs-you round-trips and only the newest three keep options", () => {
    const options = [{ id: "a", label: "A" }, { id: "b", label: "B" }];
    const rows = Array.from({ length: 5 }, (_, i) => needsYou({
      taskId: "t1", kind: "worker_question", since: 10 + i, workerId: "w1",
      question: { questionId: `q${i}`, kind: "single_select", prompt: "p".repeat(500), options },
    }));
    const s = store({ tasks: [task({ id: "t1" })], needsYou: rows });
    expect(LeadStoreStateSchema.safeParse(JSON.parse(JSON.stringify(s))).success).toBe(true);
    const w = wire(s);
    expect(LeadStateWireSchema.safeParse(w).success).toBe(true);
    const bySince = [...w.needsYou].sort((a, b) => b.since - a.since);
    for (const n of bySince.slice(0, 3)) expect(n.question!.options).toHaveLength(2);
    for (const n of bySince.slice(3)) {
      expect(n.question!.options).toBeUndefined();
      expect(n.question!.more).toBe(2);
      expect(n.question!.prompt).toHaveLength(200);
    }
  });

  test("a started task's wire carries its base and a draft's carries base without integration", () => {
    const base = { branch: "release", by: "user", at: 1 };
    // The wire names the branch the merge targeted, which is what the Done card reports.
    const started = task({ id: "t1", base: { ...base, branch: "main" }, integration: { base: "release", state: "merged", mergedSha: "a".repeat(40) } });
    const pending = task({ id: "t3", order: 2, integration: { base: "", state: "pending" } });
    const draft = task({ id: "t2", state: "draft", order: 1, base });
    const w = wire(store({ tasks: [started, draft, pending] }));
    const byId = Object.fromEntries(w.tasks.map((t) => [t.id, t as any]));
    expect(byId.t1.integration.base).toBe("release");
    expect("base" in byId.t3.integration).toBe(false);
    expect(LeadStateWireSchema.safeParse(w).success).toBe(true);
    expect(byId.t2.base).toEqual(base);
    expect("integration" in byId.t2).toBe(false);
  });

  test("reportOnly follows isReportOnly for mixed and report-only goal sets", () => {
    const sets: [ReturnType<typeof goal>[], boolean][] = [
      [[goal({ proof: { kind: "report" } })], true],
      [[goal({ proof: { kind: "report" } }), goal({ proof: { kind: "merge" } })], false],
      [[goal({ proof: { kind: "report" } }), goal({ state: "dropped" })], true],
      [[goal({ proof: { kind: "report" }, state: "dropped" })], false],
    ];
    for (const [goals, expected] of sets) {
      const t = task({ id: "t1", goals });
      expect(isReportOnly(t)).toBe(expected);
      expect((wire(store({ tasks: [t] })).tasks[0] as any).reportOnly).toBe(expected);
    }
  });
});

describe("the lead's wire additions", () => {
  test("a held question keeps its task out of needs_you, shows questionWithLead and is not in needsYou", () => {
    const t = task({ id: "t1" });
    const held = heldRow("t1");
    const w = wire(store({ tasks: [t], needsYou: [held] }));
    const tw = w.tasks[0] as any;
    expect(tw.state).toBe("working");
    expect(tw.needsYouIds).toEqual([]);
    expect(tw.questionWithLead).toEqual({ id: held.id, since: 4, workerId: "w1" });
    expect(w.needsYou).toEqual([]);
    expect(JSON.stringify(w)).not.toContain("Which database?");
    expect(frame(w).success).toBe(true);
    const handed = wire(store({ tasks: [t], needsYou: [{ ...held, waitsOn: "user" }] }));
    expect((handed.tasks[0] as any).state).toBe("needs_you");
    expect((handed.tasks[0] as any).questionWithLead).toBeNull();
    expect(handed.needsYou).toHaveLength(1);
  });

  test("leadAnswers covers 24 hours, newest first, at most ten, and skips closed tasks", () => {
    const open = task({ id: "t1" });
    const closed = task({ id: "t2", state: "done", finishedAt: 2, closedAt: 3 });
    const answered = (taskId: string, resolvedAt: number, over: Record<string, unknown> = {}) => needsYou({
      taskId, kind: "worker_question", since: 1, resolvedAt, answeredBy: "lead",
      question: { questionId: "q", kind: "text", prompt: "p".repeat(400) },
      leadAnswer: { summary: "Postgres", reason: "You said so", basis: { kind: "your_call" } }, ...over,
    });
    const now = 100 * H;
    const rows = [
      ...Array.from({ length: 12 }, (_, i) => answered("t1", now - 1_000 * (i + 1))),
      answered("t1", now - 25 * H),
      answered("t2", now - 1_000),
      answered("t1", now - 500, { answeredBy: "user", leadAnswer: undefined }),
    ];
    const w = wire(store({ tasks: [open, closed], needsYou: rows }), { now });
    expect(w.leadAnswers).toHaveLength(10);
    expect(w.leadAnswers.map((a) => a.at)).toEqual([...w.leadAnswers.map((a) => a.at)].sort((a, b) => b - a));
    expect(w.leadAnswers[0]).toMatchObject({ taskId: "t1", summary: "Postgres", basis: { kind: "your_call" } });
    expect(w.leadAnswers[0]!.agentQuestion).toHaveLength(200);
    expect(w.leadAnswers.every((a) => a.at >= now - H * 24)).toBe(true);
    expect(w.needsYou).toEqual([]);
    expect(frame(w).success).toBe(true);
  });

  test("decisions carry a clipped quote, leave closed tasks out and are empty when the store is unreadable", () => {
    const open = task({ id: "t1" });
    const closed = task({ id: "t2", state: "done", finishedAt: 2, closedAt: 3 });
    const long = "q".repeat(450);
    const s = store({
      tasks: [open, closed],
      decisions: [
        decision({ id: "d1", taskId: "t1", quote: long, why: { quote: "w".repeat(400), sourceMessageId: "m1" } }),
        decision({ id: "d2", taskId: null, scope: "project" }),
        decision({ id: "d3", taskId: "t2" }),
        decision({ id: "d4", taskId: "t1", state: "undone", endedAt: 9, endedBy: "user" }),
        decision({ id: "d5", taskId: "t2", state: "undone", endedAt: 9, endedBy: "user" }),
      ],
    });
    const w = wire(s);
    expect(w.decisions.map((d) => d.id).sort()).toEqual(["d1", "d2", "d4"]);
    const d1 = w.decisions.find((d) => d.id === "d1")!;
    expect(d1.quote).toHaveLength(200);
    expect(d1.quoteClipped).toBe(true);
    expect(d1.why).toHaveLength(200);
    expect(w.decisions.find((d) => d.id === "d2")!.quoteClipped).toBe(false);
    expect(frame(w).success).toBe(true);
    expect(wire(s, { storeUnreadable: true }).decisions).toEqual([]);
  });

  test("only the newest forty ended decisions ride along, live ones always do", () => {
    const t = task({ id: "t1" });
    const ended = Array.from({ length: 60 }, (_, i) => decision({ id: `e${i}`, taskId: "t1", state: "dropped", at: 1, endedAt: 10 + i, endedBy: "lead" }));
    const live = Array.from({ length: 5 }, (_, i) => decision({ id: `l${i}`, taskId: "t1" }));
    const w = wire(store({ tasks: [t], decisions: [...ended, ...live] }));
    expect(w.decisions.filter((d) => d.state === "live")).toHaveLength(5);
    const kept = w.decisions.filter((d) => d.state !== "live").map((d) => d.id);
    expect(kept).toHaveLength(40);
    expect(kept).toContain("e59");
    expect(kept).not.toContain("e0");
  });

  test("the frame parses with an answer and a lead_answer message, and plan_ok texts never appear", () => {
    const msgs = [
      message({ id: "m1", via: "answer", text: "use postgres" } as never),
      message({ id: "m2", via: "lead_answer", text: "Yes", answerTo: { needsYouId: "n1", question: "Ship it?" } } as never),
      message({ id: "m3", via: "plan_ok", text: "PLAN-OK-TEXT", taskId: "t1", binding: "explicit" } as never),
      message({ id: "m4", via: "create_pr", text: "tap" } as never),
    ];
    const w = wire(store({ tasks: [task({ id: "t1" })], userMessages: msgs }));
    expect(w.userMessages.map((m) => [m.id, m.via])).toEqual([["m1", "answer"], ["m2", "lead_answer"], ["m4", "create_pr"]]);
    expect(w.userMessages[1]!.answerTo).toEqual({ needsYouId: "n1", question: "Ship it?" });
    expect(JSON.stringify(w)).not.toContain("PLAN-OK-TEXT");
    expect(frame(w).success).toBe(true);
  });

  test("plan_ok messages are dropped before the last hundred are taken", () => {
    const msgs = [
      ...Array.from({ length: 100 }, (_, i) => message({ id: `c${i}`, at: i, text: `chat ${i}` })),
      ...Array.from({ length: 20 }, (_, i) => message({ id: `p${i}`, at: 200 + i, via: "plan_ok", taskId: "t1", binding: "explicit" } as never)),
    ];
    const w = wire(store({ tasks: [task({ id: "t1" })], userMessages: msgs }));
    expect(w.userMessages).toHaveLength(100);
    expect(w.userMessages[0]!.id).toBe("c0");
  });

  test("triage, alsoTaskIds, goal links, research, afterTaskIds, landing, publishes and wake are mapped", () => {
    const dep = task({ id: "t0", title: "First" });
    const t = task({
      id: "t1", afterTaskIds: ["t0"], research: true, wake: { dueAt: 9_000, note: "check the build", setAt: 1 },
      base: { branch: "feature/x", by: "lead", at: 1, landingId: "L1", from: "main" },
      goals: [goal({ id: "g1", state: "dropped", replacedBy: "g2" }), goal({ id: "g2", replaces: "g1", assumed: "tabs not spaces" })],
      now: { text: "Reading", at: 2, by: "worker" },
    });
    const pub = task({ id: "t3", publishes: "L1" });
    const m = message({
      id: "m1", taskId: "t1", binding: "lead", alsoTaskIds: ["t0"],
      triage: { outcome: "follow_up", taskIds: ["t1"], at: 3, assumed: "meant t1" },
    } as never);
    const w = wire(store({ tasks: [dep, t, pub], userMessages: [m] }));
    const tw = w.tasks.find((x) => x.id === "t1") as any;
    expect(tw).toMatchObject({
      afterTaskIds: ["t0"], research: true, landingId: "L1", wake: { dueAt: 9_000, note: "check the build" }, now: { by: "worker" },
    });
    expect("dependsOnTaskId" in tw).toBe(false);
    expect(tw.goals[0]).toMatchObject({ replacedBy: "g2" });
    expect(tw.goals[1]).toMatchObject({ replaces: "g1", assumed: "tabs not spaces" });
    expect((w.tasks.find((x) => x.id === "t3") as any).publishes).toBe("L1");
    expect(w.userMessages[0]).toMatchObject({ alsoTaskIds: ["t0"], triage: { outcome: "follow_up", taskIds: ["t1"], assumed: "meant t1" } });
    expect(frame(w).success).toBe(true);
  });

  test("a needs-you row passes its plain wording and the lead's question through", () => {
    const plain = {
      prompt: "Which database?",
      options: [{ label: "Postgres", answer: { optionIds: ["a"] } }, { label: "SQLite", answer: { optionIds: ["b"] } }],
      recommended: 0,
    };
    const ask = { questions: [{ id: "q1", text: "Ship it?", options: [{ id: "a", label: "Yes" }, { id: "b", label: "No" }] }], aboutMessageIds: ["m1"] };
    const rows = [
      needsYou({ taskId: "t1", kind: "worker_question", since: 5, plain, handedReason: "lead_passed", question: { questionId: "q", kind: "text", prompt: "raw" } }),
      needsYou({ taskId: "t1", kind: "lead_question", since: 6, ask }),
    ];
    const w = wire(store({ tasks: [task({ id: "t1" })], needsYou: rows }));
    expect(w.needsYou.find((n) => n.kind === "lead_question")!.ask).toEqual(ask);
    expect(w.needsYou.find((n) => n.kind === "worker_question")!.plain!.prompt).toBe("Which database?");
    expect(frame(w).success).toBe(true);
  });

  test("backlog items are compact, plans are headers only, and compact items are not in tasks", () => {
    const first = task({ id: "a", title: "Alpha", order: 1, state: "draft", backlog: meta({ confirmed, source: "user", fromFile: "TODO.md" }) });
    const second = task({ id: "b", title: "Beta", order: 2, state: "draft", afterTaskIds: ["a"], backlog: meta({ confirmed, why: "needed first" }) });
    const found = task({ id: "c", title: "Gamma", order: 3, state: "draft", backlog: meta({ source: "agent", foundInTaskId: "a", suggested: { at: 1 } }) });
    const chat = draft({ id: "d", title: "Delta", order: 4, backlog: meta() });
    const bare = draft({ id: "e", title: "Echo", order: 5 });
    const started = task({ id: "s", title: "Started", order: 0 });
    const plan = {
      id: "pl1", at: 1, status: "waiting", source: { kind: "file", path: "TODO.md" }, intro: "x", questionIds: [],
      items: [{
        title: "Alpha", short: "Alpha", after: [], commands: ["SECRET-CMD"],
        goals: [{ title: "g", quote: "GOAL-QUOTE", proof: { kind: "commands", commands: ["bun test"] } }],
      }],
      leftOut: [],
    };
    const w = wire(store({
      tasks: [first, second, found, chat, bare, started],
      backlog: {
        keepGoing: true, imports: [], plans: [plan, { ...plan, id: "pl2", status: "replaced" }], leftOut: [{ id: "lo", text: "skip", why: "later", planId: "pl1", at: 1 }], changeSets: [],
      },
    }));
    expect(w.tasks.map((t) => t.id).sort()).toEqual(["d", "e", "s"]);
    expect(w.backlog.items.map((i) => i.id)).toEqual(["a", "b", "c"]);
    const [a, b, c] = w.backlog.items;
    expect(a).toMatchObject({ title: "Alpha", fromFile: "TODO.md", suggested: false, ready: true, position: 1 });
    expect(b).toMatchObject({ afterTaskIds: ["a"], waitsOn: "Alpha", ready: false, why: "needed first", position: 2 });
    expect(c).toMatchObject({ suggested: true, position: 0, foundInTitle: "Alpha", source: "agent" });
    expect(w.backlog.nextReadyId).toBe("a");
    expect(w.backlog.plans).toEqual([{
      id: "pl1", at: 1, status: "waiting", sourceLabel: "TODO.md", itemCount: 1, itemTitles: ["Alpha"], questionIds: [], answered: 0,
    }]);
    expect(w.backlog.leftOut).toEqual([{ id: "lo", text: "skip", why: "later", at: 1 }]);
    const text = JSON.stringify(w);
    expect(text).not.toContain("GOAL-QUOTE");
    expect(text).not.toContain("SECRET-CMD");
    expect(frame(w).success).toBe(true);
  });

  test("a draft card and a backlog item carry the digest of what they authorize", () => {
    const card = draft({ id: "d", title: "Delta", order: 4, backlog: meta() });
    const item = task({ id: "a", title: "Alpha", order: 1, state: "draft", backlog: meta({ confirmed, source: "user" }) });
    const w = wire(store({ tasks: [card, item] }));
    expect((w.tasks[0] as any).digest).toBe(draftDigest(card));
    expect(w.backlog.items[0]!.digest).toBe(draftDigest(item));
    const changed = { ...item, allowedCommands: [{ command: "bun test", sourceMessageId: "m1", at: 1 }] } as LeadTask;
    expect(draftDigest(changed)).not.toBe(draftDigest(item));
  });

  test("a held question names the agent and the goal it came from", () => {
    const held = heldRow("t1", { goalId: "g1" });
    const w = wire(store({ tasks: [task({ id: "t1" })], needsYou: [held] }));
    expect((w.tasks[0] as any).questionWithLead).toEqual({ id: held.id, since: 4, workerId: "w1", goalId: "g1" });
    expect(frame(w).success).toBe(true);
  });

  test("an item the Lead added is ranked with the confirmed ones, not at zero", () => {
    const a = task({ id: "a", title: "A", order: 1, state: "draft", backlog: meta({ confirmed, source: "user" }) });
    const added = task({ id: "n", title: "New", order: 2, state: "draft", backlog: meta({ source: "lead" }) });
    const b = task({ id: "b", title: "B", order: 3, state: "draft", backlog: meta({ confirmed, source: "user" }) });
    const w = wire(store({ tasks: [a, added, b] }));
    expect(w.backlog.items.map((i) => [i.id, i.position])).toEqual([["a", 1], ["n", 2], ["b", 3]]);
  });

  test("a draft card carries no backlog changes or pending proposal", () => {
    const d = draft({ id: "d", backlog: meta({ changes: [{ id: "c1", at: 1, actor: "lead", kind: "added", detail: "CHANGE-DETAIL" }], pending: { title: "PENDING-TITLE" } }) });
    const text = JSON.stringify(wire(store({ tasks: [d] })));
    expect(text).not.toContain("CHANGE-DETAIL");
    expect(text).not.toContain("PENDING-TITLE");
  });

  test("change sets resolve their changes and drops list the newest twenty with the full count", () => {
    const a = task({
      id: "a", title: "Alpha", state: "draft", order: 1,
      backlog: meta({ confirmed, changes: [{ id: "c1", at: 5, actor: "lead", kind: "moved", detail: "to #1", reason: "unblocked" }] }),
    });
    const dropped = Array.from({ length: 25 }, (_, i) => task({
      id: `x${i}`, title: `Gone ${i}`, state: "cancelled", finishedAt: 5, closedAt: 5,
      backlog: meta({ dropped: { at: 100 + i, by: "user", reason: "no longer needed" } }),
    }));
    const w = wire(store({
      tasks: [a, ...dropped],
      backlog: { keepGoing: false, imports: [], plans: [], leftOut: [], changeSets: [{ id: "cs1", at: 6, finishedTaskId: "f", nextUpTaskId: "a", nextUp: "offered", changeIds: ["c1", "missing"] }] },
    }));
    expect(w.backlog.changeSets).toEqual([{
      id: "cs1", at: 6, finishedTaskId: "f", nextUpTaskId: "a", nextUp: "offered",
      changes: [{ kind: "moved", title: "Alpha", why: "unblocked", actor: "lead", taskId: "a" }],
    }]);
    expect(w.backlog.dropped).toHaveLength(20);
    expect(w.backlog.dropped[0]!.id).toBe("x24");
    expect(w.backlog.droppedCount).toBe(25);
    expect(frame(w).success).toBe(true);
  });

  test("keep going waits for a card on the item or what it waits for, not on other work", () => {
    const first = task({ id: "a", state: "draft", order: 1, backlog: meta({ confirmed }) });
    const second = task({ id: "b", state: "draft", order: 2, afterTaskIds: ["c"], backlog: meta({ confirmed }) });
    const other = task({ id: "o", order: 0 });
    const base = { keepGoing: true, imports: [], plans: [], leftOut: [], changeSets: [] };
    const cardOn = (taskId: string | null) => needsYou({ taskId, kind: taskId ? "no_proof" : "lead_stopped" });
    const waits = (rows: unknown[]) => wire(store({ tasks: [first, second, other], needsYou: rows, backlog: base }), { running: () => true }).backlog.keepGoingWaits ?? false;
    expect(waits([])).toBe(false);
    expect(waits([cardOn("o")])).toBe(false);
    expect(waits([cardOn(null)])).toBe(false);
    expect(waits([cardOn("a")])).toBe(true);
    const waitsOnDep = wire(store({
      tasks: [task({ id: "c", order: 3 }), { ...second, order: 0 }], needsYou: [cardOn("c")], backlog: base,
    }), { running: () => true });
    expect(waitsOnDep.backlog.keepGoingWaits).toBe(true);
    const laterFree = wire(store({
      tasks: [task({ id: "c", order: 3 }), { ...second, order: 0 }, first], needsYou: [cardOn("c")], backlog: base,
    }), { running: () => true });
    expect(laterFree.backlog.keepGoingWaits ?? false).toBe(false);
    const nothingReady = wire(store({ tasks: [task({ id: "c", order: 3 }), second], backlog: base }), { running: () => true });
    expect(nothingReady.backlog.keepGoingWaits ?? false).toBe(false);
    const off = wire(store({ tasks: [first], needsYou: [cardOn("a")], backlog: { ...base, keepGoing: false } }), { running: () => true });
    expect(off.backlog.keepGoingWaits ?? false).toBe(false);
    const down = wire(store({ tasks: [first], backlog: base }), { running: () => false });
    expect(down.backlog.keepGoingWaits).toBe(true);
  });

  test("landings leave out proposed and cutting ones, keep unpublished ones and cap the published", () => {
    const landing = (id: string, state: string, over: Record<string, unknown> = {}) => ({
      id, branch: `feature/${id}`, from: "main", state, proposedAt: 1, ...over,
    });
    const published = Array.from({ length: 8 }, (_, i) => landing(`p${i}`, "published", { readyAt: 10 + i, remote: "origin" }));
    const members = [
      task({ id: "t1", state: "done", finishedAt: 2, base: { branch: "feature/r", by: "lead", at: 1, landingId: "r" }, integration: { base: "feature/r", state: "merged", mergedSha: "a".repeat(40) } }),
      task({ id: "t2", base: { branch: "feature/r", by: "lead", at: 1, landingId: "r" } }),
      task({ id: "t3", state: "done", finishedAt: 2, closedAt: 3, base: { branch: "feature/r", by: "lead", at: 1, landingId: "r" }, integration: { base: "feature/r", state: "merged", mergedSha: "b".repeat(40) } }),
    ];
    const w = wire(store({
      tasks: members,
      landings: [
        landing("prop", "proposed"), landing("cut", "cutting"), landing("o", "open"),
        landing("r", "ready", { readyAt: 5, remote: null, publish: { taskId: "t2", messageId: "m", remote: "origin", tipSha: "a".repeat(40), requestedAt: 7, prUrl: "https://example.test/pr/1" } }),
        ...published,
      ],
    }));
    const ids = w.landings.map((l) => l.id);
    expect(ids).not.toContain("prop");
    expect(ids).not.toContain("cut");
    expect(ids).toContain("o");
    expect(ids).toContain("r");
    expect(w.landings.filter((l) => l.state === "published").map((l) => l.id).sort()).toEqual(["p3", "p4", "p5", "p6", "p7"]);
    const r = w.landings.find((l) => l.id === "r")!;
    expect(r).toMatchObject({ remote: null, landedCount: 2, taskIds: ["t1", "t2"], publish: { taskId: "t2", prUrl: "https://example.test/pr/1" } });
    expect(frame(w).success).toBe(true);
  });
});
