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
  LeadApprovalSchema,
  LeadDecisionSchema,
  LeadNeedsYouSchema,
  LeadUserMessageWire,
  DriverWorkerProfileSchema,
  EVIDENCE_CHUNK_BYTES,
  EVIDENCE_EXTENSIONS,
  EVIDENCE_FILE_MAX_BYTES,
  EVIDENCE_PER_GOAL_MAX,
  EVIDENCE_TASK_MAX_BYTES,
  LeadEvidenceSchema,
  LeadGoalSchema,
  LeadTodoLinkSchema,
  LeadTodosStateSchema,
  TodosPlanSchema,
  type LeadSessionLaunch,
  LeadPlainQuestionSchema,
  LeadStoreStateSchema,
  LeadTaskSchema,
  LeadWorkerSchema,
  UserMessageSchema,
  emptyLeadTodos,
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
    lead: { sessionId, tool: "claude-code", concurrency: 3, workerMode: "auto", cleanupAfterDays: 7, status, openedAt: 1 },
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
    "get_state", "read_file", "list_files", "search", "read_agent_history", "create_task",
    "triage_message", "add_goal", "replace_goal", "change_task", "record_decision", "drop_decision", "ask_user",
    "withdraw_question", "propose_todos", "update_todos", "start_items", "start_task", "wake_me", "start_worker",
    "send_to_worker", "stop_worker", "restart_worker", "answer_agent_question", "forward_agent_question",
    "mark_goal_done",
  ]);
  const areas = (from: number, to: number) => LEAD_TOOL_SPECS.slice(from, to).map((s) => s.area);
  expect(new Set(areas(0, 5))).toEqual(new Set(["read"]));
  expect(new Set(areas(5, 19))).toEqual(new Set(["tasks"]));
  expect(new Set(areas(19, 25))).toEqual(new Set(["workers"]));
  expect(new Set(areas(25, 26))).toEqual(new Set(["proof"]));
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
    goals: [{ title: "G", quote: "q", userMessageId: "m1", proof: { kind: "report" }, expects: "the commit" }],
    base,
  });
  const good = { branch: "release", quote: "merge into release", userMessageId: "m1" };
  expect(toolInput("create_task").safeParse(input(good)).success).toBe(true);
  expect(toolInput("create_task").safeParse(input({ ...good, extra: 1 })).success).toBe(false);
});

test("start_worker no longer takes a base branch", () => {
  const ok = { taskId: "t", tool: "codex", name: "w", instruction: "go" };
  expect(toolInput("start_worker").safeParse(ok).success).toBe(true);
  expect(toolInput("start_worker").safeParse({ ...ok, goalIds: ["g"] }).success).toBe(false);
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
  expect(isReportOnly({ goals: [g("report"), g("merge", "dropped")] })).toBe(true);
  expect(isReportOnly({ goals: [g("report"), g("merge")] })).toBe(false);
});

test("a worker in control must say how the user took over", () => {
  const worker = {
    sessionId: "s", taskId: "t", tool: "codex", name: "w", branch: null, checkoutKind: "project",
    startedAt: 1, wantRunning: true,
    profile: { checkoutPath: "/c", gitRoots: { common: "/g", worktreeId: "w", branchFamily: "f" } },
  };
  expect(LeadWorkerSchema.safeParse({ ...worker, inControl: { since: 2 } }).success).toBe(false);
  expect(LeadWorkerSchema.safeParse({ ...worker, inControl: { since: 2, via: "typed" } }).success).toBe(true);
});

const createInput = (extra: Record<string, unknown> = {}) => ({
  title: "T", short: "T", areas: [], userMessageIds: ["m1"],
  goals: [{ title: "G", quote: "q", userMessageId: "m1", proof: { kind: "report" }, expects: "the commit" }],
  ...extra,
});

