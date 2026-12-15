import { expect, test } from "bun:test";
import { z } from "zod";
import {
  AUTHORIZING_VIA,
  authorizes,
  citesTask,
  DECISION_SOURCE_VIA,
  decisionSource,
  isCurrentLead,
  isReportOnly,
  LeadActionSchema,
  LeadDecisionSchema,
  LeadLandingSchema,
  LeadNeedsYouSchema,
  LeadUserMessageWire,
  LeadPlainQuestionSchema,
  LeadStoreStateSchema,
  LeadTaskSchema,
  LeadWorkerSchema,
  UserMessageSchema,
  emptyLeadBacklog,
  taskBaseBranch,
  uncite,
  type UserMessage,
  isLeadRow,
  isReadOnlyLeadTool,
  LEAD_ERRORS,
  LEAD_TOOL_SPECS,
  LEAD_WORKER_TOOLS,
  leadOwned,
  leadWorkerTools,
  PersistedLeadRoleSchema,
  PersistedLeadTaskIdSchema,
  type LeadErrorCode,
  type LeadStoreState,
} from "../../src/lead/contracts";
import { LeadRequestWire } from "../../src/protocol";

const role = (v: unknown) => PersistedLeadRoleSchema.parse(v);
const taskId = (v: unknown) => PersistedLeadTaskIdSchema.parse(v);

test("persisted role: absent stays absent, lead stays lead, anything else is unreadable", () => {
  expect(role(undefined)).toBeUndefined();
  expect(role("lead")).toBe("lead");
  for (const bad of ["Lead", "", null, 1, {}, "worker"]) expect(role(bad)).toBe("unreadable");
});

test("persisted leadTaskId: a 65-char string, a number and an empty string read as unreadable", () => {
  expect(taskId(undefined)).toBeUndefined();
  expect(taskId("t1")).toBe("t1");
  expect(taskId("x".repeat(64))).toBe("x".repeat(64));
  for (const bad of ["x".repeat(65), 7, "", null]) expect(taskId(bad)).toBe("unreadable");
  expect(leadOwned({ leadTaskId: "unreadable" })).toBe(true);
  expect(leadOwned({})).toBe(false);
  expect(isLeadRow({ role: "unreadable" })).toBe(true);
});

test("isCurrentLead needs role lead, the store's sessionId and a non-closed status", () => {
  const store = (status: "running" | "closed", sessionId = "a"): Pick<LeadStoreState, "lead"> => ({
    lead: { sessionId, tool: "claude-code", concurrency: 3, workerMode: "auto", status, openedAt: 1 },
  });
  expect(isCurrentLead({ id: "a", role: "lead" }, store("running"))).toBe(true);
  expect(isCurrentLead({ id: "a", role: "lead" }, store("closed"))).toBe(false);
  expect(isCurrentLead({ id: "a", role: "lead" }, store("running", "b"))).toBe(false);
  expect(isCurrentLead({ id: "a", role: "unreadable" }, store("running"))).toBe(false);
  expect(isCurrentLead({ id: "a" }, store("running"))).toBe(false);
  expect(isCurrentLead({ id: "a", role: "lead" }, undefined)).toBe(false);
  expect(isCurrentLead({ id: "a", role: "lead" }, { lead: null })).toBe(false);
});

test("LeadRequestWire rejects an unknown action kind", () => {
  expect(LeadRequestWire.safeParse({ requestId: "r", action: { kind: "undo" } }).success).toBe(false);
  expect(LeadRequestWire.safeParse({ requestId: "r", action: { kind: "close" } }).success).toBe(true);
  expect(LeadRequestWire.safeParse({ requestId: "r", action: { kind: "open", tool: "codex" } })).toMatchObject({
    success: true,
    data: { action: { concurrency: 3 } },
  });
});

// Every object node in a tool's JSON Schema must reject unknown keys, nested ones included.
function nonStrictObjects(node: unknown, path = "$"): string[] {
  if (Array.isArray(node)) return node.flatMap((n, i) => nonStrictObjects(n, `${path}[${i}]`));
  if (node === null || typeof node !== "object") return [];
  const obj = node as Record<string, unknown>;
  const here = obj.properties !== undefined && obj.additionalProperties !== false ? [path] : [];
  return [...here, ...Object.entries(obj).flatMap(([k, v]) => nonStrictObjects(v, `${path}.${k}`))];
}

