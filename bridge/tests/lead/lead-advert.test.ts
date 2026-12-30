import { afterEach, expect, test } from "bun:test";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { LeadNeedsYouKindSchema, type LeadNeedsYouKind } from "../../src/lead/contracts";
import { leadRollupStatus } from "../../src/lead/rollup";
import { UNREADABLE_LEAD_ADVERT, leadAdvertSummary, needsYouQuestion } from "../../src/lead/lead-advert";
import { LeadService } from "../../src/lead/service";
import { makeRig, type Rig } from "./support";
import { approval, goal, needsYou, store, task } from "./wire-fixtures";

test("no lead and no tasks advertises nothing", () => {
  expect(leadAdvertSummary(store({ lead: null }))).toBeUndefined();
});

test("counts exclude drafts, cancelled and closed tasks; unfinished also excludes done", () => {
  const s = store({
    tasks: [
      task({ state: "draft" }),
      task({ state: "working" }),
      task({ state: "done" }),
      task({ state: "cancelled" }),
      task({ state: "done", closedAt: 5 }),
    ],
  });
  const a = leadAdvertSummary(s)!;
  expect(a.tasks).toBe(2);
  expect(a.unfinished).toBe(1);
});

test("an answered task is not counted, and one reopened for a follow-up is unfinished", () => {
  const s = store({
    tasks: [
      task({ state: "done", noBranch: true, answeredAt: 5 }),
      task({ state: "done", noBranch: true }),
      task({ state: "working", noBranch: true, answeredAt: 5 }),
    ],
  });
  expect(leadAdvertSummary(s)).toMatchObject({ tasks: 2, unfinished: 1, answered: 1 });
  expect(leadAdvertSummary(store({ tasks: [task({ state: "done" })] }))).not.toHaveProperty("answered");
});

test("a finished task with a branch still waits for review when its report is kept", () => {
  const a = leadAdvertSummary(store({ tasks: [task({ state: "done", answeredAt: 5 })] }))!;
  expect(a).toMatchObject({ tasks: 1, unfinished: 0 });
  expect(a).not.toHaveProperty("answered");
});

test("an approval and its mirror needs-you count once", () => {
  const t = task();
  const ap = approval({ taskId: t.id });
  const s = store({
    tasks: [t],
    approvals: [ap],
    needsYou: [needsYou({ taskId: t.id, kind: "approval", approvalId: ap.id }), needsYou({ taskId: t.id, kind: "worker_failed" })],
  });
  expect(leadAdvertSummary(s)!.needsYou).toBe(2);
});

test("needsYouItems are newest first, capped at five, with the approval fallback line", () => {
  const t = task({ title: "Dark mode" });
  const ap = approval({ taskId: t.id, createdAt: 100 });
  const s = store({
    tasks: [t],
    approvals: [ap],
    needsYou: Array.from({ length: 6 }, (_, i) => needsYou({ taskId: t.id, kind: "no_proof", since: 10 + i })),
  });
  const a = leadAdvertSummary(s)!;
  expect(a.needsYou).toBe(7);
  expect(a.needsYouItems).toHaveLength(5);
  expect(a.needsYouItems[0]).toEqual({ taskId: t.id, title: "Dark mode", question: "An agent wants to run a command.", since: 100 });
  expect(a.needsYouItems.map((i) => i.since)).toEqual([100, 15, 14, 13, 12]);
});

test("an approval without a question uses the fallback", () => {
  const t = task();
  const s = store({ tasks: [t], approvals: [approval({ taskId: t.id })] });
  expect(leadAdvertSummary(s)!.needsYouItems[0]!.question).toBe("An agent wants to run a command.");
});

test("a lead-level item has an empty title", () => {
  const s = store({ needsYou: [needsYou({ taskId: null, kind: "lead_stopped" })] });
  expect(leadAdvertSummary(s)!.needsYouItems[0]).toMatchObject({ taskId: null, title: "", question: "The orchestrator stopped" });
});

test("the advert names the current lead row", () => {
  expect(leadAdvertSummary(store())!.sessionId).toBe("lead1");
  const noLead = leadAdvertSummary(store({ lead: null, needsYou: [needsYou()] }))!;
  expect("sessionId" in noLead).toBe(false);
  expect(noLead).toMatchObject({ open: false, status: "closed" });
});

test("the advert names the leading tool whenever the store has a lead, closed or not", () => {
  expect(leadAdvertSummary(store())!.tool).toBe("claude-code");
  const closed = store();
  closed.lead = { ...closed.lead!, tool: "codex", status: "closed", closedAt: 2 };
  expect(leadAdvertSummary(closed)).toMatchObject({ open: false, status: "closed", tool: "codex" });
  expect("tool" in leadAdvertSummary(store({ lead: null, needsYou: [needsYou()] }))!).toBe(false);
});

