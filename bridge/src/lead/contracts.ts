// The Lead's shared vocabulary: persisted shapes, wire shapes, tool specs, error
// codes and constants. Everything else under `lead/` and the Lead's protocol
// frames import from here, so this file is a leaf: schemas and pure helpers only.
// It must never import `protocol.ts`, which imports it.

import { z } from "zod";
import type { DriverWorkerProfile as AgentsDriverWorkerProfile } from "antgrid-agents/contracts";
import { AGENTS } from "antgrid-agents/builtins";
import type { GitRun } from "../git-spawn";
import { MAX_LINE_CHARS } from "../safety/reply-shape";
import { runGit } from "../worktrees/project-resolver";
import { MAX_DELIVERY_CHARS } from "../session-bus/delivery";

// ---------------------------------------------------------------------------
// Error codes
// ---------------------------------------------------------------------------

export const LEAD_ERRORS = {
  // caller / binding
  NOT_THE_LEAD: 403,
  LEAD_DISABLED: 503,
  LEAD_NOT_OPEN: 409,
  LEAD_ALREADY_OPEN: 409,
  LEAD_NOT_CAPABLE: 422,
  LEAD_VENDOR_UNKNOWN: 422,
  LEAD_CONFIG_UNREADABLE: 503,
  LEAD_CONFIG_CONFLICT: 409,
  LEAD_SANDBOX_NOT_READ_ONLY: 503,
  LEAD_STORE_UNREADABLE: 503,
  LEAD_ROW_LOCKED: 403,
  LEAD_USE_SAY: 403,
  LEAD_WORKER_GATED: 403,
  LEAD_OWNED_CALLER: 403,
  LEAD_REMOTE_PROMPT: 403,
  // arguments / state
  INVALID_ARGUMENT: 400,
  UNKNOWN_TASK: 404,
  UNKNOWN_GOAL: 404,
  UNKNOWN_WORKER: 404,
  UNKNOWN_APPROVAL: 404,
  UNKNOWN_MESSAGE: 404,
  BASE_NOT_FOUND: 404,
  PATH_NOT_ALLOWED: 403,
  PATH_NOT_FOUND: 404,
  TASK_NOT_DRAFT: 409,
  TASK_NOT_ACTIVE: 409,
  TASK_FINISHED: 409,
  TASK_NOT_FINISHED: 409,
  TASK_BUSY: 409,
  TASK_FULL: 409,
  GOAL_FINISHED: 409,
  QUOTE_NOT_FOUND: 422,
  MESSAGE_NOT_BOUND: 422,
  COMMAND_NOT_SINGLE_LINE: 422,
  APPROVE_ONCE_ONLY: 409,
  ALREADY_ANSWERED: 409,
  ANSWER_IS_OPTION_NUMBER: 422,
  CONCURRENCY_LIMIT: 409,
  WORKER_LIMIT: 409,
  TOOL_NOT_WORKER_CAPABLE: 422,
  WORKER_BUSY_USER: 409,
  WORKER_RUNNING: 409,
  QUEUE_FULL: 429,
  // gate refusals; returned to the Lead, never thrown to the app
  REPLY_SHAPE: 422,
  HARD_FLOOR: 403,
  RUNAWAY: 429,
  TASK_HELD: 409,
  WORKER_GONE: 410,
  WORKER_FAILED: 409,
  // proof / integrate
  PROOF_MISSING: 422,
  PROOF_STALE: 409,
  CITATION_NOT_FOUND: 422,
  MERGE_GOAL_BRIDGE_OWNED: 409,
  GOALS_OPEN: 409,
  BRANCH_BEHIND_BASE: 409,
  UNMERGED_WORKER_BRANCHES: 409,
  BASE_CHECKED_OUT_ELSEWHERE: 409,
  BASE_REQUIRED: 409,
  BASE_DIRTY: 409,
  BASE_MOVED: 409,
  NOT_FAST_FORWARD: 409,
  INTEGRATE_FAILED: 500,
  INTERRUPTED: 409,
  GIT_SETTINGS_CHANGED: 409,
  NEEDS_CONFIRM: 409,
  INTERNAL: 500,
} as const;
export type LeadErrorCode = keyof typeof LEAD_ERRORS;

/** Thrown by commands and caught at the one choke point; `message` is written
 *  for the Lead agent, which reads it as a tool result, so it says what to do
 *  next. The app never shows it and maps `code` instead. */
export class LeadRefusal extends Error {
  constructor(
    readonly code: LeadErrorCode,
    message: string,
    readonly detail?: Record<string, unknown>,
  ) {
    super(message);
    this.name = "LeadRefusal";
  }
}

// ---------------------------------------------------------------------------
// Constants
// ---------------------------------------------------------------------------

export const LEAD_STORE_VERSION = 1;
export const DEFAULT_CONCURRENCY = 3;
export const CONCURRENCY_CHOICES = [1, 2, 3, 4, 5] as const;
export const MAX_WORKERS_PER_TASK = 4;
export const MAX_WORKERS_PER_LEAD = 8;
export const STALL_TURN_ENDS = 3;
export const RUNAWAY_LINES = 8;
export const RUNAWAY_WINDOW_MS = 120_000;
export const RUNAWAY_REPEAT_WINDOW = 4;
export const VIEW_LEASE_TTL_MS = 90_000;
export const VIEW_LEASE_REFRESH_MS = 60_000;
export const STATE_COALESCE_MS = 250;
export const PROOF_TIMEOUT_MS = 20 * 60_000;
export const PROOF_TAIL_CHARS = 4_000;
export const REPORT_TAIL_CHARS = 4_000;
export const NOW_TEXT_MAX = 80;
export const TITLE_MAX = 60;
export const SHORT_TITLE_MAX = 16;
export const GOAL_REF_MAX = 24;
export const USER_MESSAGE_PREVIEW_MAX = 200;
export const PLAN_STEP_MAX = 120;
export const MAX_PLAN_STEPS = 60;
export const PROGRESS_KEY_MEMORY = 2 * STALL_TURN_ENDS;
export const STORE_READ_RETRIES = 3;
export const STORE_READ_RETRY_MS = 50;
export const STORE_WRITE_RETRY_MS = 5_000;
export const STORE_WRITE_WARN_MS = 50;
export const STORE_WRITE_WARN_BYTES = 256 * 1024;
export const ACTIVITY_PERSIST_MS = 60_000;
export const DONE_AUTO_CLOSE_MS = 7 * 86_400_000;
export const OUTBOX_WORKER_CAP = 8;
export const OUTBOX_LEAD_CAP = 64;
export const REQUEST_REPLAY_TTL_MS = 10 * 60_000;
export const REQUEST_REPLAY_MAX = 512;
export const LEAD_STATE_MAX_BYTES = 64 * 1024;
export const TASK_WIRE_TARGET_BYTES = 2_048;
export const AUTO_CLOSE_CHECK_MS = 3_600_000;
export const READ_FILE_MAX_LINES = 2_000;
export const READ_FILE_MAX_BYTES = 256 * 1024;
export const SEARCH_MAX_MATCHES = 200;
export const LIST_FILES_MAX = 2_000;
export const INDEX_LOCK_RETRY_MS = [250, 1_000, 4_000] as const;
export const SLUG_MAX = 24;
export const AREA_MAX = 16;
export const MAX_AREAS = 4;
/** Equal to the delivery cap on purpose: a user's text must fit one delivery. */
export const USER_TEXT_MAX = MAX_DELIVERY_CHARS;
/** An alias of the shared reply cap, not a second value. */
export const LEAD_LINE_MAX = MAX_LINE_CHARS;
export const MAX_TASKS_STORED = 200;
export const MAX_WORKERS_STORED = 200;
export const MAX_FINISHED_TASKS_KEPT = 100;
export const MAX_GOALS_PER_TASK = 30;
export const MAX_HISTORY_PER_TASK = 200;
export const MAX_SAFEGUARDS_PER_TASK = 50;
export const MAX_USER_MESSAGES = 500;
export const USER_TEXT_BUDGET = 512_000;
export const MAX_PAST_LEAD_SESSIONS = 20;
export const MAX_APPROVALS_KEPT = 200;
export const MAX_NEEDS_YOU_KEPT = 200;
export const MAX_EVIDENCE_KEPT = 500;
export const MAX_ALLOWED_COMMANDS = 20;
export const COMMAND_MAX = 500;