test("every tool input schema is strict", () => {
  for (const spec of LEAD_TOOL_SPECS) {
    expect({ tool: spec.name, loose: nonStrictObjects(z.toJSONSchema(spec.input as z.ZodType)) }).toEqual({
      tool: spec.name,
      loose: [],
    });
  }
  const getState = LEAD_TOOL_SPECS.find((s) => s.name === "get_state")!;
  expect(getState.input.safeParse({ extra: 1 }).success).toBe(false);
});

test("LEAD_ERRORS maps every LeadErrorCode", () => {
  for (const [code, status] of Object.entries(LEAD_ERRORS)) {
    expect(Number.isInteger(status) && status >= 400 && status < 600).toBe(true);
    expect(code).toMatch(/^[A-Z][A-Z_]+$/);
  }
  const probe: LeadErrorCode = "TASK_BUSY";
  expect(LEAD_ERRORS[probe]).toBe(409);
  expect(LEAD_ERRORS.LEAD_DISABLED).toBe(503);
  expect(LEAD_ERRORS.NOT_THE_LEAD).toBe(403);
});

test("LEAD_TOOL_SPECS names are unique and match LeadToolName", () => {
  const names: string[] = LEAD_TOOL_SPECS.map((s) => s.name);
  expect(new Set(names).size).toBe(names.length);
  expect(names).toEqual([
    "get_state", "read_file", "list_files", "search", "read_agent_history", "create_task", "triage_message",
    "add_goal", "replace_goal", "change_task", "change_course", "record_decision", "drop_decision", "ask_user",
    "withdraw_question", "propose_backlog", "update_backlog", "start_items", "wake_me", "start_worker",
    "send_to_worker", "stop_worker", "restart_worker", "answer_agent_question", "forward_agent_question",
    "run_proof", "mark_goal_done", "read_proof_output", "integrate", "request_approval", "describe_approval",
    "suggest_hint",
  ]);
  const areas = (from: number, to: number) => LEAD_TOOL_SPECS.slice(from, to).map((s) => s.area);
  expect(new Set(areas(0, 5))).toEqual(new Set(["read"]));
  expect(new Set(areas(5, 19))).toEqual(new Set(["tasks"]));
  expect(new Set(areas(19, 25))).toEqual(new Set(["workers"]));
  expect(new Set(areas(25, 29))).toEqual(new Set(["proof"]));
  expect(new Set(areas(29, 32))).toEqual(new Set(["approvals"]));
  for (const s of LEAD_TOOL_SPECS) expect(s.description.length).toBeGreaterThan(20);
});

test("leadWorkerTools comes from the registry and leaves out opencode", () => {
  expect(LEAD_WORKER_TOOLS).toContain("claude-code");
  expect(LEAD_WORKER_TOOLS).toContain("codex");
  expect(LEAD_WORKER_TOOLS).not.toContain("opencode");
  expect(
    leadWorkerTools({ agents: { a: { leadWorker: true }, b: {}, c: { leadWorker: true } } }),
  ).toEqual(["a", "c"]);
});

const toolInput = (name: string) => LEAD_TOOL_SPECS.find((t) => t.name === name)!.input;

test("create_task accepts a base and rejects an unknown key inside it", () => {
  const input = (base: unknown) => ({
    title: "T", short: "T", areas: [], userMessageIds: ["m1"],
    goals: [{ title: "G", quote: "q", userMessageId: "m1", proof: { kind: "report" } }],
    allowedCommands: [], base,
  });
  const good = { branch: "release", quote: "merge into release", userMessageId: "m1" };
  expect(toolInput("create_task").safeParse(input(good)).success).toBe(true);
  expect(toolInput("create_task").safeParse(input({ ...good, extra: 1 })).success).toBe(false);
});