test("needsYouQuestion uses the card titles", () => {
  const g = goal({ title: "Wire the thing" });
  const t = task({ title: "Dark mode", goals: [g] });
  const ap = approval({ taskId: t.id });
  const s = store({ tasks: [t], approvals: [ap] });
  const q = (kind: LeadNeedsYouKind, extra: Record<string, unknown> = {}) =>
    needsYouQuestion({ kind, taskId: t.id, ...extra } as never, s);
  expect(q("approval", { approvalId: ap.id })).toBe("An agent wants to run a command.");
  expect(q("approval")).toBe("An agent wants to run a command.");
  expect(q("worker_exited", { goalId: g.id })).toBe("Wire the thing stopped unexpectedly");
  expect(q("worker_exited")).toBe("Dark mode stopped unexpectedly");
  expect(needsYouQuestion({ kind: "worker_exited", taskId: null }, s)).toBe("An agent stopped unexpectedly");
  expect(q("no_proof")).toBe("No proof for this goal");
  expect(q("lead_stopped")).toBe("The orchestrator stopped");
  expect(q("worker_failed", { detail: { agent: "Codex", reason: "sign_in" } })).toBe("Codex can't sign in");
  expect(q("worker_failed")).toBe("An agent keeps failing");
  expect(q("cleanup_held")).toBe("Couldn't clean up Dark mode");
  expect(q("cancel_confirm")).toBe("Cancel Dark mode?");
  expect(needsYouQuestion({ kind: "cancel_confirm", taskId: null }, s)).toBe("Cancel this task?");
  for (const k of LeadNeedsYouKindSchema.options) expect(q(k).length).toBeGreaterThan(0);
});

test("a worker question is its prompt on one line, cut to 120", () => {
  const s = store();
  const q = (prompt: string) => needsYouQuestion({ kind: "worker_question", taskId: null, question: { prompt } }, s);
  expect(q("Which\n  database   should I use?")).toBe("Which database should I use?");
  expect(q("x".repeat(300))).toHaveLength(120);
  expect(needsYouQuestion({ kind: "worker_question", taskId: null }, s)).toBe("An agent has a question.");
});

test("a held question is not counted and the project is not dotted until it is the user's", () => {
  const t = task();
  const held = needsYou({ taskId: t.id, kind: "worker_question", waitsOn: "lead", question: { questionId: "q", kind: "text", prompt: "Which?" } });
  const s = store({ tasks: [t], needsYou: [held] });
  const a = leadAdvertSummary(s)!;
  expect(a.needsYou).toBe(0);
  expect(a.needsYouItems).toEqual([]);
  expect(leadRollupStatus("done", a)).toBe("done");
  const handed = { ...held, waitsOn: "user" as const };
  const b = leadAdvertSummary(store({ tasks: [t], needsYou: [handed] }))!;
  expect(b.needsYou).toBe(1);
  expect(leadRollupStatus("done", b)).toBe("attention");
});

test("a worker question prefers the plain prompt", () => {
  const s = store();
  expect(
    needsYouQuestion({ kind: "worker_question", taskId: null, question: { prompt: "raw" }, plain: { prompt: "In plain words" } }, s),
  ).toBe("In plain words");
});

test("a lead question reads its first question and counts the rest", () => {
  const s = store();
  const opt = [{ id: "a", label: "A" }, { id: "b", label: "B" }];
  const ask = (texts: string[]) => ({
    questions: texts.map((text, i) => ({ id: `q${i + 1}`, text, options: opt })),
    aboutMessageIds: ["m1"],
  });
  expect(needsYouQuestion({ kind: "lead_question", taskId: null, ask: ask(["Ship it?"]) }, s)).toBe("Ship it?");
  expect(needsYouQuestion({ kind: "lead_question", taskId: null, ask: ask(["Ship it?", "Or not?", "Why?"]) }, s)).toBe("Ship it? (+2 more)");
  const long = needsYouQuestion({ kind: "lead_question", taskId: null, ask: ask(["x".repeat(200), "y"]) }, s);
  expect(long).toHaveLength(120);
  expect(long.endsWith("(+1 more)")).toBe(true);
});

test("an unavailable lead is worded by reason", () => {
  const s = store();
  const q = (reason?: string) => needsYouQuestion({ kind: "lead_unavailable", taskId: null, detail: reason ? { reason } : undefined }, s);
  expect(q("sign_in")).toBe("The orchestrator can't sign in");
  expect(q("error")).toBe("The orchestrator keeps failing");
  expect(q("usage_limit")).toBe("Orchestrator unavailable");
  expect(q()).toBe("Orchestrator unavailable");
});

test("a failed agent names itself and whether it is sign-in", () => {
  const s = store();
  const q = (detail?: Record<string, string>) => needsYouQuestion({ kind: "worker_failed", taskId: null, detail }, s);
  expect(q({ agent: "Claude Code", reason: "sign_in" })).toBe("Claude Code can't sign in");
  expect(q({ agent: "Codex", reason: "unknown" })).toBe("Codex keeps failing");
  expect(q()).toBe("An agent keeps failing");
});

let rig: Rig | undefined;
afterEach(() => {
  rig?.cleanup();
  rig = undefined;
});

test("an unreadable store advertises the reset summary", () => {
  rig = makeRig();
  const dir = join(rig.abDir, "agents", "unreadable");
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, "lead.json"), "{");
  const svc = new LeadService({
    projectId: "unreadable", projectPath: rig.repo, abDir: rig.abDir,
    sessions: rig.sessions,
    worktrees: { recordFor: async () => undefined, remove: async () => {} },
    delivery: { busDeliverable: () => true },
    inject: () => "submitted" as never,
    answerPermission: () => {}, answerQuestion: () => {},
    reportError: () => {},
    leadToolStatus: () => "ok",
  } as never);
  expect(svc.advert()).toEqual(UNREADABLE_LEAD_ADVERT);
  rmSync(dir, { recursive: true, force: true });
});

test("drafts are counted apart from tasks, and a closed draft is not", () => {
  const s = store({
    tasks: [task({ state: "draft" }), task({ state: "draft" }), task({ state: "draft", closedAt: 3 }), task({ state: "working" })],
  });
  const a = leadAdvertSummary(s)!;
  expect(a.drafts).toBe(2);
  expect(a.tasks).toBe(1);
  expect(UNREADABLE_LEAD_ADVERT.drafts).toBe(0);
});