// ---------------------------------------------------------------------------
// Primitives
// ---------------------------------------------------------------------------

export const Id = z.string().min(1).max(64);
export const Ms = z.number().int().nonnegative();
export const Cmd = z.string().min(1).max(COMMAND_MAX);

// ---------------------------------------------------------------------------
// Goals, plan, commands, user messages
// ---------------------------------------------------------------------------

export const EvidenceRefSchema = z.object({ evidenceId: Id });

export const ProofSpecSchema = z.discriminatedUnion("kind", [
  z.object({ kind: z.literal("commands"), commands: z.array(Cmd).min(1).max(5) }),
  z.object({ kind: z.literal("merge") }),
  z.object({ kind: z.literal("report") }),
]);
export type ProofSpec = z.infer<typeof ProofSpecSchema>;

export const GoalStateSchema = z.enum(["open", "active", "done", "dropped"]);

export const LeadGoalSchema = z.object({
  id: Id,
  title: z.string().min(1).max(TITLE_MAX),
  ref: z.string().min(1).max(GOAL_REF_MAX),
  quote: z.string().min(1).max(500),
  sourceMessageId: Id,
  addedAt: Ms,
  addedAfterStart: z.boolean(),
  dependsOn: z.array(Id).max(10),
  proof: ProofSpecSchema,
  state: GoalStateSchema,
  doneAt: Ms.optional(),
  proofLine: z.string().max(120).optional(),
  evidence: z.array(EvidenceRefSchema).max(10),
  citation: z.string().max(2_000).optional(),
  waived: z.boolean().optional(),
  reopenedAt: Ms.optional(),
  proofRun: z.object({ runId: Id, startedAt: Ms }).optional(),
});
export type LeadGoal = z.infer<typeof LeadGoalSchema>;

export const AllowedCommandSchema = z.object({ command: Cmd, sourceMessageId: Id, at: Ms });

export const PlanStepSchema = z.object({
  goalId: Id,
  text: z.string().min(1).max(PLAN_STEP_MAX),
  state: z.enum(["next", "now", "done"]),
});
export const LeadPlanSchema = z.object({
  steps: z.array(PlanStepSchema).max(MAX_PLAN_STEPS),
});

export const UserMessageSchema = z.object({
  id: Id,
  at: Ms,
  text: z.string().min(1).max(USER_TEXT_MAX),
  via: z.enum(["chat", "add_to_task", "hint", "add_goal"]),
  taskId: Id.nullable(),
  binding: z.enum(["explicit", "lead", "user_rebind"]).nullable(),
  /** Cut to the preview length to stay inside the store budget; such a row
   *  never authorizes and is never a quote source. */
  trimmed: z.boolean().optional(),
});
export type UserMessage = z.infer<typeof UserMessageSchema>;

/** A hint is pre-filled with Lead text and a goal title is an outcome, so only
 *  text the user typed from a blank field may widen what workers are allowed. */
export const AUTHORIZING_VIA = ["chat", "add_to_task"] as const;
export function authorizes(m: Pick<UserMessage, "trimmed" | "via">): boolean {
  return !m.trimmed && (AUTHORIZING_VIA as readonly string[]).includes(m.via);
}

// ---------------------------------------------------------------------------
// Approvals, evidence, needs-you, stall, safeguards
// ---------------------------------------------------------------------------

export const LeadApprovalSchema = z.object({
  id: Id,
  taskId: Id,
  goalId: Id.optional(),
  kind: z.enum(["worker_prompt", "hard_line", "lead_request"]),
  command: Cmd,
  commandExact: z.boolean(),
  hard: z.boolean(),
  risk: z.string().max(200).optional(),
  question: z.string().max(120).optional(),
  touches: z.string().max(80).optional(),
  blocksText: z.string().max(60).optional(),
  workerId: Id.optional(),
  permission: z
    .object({
      permissionId: z.string().max(200),
      allowOnceOptionId: z.string().max(100),
      rejectOptionId: z.string().max(100),
    })
    .optional(),
  lineText: z.string().max(LEAD_LINE_MAX).optional(),
  createdAt: Ms,
  state: z.enum(["open", "approved_once", "approved_task", "denied", "withdrawn"]),
  answeredAt: Ms.optional(),
  answeredBy: z.enum(["app", "auto"]).optional(),
});
export type LeadApproval = z.infer<typeof LeadApprovalSchema>;

export const LeadEvidenceSchema = z.object({
  id: Id,
  taskId: Id,
  goalId: Id.optional(),
  kind: z.enum(["proof", "final_check"]),
  workerId: Id.optional(),
  branch: z.string().max(200).optional(),
  sha: z.string().regex(/^[0-9a-f]{40}$/),
  cleanTree: z.boolean(),
  command: Cmd,
  exitCode: z.number().int().nullable(),
  outputTail: z.string().max(PROOF_TAIL_CHARS),
  shell: z.enum(["bash", "powershell", "sh"]),
  summary: z.string().max(60).optional(),
  startedAt: Ms,
  finishedAt: Ms,
});
export type LeadEvidence = z.infer<typeof LeadEvidenceSchema>;