test("start_worker no longer takes a base branch", () => {
  const ok = { taskId: "t", goalIds: ["g"], tool: "codex", name: "w", instruction: "go" };
  expect(toolInput("start_worker").safeParse(ok).success).toBe(true);
  expect(toolInput("start_worker").safeParse({ ...ok, baseBranch: "main" }).success).toBe(false);
});

test("app actions: list_branches, edit_draft base and answer optionIds parse", () => {
  expect(LeadActionSchema.safeParse({ kind: "list_branches" }).success).toBe(true);
  expect(LeadActionSchema.safeParse({ kind: "edit_draft", taskId: "t", base: "main" }).success).toBe(true);
  expect(LeadActionSchema.safeParse({ kind: "answer_needs_you", needsYouId: "n", choice: "answer", optionIds: ["a"] }).success).toBe(true);
  expect(LeadActionSchema.safeParse({ kind: "answer_needs_you", needsYouId: "n", choice: "answer", optionIds: [] }).success).toBe(false);
});

test("isReportOnly ignores dropped goals and is false with no live goals", () => {
  const g = (kind: string, state = "open") => ({ state, proof: { kind } }) as any;
  expect(isReportOnly({ goals: [] })).toBe(false);
  expect(isReportOnly({ goals: [g("report", "dropped")] })).toBe(false);
  expect(isReportOnly({ goals: [g("report"), g("commands", "dropped")] })).toBe(true);
  expect(isReportOnly({ goals: [g("report"), g("merge")] })).toBe(false);
});

test("a worker in control must say how the user took over", () => {
  const worker = {
    sessionId: "s", taskId: "t", goalIds: [], tool: "codex", name: "w", branch: null, checkoutKind: "project",
    startedAt: 1, wantRunning: true,
    profile: { allowedCommands: [], routineGitBase: "d", checkoutPath: "/c", gitRoots: { common: "/g", worktreeId: "w", branchFamily: "f" } },
  };
  expect(LeadWorkerSchema.safeParse({ ...worker, inControl: { since: 2 } }).success).toBe(false);
  expect(LeadWorkerSchema.safeParse({ ...worker, inControl: { since: 2, via: "typed" } }).success).toBe(true);
});

const createInput = (extra: Record<string, unknown> = {}) => ({
  title: "T", short: "T", areas: [], userMessageIds: ["m1"],
  goals: [{ title: "G", quote: "q", userMessageId: "m1", proof: { kind: "report" } }],
  allowedCommands: [], ...extra,
});

test("create_task refuses a plan key and a publishes key, and takes the new fields", () => {
  const spec = toolInput("create_task");
  expect(spec.safeParse(createInput()).success).toBe(true);
  expect(spec.safeParse(createInput({ plan: [] })).success).toBe(false);
  expect(spec.safeParse(createInput({ publishes: "l1" })).success).toBe(false);
  expect(spec.safeParse(createInput({ dependsOnTaskId: "t" })).success).toBe(false);
  expect(spec.safeParse(createInput({ afterTaskIds: ["t1"], decisionIds: ["d1"], research: true })).success).toBe(true);
  expect(spec.safeParse(createInput({ research: false })).success).toBe(false);
  expect(spec.safeParse(createInput({ newBranch: { name: "feat/x", from: "main" } })).success).toBe(true);
  expect(spec.safeParse(createInput({ newBranch: { name: "feat/x", extra: 1 } })).success).toBe(false);
});

test("create_task keeps the new-branch and research guidance in its description", () => {
  const d = LEAD_TOOL_SPECS.find((s) => s.name === "create_task")!.description;
  expect(d).toContain("Pass research true");
  expect(d).toContain("Pass newBranch instead of base");
  expect(d).toContain("Backlog items change only through update_backlog.");
});

test("the removed tools are gone", () => {
  const names: string[] = LEAD_TOOL_SPECS.map((s) => s.name);
  for (const gone of ["bind_message", "update_plan", "set_now"]) expect(names).not.toContain(gone);
});