test("create_task refuses a plan key, a research flag and a goal without expects", () => {
  const spec = toolInput("create_task");
  expect(spec.safeParse(createInput()).success).toBe(true);
  expect(spec.safeParse(createInput({ plan: [] })).success).toBe(false);
  expect(spec.safeParse(createInput({ dependsOnTaskId: "t" })).success).toBe(false);
  expect(spec.safeParse(createInput({ afterTaskIds: ["t1"], decisionIds: ["d1"] })).success).toBe(true);
  expect(spec.safeParse(createInput({ research: true })).success).toBe(false);
  expect(spec.safeParse(createInput({ allowedCommands: [] })).success).toBe(false);
  expect(spec.safeParse(createInput({ goals: [{ title: "G", quote: "q", userMessageId: "m1", proof: { kind: "report" } }] })).success).toBe(false);
  expect(spec.safeParse(createInput({ newBranch: { name: "feat/x", from: "main" } })).success).toBe(true);
  expect(spec.safeParse(createInput({ newBranch: { name: "feat/x", extra: 1 } })).success).toBe(false);
});

test("create_task keeps the new-branch guidance in its description", () => {
  const d = LEAD_TOOL_SPECS.find((s) => s.name === "create_task")!.description;
  expect(d).toContain("newBranch asks for a new branch of exactly that name");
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
});

test("an approval parses as a Lead's own prompt with no task, and a stored row with a task still parses", () => {
  const row = { id: "a1", command: "git push", hard: false, createdAt: 1, state: "open" };
  expect(LeadApprovalSchema.safeParse({ ...row, taskId: null, kind: "lead_prompt", workerId: "lead-session" }).success).toBe(true);
  expect(LeadApprovalSchema.safeParse({ ...row, taskId: "t1", kind: "worker_prompt" }).success).toBe(true);
  expect(LeadApprovalSchema.safeParse({ ...row, taskId: "t1", kind: "hard_line" }).success).toBe(true);
  expect(LeadApprovalSchema.safeParse({ ...row, kind: "worker_prompt" }).success).toBe(false);
});

test("a plan item carries up to twelve decisions, and a re-read file goes on add or change_scope", () => {
  const propose = toolInput("propose_todos");
  const item = (decisionIds?: string[]) => ({
    title: "T", short: "T", goals: [{ title: "G", quote: "q", userMessageId: "m1", proof: { kind: "report" }, expects: "the commit" }],
    ...(decisionIds ? { decisionIds } : {}),
  });
  const plan = (decisionIds?: string[]) => ({ source: { kind: "chat", userMessageIds: ["m1"] }, intro: "", items: [item(decisionIds)] });
  expect(propose.safeParse(plan()).success).toBe(true);
  expect(propose.safeParse(plan(Array.from({ length: 12 }, (_, i) => `d${i}`))).success).toBe(true);
  expect(propose.safeParse(plan(Array.from({ length: 13 }, (_, i) => `d${i}`))).success).toBe(false);

  const update = toolInput("update_todos");
  const goals = [{ title: "G", quote: "from the file", proof: { kind: "report" }, expects: "the commit" }];
  const add = { op: "add", title: "T", short: "T", goals, why: "asked", fromFile: "TODO.md" };
  expect(update.safeParse({ userMessageId: "m1", quote: "read it again", changes: [add] }).success).toBe(true);
  expect(update.safeParse({ changes: [{ op: "change_scope", taskId: "t", goals, fromFile: "TODO.md", why: "w" }] }).success).toBe(true);
  expect(update.safeParse({ changes: [{ op: "move", taskId: "t", toPosition: 1, why: "w", fromFile: "TODO.md" }] }).success).toBe(false);
});