export const LeadNeedsYouKindSchema = z.enum([
  "approval",
  "stuck",
  "runaway",
  "worker_exited",
  "no_proof",
  "lead_stopped",
  "base_blocked",
  "cancel_confirm",
  "cleanup_held",
  "final_check_blocked",
  "worker_question",
  "worker_failed",
]);
export type LeadNeedsYouKind = z.infer<typeof LeadNeedsYouKindSchema>;

export const QUESTION_PROMPT_MAX = 1000;
export const QUESTION_OPTION_ID_MAX = 200;
export const QUESTION_LABEL_MAX = 120;
export const QUESTION_DESCRIPTION_MAX = 200;
export const QUESTION_OPTIONS_MAX = 10;

// Inline strings, not Str(): Str is declared further down and would throw at module load here.
export const LeadWorkerQuestionSchema = z.object({
  questionId: z.string().min(1).max(200),
  kind: z.enum(["text", "single_select", "multi_select"]),
  prompt: z.string().max(QUESTION_PROMPT_MAX),
  isSecret: z.boolean().optional(),
  options: z
    .array(
      z.object({
        id: z.string().min(1).max(QUESTION_OPTION_ID_MAX),
        label: z.string().max(QUESTION_LABEL_MAX),
        description: z.string().max(QUESTION_DESCRIPTION_MAX).optional(),
      }),
    )
    .max(QUESTION_OPTIONS_MAX)
    .optional(),
  more: z.number().int().nonnegative().optional(),
});
export type LeadWorkerQuestion = z.infer<typeof LeadWorkerQuestionSchema>;

export const LeadNeedsYouSchema = z.object({
  id: Id,
  taskId: Id.nullable(),
  goalId: Id.optional(),
  kind: LeadNeedsYouKindSchema,
  approvalId: Id.optional(),
  workerId: Id.optional(),
  since: Ms,
  detail: z.record(z.string(), z.union([z.string().max(500), z.number(), z.boolean()])).optional(),
  question: LeadWorkerQuestionSchema.optional(),
  resolvedAt: Ms.optional(),
});
export type LeadNeedsYou = z.infer<typeof LeadNeedsYouSchema>;

export const StallCounterSchema = z.object({
  noProgressTurnEnds: z.number().int().nonnegative(),
  stalls: z.number().int().nonnegative(),
  recentProgressKeys: z.array(z.string().max(200)).max(PROGRESS_KEY_MEMORY),
  replanDemandedAt: Ms.optional(),
});
export type StallCounter = z.infer<typeof StallCounterSchema>;

export const LeadSafeguardSchema = z.object({
  id: Id,
  at: Ms,
  goalId: Id.optional(),
  kind: z.enum(["soft_warning", "hard_held", "unallowed_prompt_held", "snapshot"]),
  routine: z.boolean(),
  command: z.string().max(COMMAND_MAX),
  description: z.string().max(200),
  snapshotId: z.string().max(64).optional(),
  undoUntil: z.enum(["next_commit"]).optional(),
  undoneAt: Ms.optional(),
});
export type LeadSafeguard = z.infer<typeof LeadSafeguardSchema>;

export const HistoryEventSchema = z.object({
  id: Id,
  at: Ms,
  kind: z.enum([
    "task_created", "task_started", "task_renamed", "task_moved", "task_paused", "task_resumed",
    "task_cancelled", "task_done", "task_closed", "task_reopened",
    "goal_added", "goal_dropped", "goal_done", "goal_reopened", "proof_stale",
    "plan_changed", "message_bound", "message_rebound",
    "worker_started", "worker_stopped", "worker_exited", "worker_restarted", "worker_replaced",
    "approval_opened", "approval_answered", "approval_auto_answered",
    "stall", "stuck", "runaway_held", "runaway_released",
    "user_stepped_in", "user_returned",
    "integrated", "integrate_refused", "integrate_interrupted", "final_check", "final_check_blocked",
    "proof_interrupted", "worker_resumed", "worker_adopted", "auto_closed",
    "question_asked", "question_answered", "question_withdrawn", "worker_failed", "worker_retried",
  ]),
  goalId: Id.optional(),
  text: z.string().max(200),
});
export type HistoryEvent = z.infer<typeof HistoryEventSchema>;

export const IntegrationRecordSchema = z.object({
  base: z.string(),
  workerId: Id.optional(),
  branch: z.string().optional(),
  state: z.enum(["pending", "running", "merged", "refused", "failed"]),
  attemptId: Id.optional(),
  expectedBaseSha: z.string().optional(),
  branchSha: z.string().optional(),
  startedAt: Ms.optional(),
  preMergeBaseSha: z.string().optional(),
  mergedSha: z.string().optional(),
  mode: z.enum(["ff_in_folder", "fetch_ref"]).optional(),
  refusedCode: z.string().optional(),
  partial: z.boolean().optional(),
  at: Ms.optional(),
  finalCheck: z.enum(["running", "passed", "failed", "blocked"]).optional(),
});
export type IntegrationRecord = z.infer<typeof IntegrationRecordSchema>;

// ---------------------------------------------------------------------------
// Tasks
// ---------------------------------------------------------------------------

export const TaskStateSchema = z.enum([
  "draft",
  "queued",
  "working",
  "needs_you", // derived on the wire, never stored
  "in_control", // derived on the wire, never stored
  "paused",
  "done",
  "cancelled",
]);
export type TaskState = z.infer<typeof TaskStateSchema>;
export const StoredTaskStateSchema = z.enum(["draft", "queued", "working", "paused", "done", "cancelled"]);

export const LeadTaskBaseSchema = z.object({
  branch: z.string().min(1).max(200),
  by: z.enum(["default", "lead", "user"]),
  at: Ms,
  quote: z.string().max(500).optional(),
  sourceMessageId: Id.optional(),
});
export type LeadTaskBase = z.infer<typeof LeadTaskBaseSchema>;