test("a plain question needs two to four options and a recommended index inside them", () => {
  const opt = (label: string) => ({ label, answer: { text: label } });
  const plain = (n: number, recommended: number) => ({
    prompt: "Which one?", options: Array.from({ length: n }, (_, i) => opt(`o${i}`)), recommended,
  });
  expect(LeadPlainQuestionSchema.safeParse(plain(2, 1)).success).toBe(true);
  expect(LeadPlainQuestionSchema.safeParse(plain(4, 3)).success).toBe(true);
  expect(LeadPlainQuestionSchema.safeParse(plain(1, 0)).success).toBe(false);
  expect(LeadPlainQuestionSchema.safeParse(plain(5, 0)).success).toBe(false);
  expect(LeadPlainQuestionSchema.safeParse(plain(2, 3)).success).toBe(false);
  const forward = toolInput("forward_agent_question");
  const wire = (n: number, recommended: number) => ({
    needsYouId: "n",
    plain: { prompt: "p", options: Array.from({ length: n }, (_, i) => ({ label: `o${i}`, answer: { options: [1] } })), recommended },
  });
  expect(forward.safeParse(wire(2, 0)).success).toBe(true);
  expect(forward.safeParse(wire(1, 0)).success).toBe(false);
  expect(forward.safeParse(wire(5, 0)).success).toBe(false);
});

test("history tools parse their bounds and reject unknown keys", () => {
  const history = toolInput("read_agent_history");
  expect(history.safeParse({ workerId: "w" }).success).toBe(true);
  expect(history.safeParse({ workerId: "w", turns: 10, search: "x" }).success).toBe(true);
  expect(history.safeParse({ workerId: "w", turns: 11 }).success).toBe(false);
  expect(history.safeParse({ workerId: "w", turns: 0 }).success).toBe(false);
  expect(history.safeParse({ workerId: "w", extra: 1 }).success).toBe(false);
  const proof = toolInput("read_proof_output");
  expect(proof.safeParse({}).success).toBe(true);
  expect(proof.safeParse({ evidenceId: "e", lines: 200 }).success).toBe(true);
  expect(proof.safeParse({ goalId: "g", lines: 201 }).success).toBe(false);
  expect(proof.safeParse({ goalId: "g", extra: 1 }).success).toBe(false);
});

test("a plan item carries up to twelve decisions, and a re-read file goes on add or change_scope", () => {
  const propose = toolInput("propose_backlog");
  const item = (decisionIds?: string[]) => ({
    title: "T", short: "T", goals: [{ title: "G", quote: "q", userMessageId: "m1", proof: { kind: "report" } }],
    ...(decisionIds ? { decisionIds } : {}),
  });
  const plan = (decisionIds?: string[]) => ({ source: { kind: "chat", userMessageIds: ["m1"] }, intro: "", items: [item(decisionIds)] });
  expect(propose.safeParse(plan()).success).toBe(true);
  expect(propose.safeParse(plan(Array.from({ length: 12 }, (_, i) => `d${i}`))).success).toBe(true);
  expect(propose.safeParse(plan(Array.from({ length: 13 }, (_, i) => `d${i}`))).success).toBe(false);

  const update = toolInput("update_backlog");
  const goals = [{ title: "G", quote: "from the file", proof: { kind: "report" } }];
  const add = { op: "add", title: "T", short: "T", goals, commands: [], why: "asked", fromFile: "TODO.md" };
  expect(update.safeParse({ userMessageId: "m1", quote: "read it again", changes: [add] }).success).toBe(true);
  expect(update.safeParse({ changes: [{ op: "change_scope", taskId: "t", goals, fromFile: "TODO.md", why: "w" }] }).success).toBe(true);
  expect(update.safeParse({ changes: [{ op: "move", taskId: "t", toPosition: 1, why: "w", fromFile: "TODO.md" }] }).success).toBe(false);
});

test("update_backlog may carry no change only when it answers a finish or names the next item", () => {
  const update = toolInput("update_backlog");
  expect(update.safeParse({ finishedTaskId: "t1" }).success).toBe(true);
  expect(update.safeParse({ finishedTaskId: "t1", changes: [] }).success).toBe(true);
  expect(update.safeParse({ nextUpTaskId: "t2" }).success).toBe(true);
  expect(update.safeParse({}).success).toBe(false);
  expect(update.safeParse({ changes: [] }).success).toBe(false);
  expect(update.safeParse({ userMessageId: "m1", quote: "do it now" }).success).toBe(false);
});

