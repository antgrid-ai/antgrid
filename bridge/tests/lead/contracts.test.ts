import { expect, test } from "bun:test";
import { z } from "zod";
import {
  isCurrentLead,
  isReportOnly,
  LeadActionSchema,
  LeadWorkerSchema,
  isLeadRow,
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
    lead: { sessionId, tool: "claude-code", concurrency: 3, status, openedAt: 1 },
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
    "get_state", "read_file", "list_files", "search", "create_task", "bind_message", "add_goal", "update_plan",
    "set_now", "change_task", "start_worker", "send_to_worker", "stop_worker", "restart_worker", "run_proof",
    "mark_goal_done", "integrate", "request_approval", "describe_approval", "suggest_hint",
  ]);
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
    allowedCommands: [], plan: [], base,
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