export const LeadTaskSchema = z.object({
  id: Id,
  title: z.string().min(1).max(TITLE_MAX),
  short: z.string().min(1).max(SHORT_TITLE_MAX),
  slug: z.string().min(1).max(SLUG_MAX),
  areas: z.array(z.string().min(1).max(AREA_MAX)).max(MAX_AREAS),
  state: StoredTaskStateSchema,
  order: z.number().int(),
  createdAt: Ms,
  startedAt: Ms.optional(),
  finishedAt: Ms.optional(),
  closedAt: Ms.optional(),
  firstMessageId: Id,
  goals: z.array(LeadGoalSchema).max(MAX_GOALS_PER_TASK),
  allowedCommands: z.array(AllowedCommandSchema).max(MAX_ALLOWED_COMMANDS),
  approvedCommands: z
    .array(z.object({ command: Cmd, approvalId: Id, at: Ms, once: z.boolean().optional() }))
    .max(MAX_ALLOWED_COMMANDS),
  plan: LeadPlanSchema,
  now: z.object({ text: z.string().max(NOW_TEXT_MAX), at: Ms, by: z.enum(["lead", "bridge"]) }).optional(),
  lastActivityAt: Ms.optional(),
  dependsOnTaskId: Id.optional(),
  base: LeadTaskBaseSchema.optional(),
  stall: StallCounterSchema,
  hold: z.object({ kind: z.enum(["runaway", "stuck", "lead_stopped"]), since: Ms }).optional(),
  busy: z
    .object({
      op: z.enum(["start_worker", "restart_worker", "integrate", "final_check", "close_task", "cancel_task", "run_proof"]),
      attemptId: Id,
      since: Ms,
    })
    .optional(),
  doneSummary: z.string().max(120).optional(),
  doneWithoutProof: z.boolean().optional(),
  integration: IntegrationRecordSchema.optional(),
  finalCheck: z.array(EvidenceRefSchema).max(MAX_ALLOWED_COMMANDS).optional(),
  history: z.array(HistoryEventSchema).max(MAX_HISTORY_PER_TASK),
  historyDropped: z.number().int().nonnegative().optional(),
  safeguards: z.array(LeadSafeguardSchema).max(MAX_SAFEGUARDS_PER_TASK),
});
export type LeadTask = z.infer<typeof LeadTaskSchema>;

/** True when every live goal is proved by a report, so nothing is merged. */
export function isReportOnly(task: Pick<LeadTask, "goals">): boolean {
  const live = task.goals.filter((g) => g.state !== "dropped");
  return live.length > 0 && live.every((g) => g.proof.kind === "report");
}

/** The strip chip label when the Lead wrote none: leading words that fit. */
export function shortTitle(title: string): string {
  const words = title.trim().split(/\s+/).filter((w) => w.length > 0);
  if (words.length === 0) return "";
  if (words[0]!.length > SHORT_TITLE_MAX) return `${words[0]!.slice(0, SHORT_TITLE_MAX - 1)}…`;
  let out = words[0]!;
  for (const w of words.slice(1)) {
    if (out.length + 1 + w.length > SHORT_TITLE_MAX) break;
    out += ` ${w}`;
  }
  return out;
}

// ---------------------------------------------------------------------------
// Workers
// ---------------------------------------------------------------------------

/** The Zod mirror of the agents package's `DriverWorkerProfile`. Persisted so a
 *  restart or resume reuses exactly what the worker first started with. */
export const DriverWorkerProfileSchema = z.object({
  allowedCommands: z.array(z.string()),
  routineGitBase: z.string(),
  checkoutPath: z.string(),
  gitRoots: z.object({ common: z.string(), worktreeId: z.string(), branchFamily: z.string() }),
});
export type DriverWorkerProfile = z.infer<typeof DriverWorkerProfileSchema>;
// Compile-time check: a drift between this mirror and the agents interface fails typecheck.
const _profileMatchesAgents: AgentsDriverWorkerProfile = null as unknown as DriverWorkerProfile;
void _profileMatchesAgents;

export const LeadWorkerSchema = z.object({
  sessionId: Id,
  taskId: Id,
  goalIds: z.array(Id).max(10),
  tool: z.string().min(1).max(64),
  name: z.string().max(60),
  branch: z.string().max(200).nullable(),
  checkoutKind: z.enum(["managed-worktree", "project"]),
  startedAt: Ms,
  stoppedAt: Ms.optional(),
  wantRunning: z.boolean(),
  gone: z.boolean().optional(),
  inControl: z.object({ since: Ms, via: z.enum(["step_in", "typed"]), baseSha: z.string().optional() }).optional(),
  failedTurns: z
    .object({
      count: z.number().int().nonnegative(),
      kind: z.enum(["sign_in", "unknown"]),
      message: z.string().max(200).optional(),
      at: Ms,
    })
    .optional(),
  lastReportAt: Ms.optional(),
  lastHeadSha: z.string().optional(),
  profile: DriverWorkerProfileSchema,
});
export type LeadWorker = z.infer<typeof LeadWorkerSchema>;

// ---------------------------------------------------------------------------
// Store root
// ---------------------------------------------------------------------------

export const LeadStoreStateSchema = z.object({
  version: z.literal(LEAD_STORE_VERSION),
  projectId: z.string(),
  lead: z
    .object({
      sessionId: Id,
      tool: z.string().min(1).max(64),
      concurrency: z.number().int().min(1).max(5),
      status: z.enum(["running", "paused", "stopped", "closed"]),
      pausedAt: Ms.optional(),
      stoppedAt: Ms.optional(),
      openedAt: Ms,
      closedAt: Ms.optional(),
    })
    .nullable(),
  pastLeadSessionIds: z.array(Id).max(MAX_PAST_LEAD_SESSIONS),
  tasks: z.array(LeadTaskSchema).max(MAX_TASKS_STORED),
  userMessages: z.array(UserMessageSchema).max(MAX_USER_MESSAGES),
  approvals: z.array(LeadApprovalSchema).max(MAX_APPROVALS_KEPT),
  needsYou: z.array(LeadNeedsYouSchema).max(MAX_NEEDS_YOU_KEPT),
  workers: z.array(LeadWorkerSchema).max(MAX_WORKERS_STORED),
  evidence: z.array(LeadEvidenceSchema).max(MAX_EVIDENCE_KEPT),
  sweptHandlerDataAt: Ms.optional(),
});
export type LeadStoreState = z.infer<typeof LeadStoreStateSchema>;

// ---------------------------------------------------------------------------
// Row predicates and fail-closed persisted parsers
// ---------------------------------------------------------------------------

export interface LeadRowFields {
  id: string;
  role?: "lead" | "unreadable";
  leadTaskId?: string;
}
export const UNREADABLE_LEAD_MARKER = "unreadable" as const;

/** The marker counts: a damaged `leadTaskId` must still read as contained. */
export function leadOwned(e: Pick<LeadRowFields, "leadTaskId">): boolean {
  return e.leadTaskId !== undefined;
}
export function isLeadRow(e: Pick<LeadRowFields, "role">): boolean {
  return e.role !== undefined;
}
export function isCurrentLead(
  e: Pick<LeadRowFields, "id" | "role">,
  store: Pick<LeadStoreState, "lead"> | undefined,
): boolean {
  return e.role === "lead" && store?.lead?.sessionId === e.id && store.lead.status !== "closed";
}