test("wake_me bounds its minutes and discriminates on op", () => {
  const wake = toolInput("wake_me");
  const set = (afterMinutes: number) => ({ op: "set", taskId: "t", afterMinutes, note: "usage resets" });
  expect(wake.safeParse(set(5)).success).toBe(true);
  expect(wake.safeParse(set(10_080)).success).toBe(true);
  expect(wake.safeParse(set(4)).success).toBe(false);
  expect(wake.safeParse(set(10_081)).success).toBe(false);
  expect(wake.safeParse({ op: "clear", taskId: "t" }).success).toBe(true);
  expect(wake.safeParse({ op: "clear", taskId: "t", note: "x" }).success).toBe(false);
});

test("answer_agent_question takes option numbers, text or your call, and nothing else", () => {
  const spec = toolInput("answer_agent_question");
  const base = { needsYouId: "n", reason: "settled" };
  expect(spec.safeParse({ ...base, answer: { options: [1, 2] }, basis: { kind: "goal", goalId: "g" } }).success).toBe(true);
  expect(spec.safeParse({ ...base, answer: { yourCall: true } }).success).toBe(true);
  expect(spec.safeParse({ ...base, answer: { options: [0] } }).success).toBe(false);
  expect(spec.safeParse({ ...base, answer: { text: "x" }, basis: { kind: "decision", decisionId: "d", extra: 1 } }).success).toBe(false);
});

test("user actions: create_pr is strict and every new kind parses", () => {
  expect(LeadActionSchema.safeParse({ kind: "create_pr", landingId: "l1" }).success).toBe(true);
  expect(LeadActionSchema.safeParse({ kind: "create_pr", landingId: "l1", extra: 1 }).success).toBe(false);
  for (const a of [
    { kind: "undo_decision", decisionId: "d" },
    { kind: "set_decision_scope", decisionId: "d", scope: "project" },
    { kind: "not_this", userMessageId: "m" },
    { kind: "make_task_from", userMessageId: "m" },
    { kind: "confirm_plan", planId: "p", answers: [{ questionId: "q1", optionId: "a" }] },
    { kind: "get_plan", planId: "p" },
    { kind: "backlog_move", taskId: "t", toPosition: 1 },
    { kind: "backlog_drop", taskId: "t" },
    { kind: "backlog_ok", taskId: "t" },
    { kind: "backlog_keep", taskId: "t" },
    { kind: "suggestion_add", taskId: "t" },
    { kind: "suggestion_dismiss", taskId: "t" },
    { kind: "set_keep_going", on: true },
    { kind: "next_up_not_now", changeSetId: "c" },
    { kind: "answer_needs_you", needsYouId: "n", choice: "take" },
    { kind: "answer_needs_you", needsYouId: "n", choice: "wake_lead" },
    { kind: "answer_needs_you", needsYouId: "n", choice: "answer", plainOptionIndex: 2 },
    { kind: "answer_needs_you", needsYouId: "n", choice: "answer", answers: [{ questionId: "q1", text: "x" }] },
  ]) {
    expect({ a, ok: LeadActionSchema.safeParse(a).success }).toEqual({ a, ok: true });
  }
  expect(LeadActionSchema.safeParse({ kind: "backlog_move", taskId: "t", toPosition: 0 }).success).toBe(false);
  expect(LeadActionSchema.safeParse({ kind: "undo_decision", decisionId: "d", extra: 1 }).success).toBe(false);
});