test("update_todos may carry no change only when it answers a finish or names the next item", () => {
  const update = toolInput("update_todos");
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

test("user actions: every kind parses and the retired buttons do not", () => {
  expect(LeadActionSchema.safeParse({ kind: "create_pr", landingId: "l1" }).success).toBe(false);
  expect(LeadActionSchema.safeParse({ kind: "merge_done_task", taskId: "t" }).success).toBe(false);
  expect(LeadActionSchema.safeParse({ kind: "get_evidence", evidenceId: "e" }).success).toBe(false);
  for (const a of [
    { kind: "undo_decision", decisionId: "d" },
    { kind: "set_decision_scope", decisionId: "d", scope: "project" },
    { kind: "not_this", userMessageId: "m" },
    { kind: "make_task_from", userMessageId: "m" },
    { kind: "confirm_plan", planId: "p", answers: [{ questionId: "q1", optionId: "a" }] },
    { kind: "get_plan", planId: "p" },
    { kind: "todo_move", taskId: "t", toPosition: 1 },
    { kind: "todo_drop", taskId: "t" },
    { kind: "todo_ok", taskId: "t" },
    { kind: "todo_keep", taskId: "t" },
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
  expect(LeadActionSchema.safeParse({ kind: "todo_move", taskId: "t", toPosition: 0 }).success).toBe(false);
  expect(LeadActionSchema.safeParse({ kind: "undo_decision", decisionId: "d", extra: 1 }).success).toBe(false);
});

test("only an owner-typed or owner-picked message authorizes; an answer is a decision source, not a grant", () => {
  expect([...AUTHORIZING_VIA]).toEqual(["chat", "add_to_task", "lead_answer"]);
  for (const via of ["answer", "plan_ok", "hint", "add_goal"] as const) {
    expect(authorizes({ via })).toBe(false);
  }
  expect(authorizes({ via: "lead_answer" })).toBe(true);
  expect(authorizes({ via: "chat", trimmed: true })).toBe(false);
  expect([...DECISION_SOURCE_VIA]).toEqual(["chat", "add_to_task", "answer", "lead_answer"]);
  expect(decisionSource({ via: "answer" })).toBe(true);
  expect(decisionSource({ via: "answer", trimmed: true })).toBe(false);
  for (const via of ["plan_ok", "hint", "add_goal"] as const) expect(decisionSource({ via })).toBe(false);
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

  const task = LeadTaskSchema.parse({
    id: "t1", title: "T", short: "T", slug: "t", areas: [], state: "queued", order: 0, createdAt: 1, firstMessageId: "m1",
    goals: [], stall: { noProgressTurnEnds: 0, recentProgressKeys: [] },
    history: [], safeguards: [], wake: { dueAt: 10, note: "later", setAt: 1 },
    now: { text: "working", at: 1, by: "worker" }, base: { branch: "main", by: "default", at: 1 },
    todos: { source: "user", changes: [] },
  });
  expect(task.afterTaskIds).toEqual([]);
  expect(task.todos?.handPlaced).toBe(false);
  expect(taskBaseBranch(task)).toBe("main");
  expect(LeadTaskSchema.safeParse({ ...task, now: { text: "x", at: 1, by: "lead" } }).success).toBe(false);

  const state = LeadStoreStateSchema.parse({
    version: 1, projectId: "p", lead: null, pastLeadSessionIds: [], tasks: [], userMessages: [], approvals: [],
    needsYou: [], workers: [], decisions: [decision],
  });
  expect(state.todos).toEqual(emptyLeadTodos());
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

test("send_to_worker takes text for one agent and no goal list", () => {
  const spec = LEAD_TOOL_SPECS.find((s) => s.name === "send_to_worker")!;
  const base = { workerId: "w", text: "hi" };
  expect(spec.input.safeParse(base).success).toBe(true);
  expect(spec.input.safeParse({ ...base, goalIds: ["g"] }).success).toBe(false);
});

test("the worker-mode action parses, and a mode outside the three does not", () => {
  expect(LeadActionSchema.safeParse({ kind: "set_worker_mode", mode: "full" }).success).toBe(true);
  expect(LeadActionSchema.safeParse({ kind: "set_worker_mode", mode: "yolo" }).success).toBe(false);
});

test("start_worker's schema carries the worker tool ids as an enum and its description names them", () => {
  const schema = z.toJSONSchema(toolInput("start_worker")) as unknown as { properties: { tool: { enum?: string[] } } };
  expect(schema.properties.tool.enum).toEqual([...leadWorkerTools()]);
  const spec = LEAD_TOOL_SPECS.find((t) => t.name === "start_worker")!;
  for (const id of LEAD_WORKER_TOOLS) expect(spec.description).toContain(id);
  const base = { taskId: "t1", name: "Fixer", instruction: "Fix it." };
  expect(toolInput("start_worker").safeParse({ ...base, tool: "claude" }).success).toBe(false);
  expect(toolInput("start_worker").safeParse({ ...base, tool: LEAD_WORKER_TOOLS[0] }).success).toBe(true);
});

test("isReadOnlyLeadTool is true for exactly the read tools", () => {
  const readOnly = LEAD_TOOL_SPECS.filter((s) => isReadOnlyLeadTool(s.name)).map((s) => s.name);
  expect(readOnly).toEqual(["get_state", "read_file", "list_files", "search", "read_agent_history"]);
  expect(isReadOnlyLeadTool("nope")).toBe(false);
});

// Two copies of a rule drift apart, and the tool list has a size budget.
test("a goal field's own description is the only place its rule is stated", () => {
  for (const name of ["create_task", "add_goal", "replace_goal"]) {
    const spec = LEAD_TOOL_SPECS.find((s) => s.name === name)!;
    const fields = JSON.stringify(z.toJSONSchema(spec.input as z.ZodType));
    for (const rule of ["What the agent's report must show.", "only if the user asked for one."]) expect(fields).toContain(rule);
    expect(spec.description).not.toMatch(/report must show|needsEvidence/);
  }
});

test("the triage_message description states what it files", () => {
  const text = (n: string) => LEAD_TOOL_SPECS.find((t) => t.name === n)!.description;
  expect(text("triage_message")).toContain("Files a user message as a follow-up to a task");
  expect(text("triage_message")).toContain("recorded as discussion when your turn ends");
  expect(LEAD_TOOL_SPECS.some((t) => t.name === ("describe_approval" as string))).toBe(false);
});

test("get_answer is a user action that names a task and nothing else", () => {
  expect(LEAD_ERRORS.ANSWER_NOT_FOUND).toBe(404);
  expect(LeadActionSchema.safeParse({ kind: "get_answer", taskId: "t" }).success).toBe(true);
  expect(LeadActionSchema.safeParse({ kind: "get_answer", taskId: "t", path: "/etc/passwd" }).success).toBe(false);
  expect(LeadActionSchema.safeParse({ kind: "get_answer" }).success).toBe(false);
});

test("the evidence and no-branch contract: codes, limits and extensions", () => {
  expect(LEAD_ERRORS).toMatchObject({
    EVIDENCE_REQUIRED: 422, EVIDENCE_NOT_IN_REPORT: 422, EVIDENCE_NOT_ALLOWED: 403,
    EVIDENCE_NOT_FOUND: 404, EVIDENCE_TOO_LARGE: 413, NO_BRANCH_TASK: 422,
  });
  expect(EVIDENCE_FILE_MAX_BYTES).toBe(10 * 1024 * 1024);
  expect(EVIDENCE_TASK_MAX_BYTES).toBe(50 * 1024 * 1024);
  expect(EVIDENCE_PER_GOAL_MAX).toBe(5);
  expect(EVIDENCE_CHUNK_BYTES).toBe(256 * 1024);
  expect(EVIDENCE_EXTENSIONS).toContain(".png");
  expect(EVIDENCE_EXTENSIONS.every((e) => e === e.toLowerCase() && e.startsWith("."))).toBe(true);
});

test("a tracker link is https, has a host and carries no credentials", () => {
  const ok = (url: string) => LeadTodoLinkSchema.safeParse({ url }).success;
  expect(ok("https://github.com/o/r/issues/3")).toBe(true);
  expect(ok("http://github.com/o/r/issues/3")).toBe(false);
  expect(ok("https://user:pw@github.com/x")).toBe(false);
  expect(ok("https://user@github.com/x")).toBe(false);
  expect(ok("not a url")).toBe(false);
  expect(ok("javascript:alert(1)")).toBe(false);
  expect(LeadTodoLinkSchema.safeParse({ url: `https://a.test/${"x".repeat(500)}` }).success).toBe(false);
});

test("a plan imported from a tracker stores a url import, and an import names exactly one of path and url", () => {
  const imports = (list: unknown[]) => LeadTodosStateSchema.safeParse({ ...emptyLeadTodos(), imports: list });
  expect(imports([{ url: "https://a.test/1", at: 1, planId: "p" }]).success).toBe(true);
  expect(imports([{ path: "TODO.md", at: 1, planId: "p" }]).success).toBe(true);
  expect(imports([{ at: 1, planId: "p" }]).success).toBe(false);
  expect(imports([{ path: "a", url: "https://a.test/1", at: 1, planId: "p" }]).success).toBe(false);
  const plan = TodosPlanSchema.shape.source.safeParse({ kind: "tracker", name: "GitHub Issues" });
  expect(plan.success).toBe(true);
  expect(TodosPlanSchema.shape.source.safeParse({ kind: "tracker", name: "" }).success).toBe(false);
});

test("goals take needsEvidence only as true, and keep at most five evidence files", () => {
  const base = {
    id: "g", title: "t", ref: "r", quote: "q", sourceMessageId: "m", addedAt: 1, addedAfterStart: false,
    dependsOn: [], proof: { kind: "report" }, state: "open", expects: "e",
  };
  const ev = (i: number) => ({ id: `abcdef0${i}`, name: "a.log", cited: "out/a.log", bytes: 1, mediaType: "text/plain", at: 1 });
  expect(LeadGoalSchema.safeParse({ ...base, needsEvidence: true }).success).toBe(true);
  expect(LeadGoalSchema.safeParse({ ...base, needsEvidence: false }).success).toBe(false);
  expect(LeadGoalSchema.safeParse({ ...base, evidence: [1, 2, 3, 4, 5].map(ev) }).success).toBe(true);
  expect(LeadGoalSchema.safeParse({ ...base, evidence: [1, 2, 3, 4, 5, 6].map(ev) }).success).toBe(false);
  expect(LeadEvidenceSchema.safeParse({ ...ev(1), id: "short" }).success).toBe(false);
});

test("a worker profile may omit git roots, and a lead launch may omit the branch", () => {
  expect(DriverWorkerProfileSchema.safeParse({ checkoutPath: "C:/p" }).success).toBe(true);
  expect(
    DriverWorkerProfileSchema.safeParse({ checkoutPath: "C:/p", gitRoots: { common: "a", worktreeId: "b", branchFamily: "c" } }).success,
  ).toBe(true);
  const launch: LeadSessionLaunch = { leadWorker: { taskId: "t" } };
  expect(launch.leadWorker?.branch).toBeUndefined();
});

test("the task tools accept the new fields and refuse a false needsEvidence or noBranch", () => {
  const spec = (n: string) => LEAD_TOOL_SPECS.find((t) => t.name === n)!.input as z.ZodType;
  const goalIn = {
    title: "Repro", quote: "reproduce it", userMessageId: "m1", proof: { kind: "report" }, expects: "the log shows it",
  };
  const create = {
    title: "Repro", short: "Repro", areas: [], userMessageIds: ["m1"], goals: [{ ...goalIn, needsEvidence: true }], noBranch: true,
  };
  expect(spec("create_task").safeParse(create).success).toBe(true);
  expect(spec("create_task").safeParse({ ...create, noBranch: false }).success).toBe(false);
  expect(spec("create_task").safeParse({ ...create, goals: [{ ...goalIn, needsEvidence: false }] }).success).toBe(false);
  expect(spec("add_goal").safeParse({ taskId: "t", ...goalIn, needsEvidence: true }).success).toBe(true);
  expect(spec("replace_goal").safeParse({ goalId: "g", ...goalIn, needsEvidence: true }).success).toBe(true);
  expect(spec("mark_goal_done").safeParse({ goalId: "g", summary: "ok", evidence: ["out/a.log"] }).success).toBe(true);
  expect(spec("mark_goal_done").safeParse({ goalId: "g", summary: "ok", evidence: Array(6).fill("a.log") }).success).toBe(false);
});

test("propose_todos and update_todos take tracker sources and links", () => {
  const spec = (n: string) => LEAD_TOOL_SPECS.find((t) => t.name === n)!.input as z.ZodType;
  const link = { url: "https://github.com/o/r/issues/7", label: "o/r#7" };
  const item = {
    title: "Fix crash", short: "Crash", link,
    goals: [{ title: "Fix", quote: "it crashes", proof: { kind: "report" }, expects: "test passes", needsEvidence: true }],
  };
  const propose = {
    source: { kind: "tracker", name: "GitHub Issues" }, askedBy: "m1", askedQuote: "import my issues", intro: "", items: [item],
  };
  expect(spec("propose_todos").safeParse(propose).success).toBe(true);
  expect(spec("propose_todos").safeParse({ ...propose, askedQuote: "ab" }).success).toBe(false);
  expect(spec("propose_todos").safeParse({ ...propose, items: [{ ...item, link: { url: "http://x.test/1" } }] }).success).toBe(false);
  const add = { op: "add", title: "Fix", short: "Fix", goals: item.goals, link, why: "asked" };
  expect(spec("update_todos").safeParse({ changes: [add] }).success).toBe(true);
  expect(spec("update_todos").safeParse({ changes: [{ op: "change_scope", taskId: "t", link, why: "w" }] }).success).toBe(true);
});

test("the tool descriptions state the no-branch and evidence rules", () => {
  const text = (n: string) => LEAD_TOOL_SPECS.find((t) => t.name === n)!.description;
  expect(text("create_task")).toContain("noBranch");
  expect(text("create_task")).toContain("must change nothing");
  expect(text("create_task")).toContain("takes no base, newBranch, merge goal or pull request goal");
  expect(text("mark_goal_done")).toContain("needsEvidence");
  expect(text("mark_goal_done")).toContain("On a task without a branch, the whole report the citation is in is kept, and it is what the user reads as the answer.");
  expect(text("propose_todos")).toContain("tracker");
});

test("the input limits sentence still renders for every tool", () => {
  for (const spec of LEAD_TOOL_SPECS) {
    expect(() => z.toJSONSchema(spec.input as z.ZodType)).not.toThrow();
  }
});

test("get_evidence is a user action with an optional offset", () => {
  const ok = LeadActionSchema.safeParse({ kind: "get_evidence", taskId: "t", goalId: "g", evidenceId: "abcdef01" });
  expect(ok.success).toBe(true);
  expect(LeadActionSchema.safeParse({ kind: "get_evidence", taskId: "t", goalId: "g", evidenceId: "abcdef01", offset: 262144 }).success).toBe(true);
  expect(LeadActionSchema.safeParse({ kind: "get_evidence", taskId: "t", goalId: "g", evidenceId: "abcdef01", offset: -1 }).success).toBe(false);
  expect(LeadActionSchema.safeParse({ kind: "get_evidence", taskId: "t", goalId: "g", evidenceId: "ab" }).success).toBe(false);
  expect(LeadActionSchema.safeParse({ kind: "get_evidence", taskId: "t", goalId: "g", evidenceId: "abcdef01", path: "/etc/passwd" }).success).toBe(false);
});

test("change_task pause can declare the task it waits for, and no other op can", () => {
  const spec = LEAD_TOOL_SPECS.find((t) => t.name === "change_task")!;
  expect(spec.input.safeParse({ taskId: "t", op: "pause", waitingOnTaskId: "u", waitingOn: "needs u" }).success).toBe(true);
  expect(spec.input.safeParse({ taskId: "t", op: "resume", waitingOnTaskId: "u" }).success).toBe(false);
  expect(spec.description).toContain("waitingOnTaskId");
});

test("a stored Lead reads a missing cleanup period as 7 and keeps null", () => {
  const lead = LeadStoreStateSchema.shape.lead.unwrap();
  const base = { sessionId: "s", tool: "claude-code", concurrency: 1, status: "running", openedAt: 1 };
  expect(lead.parse(base).cleanupAfterDays).toBe(7);
  expect(lead.parse({ ...base, cleanupAfterDays: null }).cleanupAfterDays).toBeNull();
  expect(lead.parse({ ...base, cleanupAfterDays: 3 }).cleanupAfterDays).toBe(3);
  expect(lead.safeParse({ ...base, cleanupAfterDays: 5 }).success).toBe(false);
});

test("the period action takes the new values and an older app's 7, and nothing else", () => {
  const ok = (days: unknown) => LeadRequestWire.safeParse({ requestId: "r", action: { kind: "set_cleanup_after", days } }).success;
  for (const days of [1, 3, 5, 7, null]) expect(ok(days)).toBe(true);
  for (const days of [0, 2, 6, 30, "5", undefined]) expect(ok(days)).toBe(false);
});