// Not `.catch(undefined)` like the other persisted fields: a damaged value that
// read as absent would turn a contained row into an ordinary, fully tooled one.
export const PersistedLeadRoleSchema = z.unknown().optional().transform((v) =>
  v === undefined ? undefined : v === "lead" ? ("lead" as const) : (UNREADABLE_LEAD_MARKER),
);
export const PersistedLeadTaskIdSchema = z.unknown().optional().transform((v) =>
  v === undefined
    ? undefined
    : typeof v === "string" && v.length > 0 && v.length <= 64
      ? v
      : UNREADABLE_LEAD_MARKER,
);

// ---------------------------------------------------------------------------
// Git runner
// ---------------------------------------------------------------------------

export type LeadGit = (cwd: string, args: string[]) => Promise<GitRun>;
/** English prose, because callers match on git's own messages. */
export const defaultLeadGit: LeadGit = (cwd, args) => runGit(args, cwd, { englishProse: true });

// ---------------------------------------------------------------------------
// Tool specs
// ---------------------------------------------------------------------------

const S = <T extends z.ZodRawShape>(shape: T) => z.object(shape).strict();
const Str = (min: number, max: number) => z.string().min(min).max(max);

const ToolProof = z.discriminatedUnion("kind", [
  S({ kind: z.literal("commands"), commands: z.array(Cmd).min(1).max(5) }),
  S({ kind: z.literal("merge") }),
  S({ kind: z.literal("report") }),
]);

const PlanStepInput = S({ goalId: Id, text: Str(1, PLAN_STEP_MAX), state: z.enum(["next", "now", "done"]) });

const ChangeTaskInput = z.discriminatedUnion("op", [
  S({ taskId: Id, op: z.literal("move"), beforeTaskId: Id.nullable() }),
  S({ taskId: Id, op: z.literal("pause") }),
  S({ taskId: Id, op: z.literal("resume") }),
  S({ taskId: Id, op: z.literal("cancel") }),
  S({ taskId: Id, op: z.literal("rename"), title: Str(1, TITLE_MAX), short: Str(1, SHORT_TITLE_MAX).optional() }),
  S({ taskId: Id, op: z.literal("drop_goal"), goalId: Id }),
]);

export const LEAD_TOOL_SPECS = [
  {
    name: "get_state",
    area: "read",
    description:
      "Returns every open task with its goals, base branch, workers, git facts, open approvals, the ids of open agent questions and the user messages not yet bound to a task. Call it before deciding what to do next.",
    input: S({}),
  },
  {
    name: "read_file",
    area: "read",
    description:
      "Reads a text file from the project, or from one worker's copy when workerId is given. Output is capped and files inside Git internals are refused.",
    input: S({
      path: Str(1, 1000),
      offset: z.number().int().min(0).optional(),
      limit: z.number().int().min(1).max(READ_FILE_MAX_LINES).optional(),
      workerId: Id.optional(),
    }),
  },
  {
    name: "list_files",
    area: "read",
    description:
      "Lists files in the project, or in one worker's copy, honouring .gitignore. Use glob to narrow the list and under to start in a subfolder.",
    input: S({ glob: Str(1, 200).optional(), under: Str(1, 1000).optional(), workerId: Id.optional() }),
  },
  {
    name: "search",
    area: "read",
    description:
      "Searches file contents with a regular expression in the project, or in one worker's copy. Returns at most a fixed number of matches.",
    input: S({ pattern: Str(1, 500), glob: Str(1, 200).optional(), under: Str(1, 1000).optional(), workerId: Id.optional() }),
  },
  {
    name: "create_task",
    area: "tasks",
    description:
      "Proposes a task as a draft the user confirms with Start. Each goal quotes the user's own words, and allowed commands must appear in a message the user typed. Pass base only when the user named the branch the work merges into: an existing local branch, with the quote of their words that names it. Without it Antgrid uses development if that branch exists, else the checked-out branch. A branch the user picked on the draft card always stays. Pass replaceDraftId to rewrite a draft that has not started.",
    input: S({
      title: Str(1, TITLE_MAX),
      short: Str(1, SHORT_TITLE_MAX),
      slug: Str(1, SLUG_MAX).optional(),
      areas: z.array(Str(1, AREA_MAX)).max(MAX_AREAS),
      userMessageIds: z.array(Id).min(1).max(10),
      goals: z
        .array(
          S({
            title: Str(1, TITLE_MAX),
            ref: Str(1, GOAL_REF_MAX).optional(),
            quote: Str(1, 500),
            userMessageId: Id,
            dependsOn: z.array(z.number().int().min(0)).max(10).optional(),
            proof: ToolProof,
          }),
        )
        .min(1)
        .max(MAX_GOALS_PER_TASK),
      allowedCommands: z.array(S({ command: Cmd, userMessageId: Id })).max(MAX_ALLOWED_COMMANDS),
      plan: z.array(S({ goal: z.number().int().min(0), text: Str(1, PLAN_STEP_MAX) })).max(MAX_PLAN_STEPS),
      dependsOnTaskId: Id.optional(),
      base: S({ branch: Str(1, 200), quote: Str(1, 500), userMessageId: Id }).optional(),
      replaceDraftId: Id.optional(),
    }),
  },
  {
    name: "bind_message",
    area: "tasks",
    description:
      "Attaches an unbound user chat message to a task. A message the user already bound to a task cannot be moved.",
    input: S({ userMessageId: Id, taskId: Id }),
  },
  {
    name: "add_goal",
    area: "tasks",
    description:
      "Adds a goal to an unfinished task. The quote must be a verbatim part of a user message bound to that task.",
    input: S({
      taskId: Id,
      title: Str(1, TITLE_MAX),
      ref: Str(1, GOAL_REF_MAX).optional(),
      quote: Str(1, 500),
      userMessageId: Id,
      dependsOn: z.array(Id).max(10).optional(),
      proof: ToolProof,
    }),
  },
  {
    name: "update_plan",
    area: "tasks",
    description:
      "Replaces a task's plan: one step per goal saying what it delivers, in order, not how to build it. After a stall, call it to record what changes before you send to or start an agent; it does not count as progress.",
    input: S({ taskId: Id, steps: z.array(PlanStepInput).min(1).max(MAX_PLAN_STEPS) }),
  },
  {
    name: "set_now",
    area: "tasks",
    description: "Sets the one-line status shown on the task card, for example what the workers are doing right now.",
    input: S({ taskId: Id, text: Str(1, NOW_TEXT_MAX) }),
  },
  {
    name: "change_task",
    area: "tasks",
    description:
      "Moves, pauses, resumes, renames or cancels a task, or drops one of its goals. Cancel always asks the user to confirm and drop_goal is only for a goal the user asked to drop.",
    input: ChangeTaskInput,
  },
  {
    name: "start_worker",
    area: "workers",
    description:
      "Starts an agent in its own copy of the project to work on some of a task's goals, and sends it the instruction. The task must be started and not on hold.",
    input: S({
      taskId: Id,
      goalIds: z.array(Id).min(1).max(10),
      tool: Str(1, 64),
      name: Str(1, 40),
      instruction: Str(1, LEAD_LINE_MAX),
    }),
  },
  {
    name: "send_to_worker",
    area: "workers",
    description:
      "Sends a message to a running worker. It is queued until the worker finishes its current turn and is refused while the user is in control of that worker.",
    input: S({ workerId: Id, text: Str(1, LEAD_LINE_MAX) }),
  },
  {
    name: "stop_worker",
    area: "workers",
    description: "Cancels a worker's current turn and stops it. Its copy of the project is kept.",
    input: S({ workerId: Id }),
  },
  {
    name: "restart_worker",
    area: "workers",
    description: "Restarts a stopped worker in the same copy and conversation. A running worker is refused.",
    input: S({ workerId: Id }),
  },
  {
    name: "run_proof",
    area: "proof",
    description:
      "Runs a goal's proof commands in its worker's copy and returns at once. The result arrives later as an event and counts only while the branch has not moved.",
    input: S({ goalId: Id }),
  },
  {
    name: "mark_goal_done",
    area: "proof",
    description:
      "Marks a goal done when its proof is fresh and passing, or when a report goal's citation is found in a worker's report. The merge goal is never marked by the Lead.",
    input: S({ goalId: Id, summary: Str(1, 60), citation: Str(1, 2000).optional() }),
  },
  {
    name: "integrate",
    area: "proof",
    description:
      "Merges a task's worker branch into the base branch once every other goal is done. Returns at once and the outcome arrives as an event.",
    input: S({ taskId: Id, workerId: Id }),
  },
  {
    name: "request_approval",
    area: "approvals",
    description:
      "Asks the user to approve one exact command for a task. The user sees the command verbatim; the question is only context.",
    input: S({
      taskId: Id,
      goalId: Id.optional(),
      command: Cmd,
      question: Str(1, 120),
      touches: Str(1, 80).optional(),
      blocksText: Str(1, 60).optional(),
    }),
  },
  {
    name: "describe_approval",
    area: "approvals",
    description:
      "Adds a plain-language question to an open approval raised by a worker or a held message. The command shown to the user stays the verbatim one.",
    input: S({ approvalId: Id, question: Str(1, 120), touches: Str(1, 80).optional(), blocksText: Str(1, 60).optional() }),
  },
  {
    name: "suggest_hint",
    area: "approvals",
    description:
      "Offers the user a hint to send when a task is stuck. The user edits it first and it is never sent on its own.",
    input: S({ taskId: Id, hint: Str(1, 1000) }),
  },
] as const;