test("only an owner-typed or owner-picked message authorizes; an answer is a decision source, not a grant", () => {
  expect([...AUTHORIZING_VIA]).toEqual(["chat", "add_to_task", "lead_answer"]);
  for (const via of ["answer", "plan_ok", "create_pr", "hint", "add_goal"] as const) {
    expect(authorizes({ via })).toBe(false);
  }
  expect(authorizes({ via: "lead_answer" })).toBe(true);
  expect(authorizes({ via: "chat", trimmed: true })).toBe(false);
  expect([...DECISION_SOURCE_VIA]).toEqual(["chat", "add_to_task", "answer", "lead_answer"]);
  expect(decisionSource({ via: "answer" })).toBe(true);
  expect(decisionSource({ via: "answer", trimmed: true })).toBe(false);
  for (const via of ["plan_ok", "create_pr", "hint", "add_goal"] as const) expect(decisionSource({ via })).toBe(false);
});

const message = (over: Partial<UserMessage> = {}): UserMessage => ({
  id: "m1", at: 1, text: "t", via: "chat", taskId: "t1", binding: "lead", ...over,
});

test("citesTask reads the primary task and the extra ones", () => {
  const m = message({ alsoTaskIds: ["t2"] });
  expect(citesTask(m, "t1")).toBe(true);
  expect(citesTask(m, "t2")).toBe(true);
  expect(citesTask(m, "t3")).toBe(false);
});

test("uncite promotes an extra task when the primary goes, and unbinds when none is left", () => {
  const shared = message({ alsoTaskIds: ["t2", "t3"] });
  uncite(shared, "t2");
  expect(shared).toMatchObject({ taskId: "t1", alsoTaskIds: ["t3"] });
  uncite(shared, "t1");
  expect(shared).toMatchObject({ taskId: "t3", binding: "lead" });
  expect(shared.alsoTaskIds).toBeUndefined();
  uncite(shared, "t3");
  expect(shared).toMatchObject({ taskId: null, binding: null });
  const lone = message({ taskId: null, binding: null, alsoTaskIds: ["t9"] });
  uncite(lone, "t9");
  expect(lone.alsoTaskIds).toBeUndefined();
});

test("the wire never carries a plan_ok message", () => {
  const wire = LeadUserMessageWire.shape.via.options;
  expect(wire).not.toContain("plan_ok");
  expect(wire).toContain("lead_answer");
  expect(UserMessageSchema.shape.via.options).toContain("plan_ok");
});

test("new store fields round-trip through the schemas", () => {
  const msg = UserMessageSchema.parse({
    ...message({ via: "lead_answer" }),
    triage: { outcome: "follow_up", taskIds: ["t1"], at: 2, assumed: "the login page" },
    alsoTaskIds: ["t2"],
    answerTo: { needsYouId: "n1", question: "Which one?" },
  });
  expect(msg.triage?.outcome).toBe("follow_up");
  expect(msg.answerTo?.needsYouId).toBe("n1");

  const decision = LeadDecisionSchema.parse({
    id: "d1", text: "Use tabs", quote: "use tabs", sourceMessageId: "m1", scope: "task", taskId: "t1",
    scopeBy: "lead", state: "live", at: 3,
  });
  expect(decision.state).toBe("live");
  const landing = LeadLandingSchema.parse({
    id: "l1", branch: "feat/x", from: "main", state: "cutting", proposedAt: 1, remote: null,
  });
  expect(landing.remote).toBeNull();

  const task = LeadTaskSchema.parse({
    id: "t1", title: "T", short: "T", slug: "t", areas: [], state: "queued", order: 0, createdAt: 1, firstMessageId: "m1",
    goals: [], allowedCommands: [], approvedCommands: [], stall: { noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] },
    history: [], safeguards: [], research: true, wake: { dueAt: 10, note: "later", setAt: 1 }, publishes: "l1",
    now: { text: "working", at: 1, by: "worker" }, base: { branch: "main", by: "default", at: 1, landingId: "l1", from: "main" },
    backlog: { source: "user", changes: [] },
  });
  expect(task.afterTaskIds).toEqual([]);
  expect(task.backlog?.handPlaced).toBe(false);
  expect(task.research).toBe(true);
  expect(taskBaseBranch(task)).toBe("main");
  expect(taskBaseBranch({ ...task, integration: { base: "release", state: "merged" } })).toBe("release");
  expect(LeadTaskSchema.safeParse({ ...task, now: { text: "x", at: 1, by: "lead" } }).success).toBe(false);

  const state = LeadStoreStateSchema.parse({
    version: 1, projectId: "p", lead: null, pastLeadSessionIds: [], tasks: [], userMessages: [], approvals: [],
    needsYou: [], workers: [], evidence: [], decisions: [decision], landings: [landing],
  });
  expect(state.backlog).toEqual(emptyLeadBacklog());
  expect(LeadStoreStateSchema.safeParse({ ...state, landings: undefined }).success).toBe(false);
});

