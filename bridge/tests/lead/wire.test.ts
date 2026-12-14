import { describe, expect, test } from "bun:test";
import { AbMessageSchema } from "../../src/protocol";
import { LeadStateWireSchema, LeadStoreStateSchema, LeadTaskDetailSchema, isReportOnly, LeadRefusal, USER_MESSAGE_PREVIEW_MAX, type LeadStoreState } from "../../src/lead/contracts";
import { buildLeadStateWire, buildLeadTaskDetail, firstWords } from "../../src/lead/wire";
import { approval, evidence, goal, message, needsYou, store, task } from "./wire-fixtures";

function wire(state: LeadStoreState, over: Partial<Parameters<typeof buildLeadStateWire>[0]> = {}) {
  return buildLeadStateWire({
    state, projectId: "p1", now: 5_000, storeUnreadable: false, storeWriteFailing: false, quiet: false,
    running: () => false, ...over,
  });
}

describe("buildLeadStateWire", () => {
  test("a started task is a summary without quotes, citations, plan steps or safeguard bodies", () => {
    const m = message({ id: "m1", text: "make the dark mode toggle work in settings please and also" });
    const t = task({
      id: "t1", firstMessageId: "m1",
      goals: [goal({ id: "g1", quote: "QUOTE-BODY", citation: "CITATION-BODY", state: "done", doneAt: 4 })],
      plan: { steps: [{ goalId: "g1", text: "PLAN-STEP", state: "now" }] },
      safeguards: [
        { id: "s1", at: 1, kind: "soft_warning", routine: false, command: "SAFEGUARD-CMD", description: "SAFEGUARD-DESC" },
        { id: "s2", at: 1, kind: "snapshot", routine: true, command: "x", description: "y" },
      ],
      allowedCommands: [{ command: "ALLOWED-CMD", sourceMessageId: "m1", at: 1 }],
      history: [{ id: "h1", at: 1, kind: "task_created", text: "HISTORY-TEXT" }],
    });
    const w = wire(store({ tasks: [t], userMessages: [m] }));
    const text = JSON.stringify(w);
    for (const secret of ["QUOTE-BODY", "CITATION-BODY", "PLAN-STEP", "SAFEGUARD-CMD", "SAFEGUARD-DESC", "ALLOWED-CMD", "HISTORY-TEXT"]) {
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
      plan: { steps: [{ goalId: "g1", text: "PLAN-STEP", state: "next" }] },
      allowedCommands: [{ command: "bun test", sourceMessageId: "m1", at: 1 }],
      history: [{ id: "h1", at: 1, kind: "task_created", text: "HISTORY-TEXT" }],
    });
    const d = wire(store({ tasks: [t], userMessages: [message({ id: "m1", text: "first message here" })] })).tasks[0] as any;
    expect(d.state).toBe("draft");
    expect(d.goals[0]).toMatchObject({ quote: "QUOTE-BODY", sourceMessageId: "m1", dependsOn: [], proof: { kind: "commands" } });
    expect(d.allowedCommands[0].command).toBe("bun test");
    expect(d.plan.steps[0].text).toBe("PLAN-STEP");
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
      workers: [], userMessages: [], quiet: true,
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
      lead: { sessionId: "lead1", tool: "claude-code", concurrency: 2, status: "paused", pausedAt: 77, openedAt: 1 },
      tasks: [task({ id: "t1", lastActivityAt: 123 })],
    });
    const w = wire(s);
    expect((w.tasks[0] as any).lastActivityAt).toBe(123);
    expect(w.lead).toEqual({ sessionId: "lead1", tool: "claude-code", status: "paused", concurrency: 2, since: 77 });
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
      plan: { steps: [{ goalId: "g1", text: "PLAN-STEP", state: "now" }] },
      history: [{ id: "h1", at: 1, kind: "stall", text: "HISTORY-TEXT" }],
    });
    const d = buildLeadTaskDetail(store({ tasks: [t], evidence: [evidence({ id: "e1", taskId: "t1" }), evidence({ id: "e2", taskId: "other" })] }), "t1");
    expect(LeadTaskDetailSchema.safeParse(d).success).toBe(true);
    expect(d.goals[0]!.quote).toBe("QUOTE-BODY");
    expect(d.plan.steps[0]!.text).toBe("PLAN-STEP");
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