export type LeadToolSpec = (typeof LEAD_TOOL_SPECS)[number];
export type LeadToolName = LeadToolSpec["name"];

export type LeadToolResult =
  | { ok: true; result: Record<string, unknown> }
  | { ok: false; error: { code: LeadErrorCode; message: string; detail?: Record<string, unknown> } };

/** Tool ids the Lead may start as workers, read from the registry so a new
 *  worker-capable agent needs no list edit here. The package's registry is
 *  read directly: `agent-runtime.ts` is loaded before `protocol.ts` finishes
 *  and importing it from here would close an import cycle. */
export function leadWorkerTools(runtime: { agents: Record<string, { leadWorker?: true }> } = { agents: AGENTS }): readonly string[] {
  return Object.entries(runtime.agents)
    .filter(([, spec]) => spec.leadWorker === true)
    .map(([tool]) => tool);
}
export const LEAD_WORKER_TOOLS: readonly string[] = leadWorkerTools();

// ---------------------------------------------------------------------------
// Wire shapes
// ---------------------------------------------------------------------------

const WireTaskStateSchema = TaskStateSchema.exclude(["draft"]);

export const LeadTaskWire = z.object({
  id: Id,
  title: z.string().min(1).max(TITLE_MAX),
  short: z.string().min(1).max(SHORT_TITLE_MAX),
  state: WireTaskStateSchema,
  order: z.number().int(),
  areas: z.array(z.string().min(1).max(AREA_MAX)).max(MAX_AREAS),
  asked: Ms,
  firstMessageId: Id,
  firstWords: z.string().max(200),
  finishedAt: Ms.optional(),
  n: z.number().int().nonnegative(),
  m: z.number().int().nonnegative(),
  goals: z
    .array(
      z.object({
        id: Id,
        title: z.string().min(1).max(TITLE_MAX),
        ref: z.string().min(1).max(GOAL_REF_MAX),
        state: GoalStateSchema,
        proofKind: z.enum(["commands", "merge", "report"]),
        fresh: z.boolean(),
      }),
    )
    .max(MAX_GOALS_PER_TASK),
  now: z.object({ text: z.string().max(NOW_TEXT_MAX), at: Ms, by: z.enum(["lead", "bridge"]) }).optional(),
  hold: z.object({ kind: z.enum(["runaway", "stuck", "lead_stopped"]), since: Ms }).optional(),
  busy: z.boolean(),
  lastActivityAt: Ms.optional(),
  doneSummary: z.string().max(120).optional(),
  doneWithoutProof: z.boolean().optional(),
  integration: z
    .object({ state: IntegrationRecordSchema.shape.state, mergedSha: z.string().optional(), base: z.string().max(200).optional() })
    .optional(),
  dependsOnTaskId: Id.optional(),
  needsYouIds: z.array(Id).max(MAX_NEEDS_YOU_KEPT),
  safeguardCount: z.number().int().nonnegative(),
  routineCount: z.number().int().nonnegative(),
  reportOnly: z.boolean(),
});
export type LeadTaskWire = z.infer<typeof LeadTaskWire>;

export const LeadDraftWire = LeadTaskSchema.omit({ history: true, historyDropped: true, stall: true, integration: true }).extend({
  state: z.literal("draft"),
  firstWords: z.string().max(200),
  needsYouIds: z.array(Id).max(MAX_NEEDS_YOU_KEPT),
});
export type LeadDraftWire = z.infer<typeof LeadDraftWire>;