test("a needs-you row carries the question state and a held row reports when the Lead read it", () => {
  const row = LeadNeedsYouSchema.parse({
    id: "n1", taskId: "t1", kind: "worker_question", since: 1, waitsOn: "lead", leadSeenAt: 5,
    handedReason: "lead_passed", answeredBy: "lead",
    leadAnswer: { summary: "Use A", reason: "settled", basis: { kind: "your_call" } },
  });
  expect(row.waitsOn).toBe("lead");
  expect(LeadNeedsYouSchema.safeParse({ id: "n", taskId: null, kind: "lead_unavailable", since: 1 }).success).toBe(true);
  expect(LeadNeedsYouSchema.safeParse({ id: "n", taskId: null, kind: "lead_question", since: 1, handedReason: "timeout" }).success).toBe(false);
});

test("send_to_worker takes one to ten goalIds and no empty list", () => {
  const spec = LEAD_TOOL_SPECS.find((s) => s.name === "send_to_worker")!;
  const base = { workerId: "w", text: "hi" };
  expect(spec.input.safeParse(base).success).toBe(true);
  expect(spec.input.safeParse({ ...base, goalIds: ["g"] }).success).toBe(true);
  expect(spec.input.safeParse({ ...base, goalIds: [] }).success).toBe(false);
  expect(spec.input.safeParse({ ...base, goalIds: Array.from({ length: 11 }, (_, i) => `g${i}`) }).success).toBe(false);
  expect(LEAD_ERRORS.NOTHING_TO_MERGE).toBe(409);
});

test("the user's merge and worker-mode actions parse, and a mode outside the three does not", () => {
  expect(LeadActionSchema.safeParse({ kind: "merge_done_task", taskId: "t" }).success).toBe(true);
  expect(LeadActionSchema.safeParse({ kind: "set_worker_mode", mode: "full" }).success).toBe(true);
  expect(LeadActionSchema.safeParse({ kind: "set_worker_mode", mode: "yolo" }).success).toBe(false);
});

test("start_worker's schema carries the worker tool ids as an enum and its description names them", () => {
  const schema = z.toJSONSchema(toolInput("start_worker")) as unknown as { properties: { tool: { enum?: string[] } } };
  expect(schema.properties.tool.enum).toEqual([...leadWorkerTools()]);
  const spec = LEAD_TOOL_SPECS.find((t) => t.name === "start_worker")!;
  for (const id of LEAD_WORKER_TOOLS) expect(spec.description).toContain(id);
  const base = { taskId: "t1", goalIds: ["g1"], name: "Fixer", instruction: "Fix it." };
  expect(toolInput("start_worker").safeParse({ ...base, tool: "claude" }).success).toBe(false);
  expect(toolInput("start_worker").safeParse({ ...base, tool: LEAD_WORKER_TOOLS[0] }).success).toBe(true);
});

test("isReadOnlyLeadTool is true for exactly the six read tools", () => {
  const readOnly = LEAD_TOOL_SPECS.filter((s) => isReadOnlyLeadTool(s.name)).map((s) => s.name);
  expect(readOnly).toEqual(["get_state", "read_file", "list_files", "search", "read_agent_history", "read_proof_output"]);
  expect(isReadOnlyLeadTool("nope")).toBe(false);
});

test("the triage_message and describe_approval descriptions state when to use them", () => {
  const text = (n: string) => LEAD_TOOL_SPECS.find((t) => t.name === n)!.description;
  expect(text("triage_message")).toContain("Use only for a follow-up to a task");
  expect(text("triage_message")).toContain("recorded as discussion when your turn ends");
  expect(text("describe_approval")).toContain("Only for an approval Antgrid asked you to describe.");
});