export const LeadApprovalWire = LeadApprovalSchema.omit({ permission: true, lineText: true });
export type LeadApprovalWire = z.infer<typeof LeadApprovalWire>;

export const LeadNeedsYouWire = LeadNeedsYouSchema;
export type LeadNeedsYouWire = LeadNeedsYou;

export const LeadWorkerWire = z.object({
  sessionId: Id,
  taskId: Id,
  goalIds: z.array(Id).max(10),
  tool: z.string().min(1).max(64),
  branch: z.string().max(200).nullable(),
  checkoutKind: z.enum(["managed-worktree", "project"]),
  running: z.boolean(),
  wantRunning: z.boolean(),
  inControl: z.boolean(),
  inControlSince: Ms.optional(),
  inControlVia: z.enum(["step_in", "typed"]).optional(),
  exited: z.object({ code: z.number().int().nullable(), during: z.string().max(64).optional() }).optional(),
});
export type LeadWorkerWire = z.infer<typeof LeadWorkerWire>;

export const LeadUserMessageWire = z.object({
  id: Id,
  at: Ms,
  taskId: Id.nullable(),
  binding: z.enum(["explicit", "lead", "user_rebind"]).nullable(),
  via: z.enum(["chat", "add_to_task", "hint", "add_goal"]),
  preview: z.string().max(USER_MESSAGE_PREVIEW_MAX + 1),
});
export type LeadUserMessageWire = z.infer<typeof LeadUserMessageWire>;

/** The body of a `lead:state` frame; protocol.ts adds the envelope fields. */
export const LeadStateWireSchema = z.object({
  projectId: z.string(),
  at: z.number(),
  storeUnreadable: z.boolean().optional(),
  storeWriteFailing: z.boolean().optional(),
  lead: z
    .object({
      sessionId: z.string(),
      tool: z.string().min(1).max(64),
      status: z.enum(["starting", "running", "paused", "stopped", "closed"]),
      concurrency: z.number().int().min(1).max(5),
      since: z.number().optional(),
    })
    .nullable(),
  tasks: z.array(z.union([LeadTaskWire, LeadDraftWire])).max(MAX_TASKS_STORED),
  approvals: z.array(LeadApprovalWire).max(50),
  needsYou: z.array(LeadNeedsYouWire).max(50),
  workers: z.array(LeadWorkerWire).max(MAX_WORKERS_PER_LEAD * 4),
  userMessages: z.array(LeadUserMessageWire).max(100),
  quiet: z.boolean(),
});
export type LeadStateWire = z.infer<typeof LeadStateWireSchema>;

/** `get_task`: the full task without its bridge-only ring, with the evidence it cites. */
export const LeadTaskDetailSchema = LeadTaskSchema.omit({ history: true, historyDropped: true, stall: true }).extend({
  evidence: z.array(LeadEvidenceSchema.omit({ outputTail: true })).max(MAX_EVIDENCE_KEPT),
});
export type LeadTaskDetail = z.infer<typeof LeadTaskDetailSchema>;

export const LeadAdvertSummarySchema = z.object({
  open: z.boolean(),
  status: z.enum(["running", "paused", "stopped", "closed"]),
  sessionId: z.string().optional(),
  tasks: z.number().int().nonnegative(),
  unfinished: z.number().int().nonnegative(),
  needsYou: z.number().int().nonnegative(),
  needsYouItems: z
    .array(
      z.object({
        taskId: z.string().nullable(),
        title: z.string().max(TITLE_MAX),
        question: z.string().max(120),
        since: z.number(),
      }),
    )
    .max(5),
  storeUnreadable: z.boolean().optional(),
});
export type LeadAdvertSummary = z.infer<typeof LeadAdvertSummarySchema>;

// ---------------------------------------------------------------------------
// App actions
// ---------------------------------------------------------------------------

const NeedsYouChoice = z.enum([
  "stop_task", "send_hint", "let_continue", "hand_to_fresh", "restart", "mark_done_anyway",
  "ask_for_proof", "retry", "restart_lead", "cancel_task", "keep_working", "answer",
]);

export const LeadActionSchema = z.discriminatedUnion("kind", [
  z.object({ kind: z.literal("open"), tool: Str(1, 64), concurrency: z.number().int().min(1).max(5).default(DEFAULT_CONCURRENCY) }),
  z.object({ kind: z.literal("close") }),
  z.object({ kind: z.literal("pause_lead") }),
  z.object({ kind: z.literal("resume_lead") }),
  z.object({ kind: z.literal("stop_all") }),
  z.object({ kind: z.literal("restart_lead") }),
  z.object({ kind: z.literal("set_concurrency"), concurrency: z.number().int().min(1).max(5) }),
  z.object({ kind: z.literal("say"), text: Str(1, USER_TEXT_MAX), targetTaskId: Id.optional(), replyToTaskId: Id.optional() }),
  z.object({ kind: z.literal("rebind_message"), userMessageId: Id, taskId: Id.nullable() }),
  z.object({ kind: z.literal("start_task"), taskId: Id }),
  z.object({ kind: z.literal("discard_draft"), taskId: Id }),
  z.object({
    kind: z.literal("edit_draft"),
    taskId: Id,
    title: Str(1, TITLE_MAX).optional(),
    short: Str(1, SHORT_TITLE_MAX).optional(),
    goalEdits: z.array(z.object({ goalId: Id, title: Str(1, TITLE_MAX) })).max(MAX_GOALS_PER_TASK).optional(),
    removeGoalIds: z.array(Id).max(MAX_GOALS_PER_TASK).optional(),
    removeAllowedCommands: z.array(Cmd).max(MAX_ALLOWED_COMMANDS).optional(),
    base: Str(1, 200).optional(),
  }),
  z.object({ kind: z.literal("list_branches") }),
  z.object({ kind: z.literal("add_goal"), taskId: Id, text: Str(1, 500) }),
  z.object({ kind: z.literal("add_to_task"), taskId: Id, text: Str(1, USER_TEXT_MAX) }),
  z.object({ kind: z.literal("rename_task"), taskId: Id, title: Str(1, TITLE_MAX) }),
  z.object({ kind: z.literal("move_up"), taskId: Id }),
  z.object({ kind: z.literal("pause_task"), taskId: Id }),
  z.object({ kind: z.literal("resume_task"), taskId: Id }),
  z.object({ kind: z.literal("cancel_task"), taskId: Id, confirmed: z.boolean() }),
  z.object({ kind: z.literal("close_task"), taskId: Id }),
  z.object({ kind: z.literal("close_preview"), taskId: Id }),
  z.object({ kind: z.literal("reopen_goal"), goalId: Id }),
  z.object({ kind: z.literal("answer_approval"), approvalId: Id, decision: z.enum(["deny", "approve_once", "approve_task"]) }),
  z.object({ kind: z.literal("answer_needs_you"), needsYouId: Id, choice: NeedsYouChoice,
    text: Str(1, 1000).optional(),
    optionIds: z.array(Str(1, QUESTION_OPTION_ID_MAX)).min(1).max(QUESTION_OPTIONS_MAX).optional(),
  }),
  z.object({ kind: z.literal("drop_goal"), goalId: Id }),
  z.object({ kind: z.literal("step_in"), sessionId: Id }),
  z.object({ kind: z.literal("return_to_lead"), sessionId: Id }),
  z.object({ kind: z.literal("view"), visible: z.boolean() }),
  z.object({ kind: z.literal("get_task"), taskId: Id }),
  z.object({ kind: z.literal("get_evidence"), evidenceId: Id }),
  z.object({ kind: z.literal("undo_safeguard"), safeguardId: Id }),
  z.object({ kind: z.literal("reset_store") }),
]);
export type LeadAction = z.infer<typeof LeadActionSchema>;

export const LeadNoticeSchema = z.discriminatedUnion("kind", [
  z.object({
    kind: z.literal("closed"),
    kept: z
      .array(z.object({ taskId: z.string(), title: z.string(), branches: z.array(z.string()).max(10) }))
      .max(50),
  }),
  z.object({ kind: z.literal("integrated"), taskId: z.string(), sha: z.string() }),
]);
export type LeadNotice = z.infer<typeof LeadNoticeSchema>;

// ---------------------------------------------------------------------------
// Service-facing types
// ---------------------------------------------------------------------------

export interface ClosePreview {
  removable: number;
  kept: { branch: string; reason: "unmerged" | "uncommitted" }[];
}
export interface LeadClientInfo {
  clientId: string;
  /** Loopback, never read from a frame. */
  local: boolean;
}

export interface WorkerTurnEndInfo {
  stopReason: string;
  error?: unknown;
  reportTail: string;
  at: number;
}
/** The agent:question payload without its type and session id. */
export interface WorkerQuestionInfo {
  questionId: string;
  itemId?: string;
  kind: "text" | "single_select" | "multi_select";
  prompt: string;
  isSecret?: boolean;
  options?: { id: string; label: string; description?: string }[];
  /** The worker's driver run that asked, when the session manager knows it. */
  runId?: string;
}
export interface WorkerPermissionInfo {
  permissionId: string;
  title: string;
  command?: string;
  commandExact?: boolean;
  cwd?: string;
  options: ReadonlyArray<{ optionId: string; label: string; kind: "allow_once" | "allow_always" | "reject" }>;
}

export type LeadGuardVerb =
  | "agent:prompt" | "agent:permission-resolve" | "agent:question-resolve" | "agent:cancel" | "agent:task-stop"
  | "agent:set-config" | "agent:session-action"
  | "session:start" | "session:stop" | "session:restart" | "session:rename" | "session:archive" | "session:unarchive"
  | "session:delete" | "session:setup" | "session:set-mode" | "session:fork"
  | "terminal:start" | "terminal:stop" | "terminal:forget" | "terminal:input" | "terminal:resize"
  | "bus:start";
export interface LeadGuardDetail {
  key?: string;
  value?: unknown;
  permissionId?: string;
  optionId?: string;
}
export interface LeadGuardContext {
  /** undefined = unknown task, unreadable store, or no service. */
  taskClosed(taskId: string): boolean | undefined;
  gatedChatMode(tool: string | undefined, modeId: string): boolean;
  workerLaunchMode(sessionId: string): string | undefined;
  permissionOptionKind(
    sessionId: string,
    permissionId: string,
    optionId: string,
  ): "allow_once" | "allow_always" | "reject" | undefined;
}
export interface LeadSessionLaunch {
  leadRole?: "lead";
  leadWorker?: { taskId: string; branch: string; checkoutId?: string };
}

export interface LeadServiceApi {
  readonly projectId: string;
  start(): Promise<void>;
  state(): LeadStoreState;
  wire(): LeadStateWire;
  onChange(fn: () => void): () => void;
  request(action: LeadAction, client: LeadClientInfo): Promise<Record<string, unknown>>;
  tool(caller: { terminalId?: string; secret?: string }, name: unknown, rawArgs: unknown): Promise<LeadToolResult>;
  mintToolSecret(leadSessionId: string, runId: string): string;
  /** Called synchronously before the turn end is forwarded, ahead of {@link onWorkerTurnEnd}. */
  onWorkerTurnEnding(sessionId: string, info: Omit<WorkerTurnEndInfo, "reportTail">): void;
  onWorkerTurnEnd(sessionId: string, info: WorkerTurnEndInfo): void;
  onWorkerItem(sessionId: string, at: number): void;
  onWorkerPermissionRequest(sessionId: string, req: WorkerPermissionInfo): "auto_allowed" | "held";
  onWorkerRequestRetracted(sessionId: string, permissionId: string): void;
  onWorkerQuestion(sessionId: string, info: WorkerQuestionInfo): void;
  onWorkerQuestionRetracted(sessionId: string, questionId: string): void;
  onWorkerQuestionAnsweredInSession(sessionId: string, questionId: string, answer: string | string[]): void;
  onWorkerExited(sessionId: string, info: { exitCode: number | null; during?: string }): void;
  /** A worker's driver was stopped on purpose: by a person, the Lead, the bridge or a restart. */
  onWorkerStopped(sessionId: string): void;
  onLeadExited(info: { exitCode: number | null }): void;
  onUserPromptToWorker(sessionId: string, text: string): void;
  isLeadOwned(sessionId: string): boolean;
  isLeadSession(sessionId: string): boolean;
  keepsWarm(): boolean;
  closePreview(taskId: string): Promise<ClosePreview>;
  advert(): LeadAdvertSummary | undefined;
  beginShutdown(): void;
  dispose(): void;
}

/** What agent-core needs from the service beyond {@link LeadServiceApi}. */
export interface LeadServiceHost extends LeadServiceApi {
  onNotice(fn: (n: LeadNotice) => void): () => void;
  deliveryEdges(released: readonly string[], opened: readonly string[]): void;
  drainOutbox(): void;
  workerProfile(sessionId: string): DriverWorkerProfile | undefined;
  guardContext(): LeadGuardContext;
  isCurrentLeadRow(sessionId: string): boolean;
  toolSecret(leadSessionId: string): { secret: string; runId: string } | undefined;
}
