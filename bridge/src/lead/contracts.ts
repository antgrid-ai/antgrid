// The Lead's shared vocabulary: persisted shapes, wire shapes, tool specs, error
// codes and constants. Everything else under `lead/` and the Lead's protocol
// frames import from here, so this file is a leaf: schemas and pure helpers only.
// It must never import `protocol.ts`, which imports it.

import { z } from "zod";
import type { DriverWorkerProfile as AgentsDriverWorkerProfile } from "antgrid-agents/contracts";
import { AGENTS } from "antgrid-agents/builtins";
import { PERMISSION_NOTE_MAX } from "antgrid-agents/structured/permission-command";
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
  LEAD_SAME_TOOL: 409,
  LEAD_TURN_OPEN: 409,
  LEAD_CANNOT_COMPACT: 409,
  LEAD_CONFIG_UNREADABLE: 503,
  LEAD_CONFIG_CONFLICT: 409,
  LEAD_SANDBOX_NOT_READ_ONLY: 503,
  LEAD_STORE_UNREADABLE: 503,
  LEAD_ROW_LOCKED: 403,
  LEAD_USE_SAY: 403,
  LEAD_WORKER_GATED: 403,
  LEAD_OWNED_CALLER: 403,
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
  ALREADY_ANSWERED: 409,
  ANSWER_IS_OPTION_NUMBER: 422,
  CONCURRENCY_LIMIT: 409,
  WORKER_LIMIT: 409,
  TOOL_NOT_WORKER_CAPABLE: 422,
  WORKER_BUSY_USER: 409,
  WORKER_RUNNING: 409,
  QUEUE_FULL: 429,
  // gate refusals; returned to the Lead, never thrown to the app
  HARD_FLOOR: 403,
  WORKER_GONE: 410,
  WORKER_FAILED: 409,
  // proof
  CITATION_NOT_FOUND: 422,
  NEEDS_CONFIRM: 409,
  // agent questions, decisions, conversation
  UNKNOWN_QUESTION: 404,
  QUESTION_WITH_USER: 409,
  QUESTION_SECRET: 403,
  NOT_SETTLED: 422,
  NOT_AN_OPTION: 422,
  ANSWER_NEEDS_USER: 403,
  UNKNOWN_DECISION: 404,
  ALREADY_ASKED: 409,
  // to-do list
  PLAN_NOT_WAITING: 409,
  PLAN_QUESTION_OPEN: 409,
  ALREADY_IMPORTED: 409,
  QUOTE_NOT_IN_FILE: 422,
  BAD_DEPENDENCY: 422,
  HAND_PLACED: 409,
  NOT_ASKED: 403,
  NOT_CONFIRMED: 409,
  NEEDS_OK: 409,
  SUGGESTIONS_FULL: 409,
  TODOS_FULL: 409,
  MESSAGE_NOT_ASKING: 403,
  ITEM_CONFIRMED: 409,
  DRAFT_CHANGED: 409,
  // evidence files and tasks without a branch
  EVIDENCE_REQUIRED: 422,
  EVIDENCE_NOT_IN_REPORT: 422,
  EVIDENCE_NOT_ALLOWED: 403,
  EVIDENCE_NOT_FOUND: 404,
  EVIDENCE_TOO_LARGE: 413,
  NO_BRANCH_TASK: 422,
  ANSWER_NOT_FOUND: 404,
  // changed files
  CHANGES_NOT_FOUND: 404,
  CHANGES_GONE: 410,
  CHANGES_FAILED: 500,
  // new branches
  BRANCH_EXISTS: 409,
  BRANCH_NAME_INVALID: 400,
  PR_LINK_MISSING: 400,
  // agent chat reads
  WORKER_NOT_RUNNING: 409,
  HISTORY_UNAVAILABLE: 409,
  // copies a closed task left on disk
  COPY_NOT_FOUND: 404,
  COPY_NOT_OWNED: 403,
  COPY_IN_USE: 409,
  COPY_CHANGED: 409,
  COPY_HELD: 409,
  // handing the user's own session over
  HAND_OVER_NO_SESSION: 404,
  HAND_OVER_NO_CONVERSATION: 409,
  HAND_OVER_SESSION_BUSY: 409,
  HAND_OVER_TAKEN: 409,
  HAND_OVER_NOT_WAITING: 409,
  HAND_OVER_FAILED: 500,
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
export const MAX_WORKERS_PER_LEAD = 8;
export const STALL_TURN_ENDS = 3;
export const VIEW_LEASE_TTL_MS = 90_000;
export const VIEW_LEASE_REFRESH_MS = 60_000;
export const STATE_COALESCE_MS = 250;
// A report keeps its opening (the claim and the commit) and its end (the
// "Not verified", "Not done" and "Now" lines); the middle is what is left out.
export const REPORT_HEAD_CHARS = 1_500;
export const REPORT_TAIL_CHARS = 4_000;
export const NOW_TEXT_MAX = 80;
export const TITLE_MAX = 60;
export const SHORT_TITLE_MAX = 16;
export const GOAL_REF_MAX = 24;
export const USER_MESSAGE_PREVIEW_MAX = 200;
export const PROGRESS_KEY_MEMORY = 2 * STALL_TURN_ENDS;
export const STORE_READ_RETRIES = 3;
export const STORE_READ_RETRY_MS = 50;
export const STORE_WRITE_RETRY_MS = 5_000;
export const STORE_WRITE_WARN_MS = 50;
export const STORE_WRITE_WARN_BYTES = 256 * 1024;
export const ACTIVITY_PERSIST_MS = 60_000;
export const OUTBOX_WORKER_CAP = 8;
export const OUTBOX_LEAD_CAP = 64;
export const REQUEST_REPLAY_TTL_MS = 10 * 60_000;
export const REQUEST_REPLAY_MAX = 512;
export const LEAD_STATE_MAX_BYTES = 64 * 1024;
export const TASK_WIRE_TARGET_BYTES = 2_048;
export const TIMER_CHECK_MS = 3_600_000;

/** The soonest the Lead retries after a usage limit: a vendor that reports a reset time already past would otherwise loop wake, limit, wake. */
export const LIMIT_RETRY_FLOOR_MS = 60_000;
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
/** Tasks whose kept answers one agent can be given. */
export const MAX_EARLIER_TASKS = 5;
export const STOP_PASSED_MAX = 200;
export const MAX_TASKS_STORED = 300;
export const MAX_WORKERS_STORED = 200;
export const MAX_FINISHED_TASKS_KEPT = 100;
export const MAX_GOALS_PER_TASK = 30;
export const CHANGED_BECAUSE_MAX = 200;
export const MAX_HISTORY_PER_TASK = 200;
export const MAX_SAFEGUARDS_PER_TASK = 50;
export const MAX_USER_MESSAGES = 500;
export const USER_TEXT_BUDGET = 512_000;
export const MAX_PAST_LEAD_SESSIONS = 20;
export const MAX_APPROVALS_KEPT = 200;
export const MAX_NEEDS_YOU_KEPT = 200;
export const COMMAND_MAX = 500;

export const EVIDENCE_FILE_MAX_BYTES = 10 * 1024 * 1024;
export const EVIDENCE_TASK_MAX_BYTES = 50 * 1024 * 1024;
export const EVIDENCE_PER_GOAL_MAX = 5;
/** Raw bytes per get_evidence call, so a base64 chunk stays well inside a frame. */
export const EVIDENCE_CHUNK_BYTES = 256 * 1024;
export const EVIDENCE_EXTENSIONS: readonly string[] = [
  ".txt", ".log", ".md", ".json", ".xml", ".html", ".htm", ".csv", ".tsv", ".out",
  ".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".svg", ".pdf",
];

export const PLAIN_PROMPT_MAX = 300;
export const LEAD_ANSWER_TEXT_MAX = 500;
export const LEAD_ANSWER_REASON_MAX = 120;
export const WIRE_LEAD_ANSWERS_MAX = 10;
export const LEAD_ANSWERS_WIRE_WINDOW_MS = 86_400_000;

export const DECISION_TEXT_MAX = 200;
export const MAX_DECISIONS_STORED = 300;
export const MAX_LIVE_DECISIONS_PER_SCOPE = 12;
export const DECISION_WIRE_ENDED_MAX = 40;
export const WORKER_DECISION_QUOTE_MAX = 300;
export const WORKER_DECISION_WHY_MAX = 160;

export const MAX_OPEN_TODOS = 100;
/** Files and issue links are kept under caps of their own: one tracker plan holds
 *  more links than the file cap, and must not make a file look never imported. */
export const MAX_FILE_IMPORTS_KEPT = 20;
export const MAX_LINK_IMPORTS_KEPT = MAX_OPEN_TODOS;
export const MAX_LEAD_SUGGESTIONS = 3;
export const MAX_PLAN_ITEMS = 30;
/** Questions on one question card. */
export const MAX_CARD_QUESTIONS = 3;
/** Open question cards at once, in the chat and on each task. */
export const MAX_OPEN_CHAT_CARDS = 3;
/** The three a plan may list, and every open chat card the bridge may add to them. */
export const MAX_PLAN_QUESTIONS = 3 + MAX_OPEN_CHAT_CARDS;
export const MAX_TASK_DEPS = 10;

export const WAKE_MIN_MINUTES = 5;
export const WAKE_MAX_MINUTES = 10_080;
export const WAKE_NOTE_MAX = 200;
export const WAITING_ON_MAX = 120;

export const AGENT_HISTORY_TURNS_DEFAULT = 3;
export const AGENT_HISTORY_TURNS_MAX = 10;
export const AGENT_HISTORY_TURN_CHARS = 3_000;
/** Below MAX_DELIVERY_CHARS because the fence keeps the head and would drop the newest turn. */
export const AGENT_HISTORY_TOTAL_CHARS = 12_000;
export const AGENT_HISTORY_SEARCH_MAX = 200;
export const AGENT_HISTORY_TOOL_TITLE_MAX = 200;

export const USER_TOLD_CHARS = 1_000;

/** Claude Code hands the model a 2 KB preview of any tool result over 50,000 characters, so one read must stay well inside that. */
export const GET_STATE_RESULT_CHARS = 40_000;
/** Room for about a hundred finished tasks without a pull request link; the ones that do not fit are given by id, so "merge everything that is finished" can still reach them. */
export const GET_STATE_FINISHED_CHARS = 14_000;
export const GET_STATE_TASK_IDS_MAX = 10;
export const GET_STATE_SEARCH_MAX = 200;
export const GET_STATE_MESSAGE_IDS_MAX = 10;
/** What the overview shows of a message that was already dealt with; messageIds reads the rest. */
export const GET_STATE_OLD_MESSAGE_CHARS = 300;

export const STATE_TASKS_MAX = 3;
export const STATE_TASK_CHARS = 4_000;
export const STATE_PROJECT_CHARS = 600;
export const STATE_BLOCK_MAX = 13_500;
export const LEAD_LINE_TASK_IDS_MAX = 16;
export const STATE_SECTION_CHARS = {
  head: 260,
  openCards: 560,
  doneGoals: 300,
  now: 120,
  decisions: 420,
  todos: 140,
  projectDecisions: 480,
  projectTodos: 120,
  slots: 360,
} as const;

// ---------------------------------------------------------------------------
// Primitives
// ---------------------------------------------------------------------------

export const Id = z.string().min(1).max(64);
export const Ms = z.number().int().nonnegative();
export const Cmd = z.string().min(1).max(COMMAND_MAX);

const S = <T extends z.ZodRawShape>(shape: T) => z.object(shape).strict();
const Str = (min: number, max: number) => z.string().min(min).max(max);
const BranchNameSchema = Str(1, 200);

// ---------------------------------------------------------------------------
// Goals, user messages
// ---------------------------------------------------------------------------

/** A file the worker's report named as proof, copied into the task's own storage. The bridge issues `id`; the app asks for the file by it and never by path. */
export const LeadEvidenceSchema = z.object({
  id: Str(8, 40),
  name: Str(1, 200),
  /** The path exactly as the report wrote it. */
  cited: Str(1, 1000),
  bytes: z.number().int().nonnegative(),
  mediaType: Str(1, 100),
  at: Ms,
});
export type LeadEvidence = z.infer<typeof LeadEvidenceSchema>;

/** A link back to the issue a to-do came from. Only https, never credentials: the app opens it on tap. */
export const LeadTodoLinkSchema = z.object({
  url: Str(1, 500).refine(
    (u) => {
      try {
        const parsed = new URL(u);
        return parsed.protocol === "https:" && parsed.hostname !== "" && parsed.username === "" && parsed.password === "";
      } catch {
        return false;
      }
    },
    { message: "Give an https link without a user name or password." },
  ),
  label: Str(1, 120).optional(),
});
export type LeadTodoLink = z.infer<typeof LeadTodoLinkSchema>;

/** What the goal asks the agent to bring: every kind is proved by the Lead from the agent's report, so the kind is a label for the Lead and the app, never something Antgrid runs. */
export const ProofSpecSchema = z.discriminatedUnion("kind", [
  z.object({ kind: z.literal("report") }),
  z.object({ kind: z.literal("merge"), into: BranchNameSchema }),
  z.object({ kind: z.literal("pull_request"), into: BranchNameSchema.optional() }),
]);
export type ProofSpec = z.infer<typeof ProofSpecSchema>;

export const GoalStateSchema = z.enum(["open", "active", "done", "dropped"]);

export const LeadStopKindSchema = z.enum(["check", "user"]);
export type LeadStopKind = z.infer<typeof LeadStopKindSchema>;

/** A stop after a goal: the agent is told to end its turn there, not forced to. `check` waits for the Lead to read
 *  the report, `user` for words the user gave after `setAt`. */
const LeadGoalStopSchema = z.object({
  kind: LeadStopKindSchema,
  setAt: Ms,
  passedAt: Ms.optional(),
  /** The user's message that agreed to go on. */
  sourceMessageId: Id.optional(),
});

/** How a stop is shown to the app, and kept on goals that are only proposed. */
export const LeadGoalStopWire = z.object({ kind: LeadStopKindSchema, passed: z.literal(true).optional() });

/** Stored in the order the work is done in. */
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
  /** The confirmation the agent's report must contain before the Lead may mark this goal done. */
  expects: Str(1, 300),
  citation: z.string().max(2_000).optional(),
  /** Set only from the user's words: the goal is not done until the report names a file that shows it. */
  needsEvidence: z.literal(true).optional(),
  /** The quote is a linked issue's text the bridge could not check, not the user's own words. */
  fromIssue: z.literal(true).optional(),
  evidence: z.array(LeadEvidenceSchema).max(EVIDENCE_PER_GOAL_MAX).optional(),
  waived: z.boolean().optional(),
  reopenedAt: Ms.optional(),
  replacedBy: Id.optional(),
  replaces: Id.optional(),
  /** Display only: never quoted and never authorizes. */
  assumed: Str(1, 120).optional(),
  /** Why the Lead itself added, replaced or dropped this goal after a finding. Display only: never quoted and never authorizes. */
  changedBecause: Str(1, CHANGED_BECAUSE_MAX).optional(),
  stop: LeadGoalStopSchema.optional(),
});
export type LeadGoal = z.infer<typeof LeadGoalSchema>;

export const LeadMessageTriageSchema = z.object({
  outcome: z.enum(["discussion", "follow_up", "new_goal", "new_ask", "unclear"]),
  taskIds: z.array(Id).max(5),
  at: Ms,
  assumed: Str(1, 120).optional(),
  forwardedAt: Ms.optional(),
  notThisAt: Ms.optional(),
});
export type LeadMessageTriage = z.infer<typeof LeadMessageTriageSchema>;

const USER_MESSAGE_VIA = ["chat", "add_to_task", "hint", "add_goal", "answer", "lead_answer", "plan_ok"] as const;
/** plan_ok records card text the app already shows as the card, so it never ships. */
export const USER_MESSAGE_WIRE_VIA = ["chat", "add_to_task", "hint", "add_goal", "answer", "lead_answer"] as const;

export const UserMessageSchema = z.object({
  id: Id,
  at: Ms,
  text: z.string().min(1).max(USER_TEXT_MAX),
  via: z.enum(USER_MESSAGE_VIA),
  taskId: Id.nullable(),
  binding: z.enum(["explicit", "lead", "user_rebind"]).nullable(),
  /** Cut to the preview length to stay inside the store budget; such a row
   *  never authorizes and is never a quote source. */
  trimmed: z.boolean().optional(),
  triage: LeadMessageTriageSchema.optional(),
  /** Further tasks that cite this message; the primary stays in `taskId`. */
  alsoTaskIds: z.array(Id).max(MAX_TASKS_STORED).optional(),
  /** Display data for an answer row; never part of `text`. */
  answerTo: z.object({ needsYouId: Id, question: Str(1, 200) }).optional(),
  /** The user's own session they attached. `ended` once it was given back, so an old message cannot take it again. */
  handOver: z.object({ sessionId: Id, name: Str(1, 60), ended: z.literal(true).optional() }).optional(),
});
export type UserMessage = z.infer<typeof UserMessageSchema>;

/** The message lets the Lead take and read this session. */
export const attachedMessage = (m: Pick<UserMessage, "handOver">, sessionId: string): boolean =>
  m.handOver?.sessionId === sessionId && !m.handOver.ended;

/** A hint is pre-filled with Lead text and a goal title is an outcome, so only
 *  text the user typed from a blank field may widen what workers are allowed.
 *  A lead_answer is text the owner typed, or an option label the card showed in
 *  full and the owner picked. An answer to an agent's question and a plan_ok
 *  record a choice, not words the owner wrote for this purpose. */
export const AUTHORIZING_VIA = ["chat", "add_to_task", "lead_answer"] as const;
export function authorizes(m: Pick<UserMessage, "trimmed" | "via">): boolean {
  return !m.trimmed && (AUTHORIZING_VIA as readonly string[]).includes(m.via);
}

/** The owner's own words, which a decision may quote. An assumed reading, a
 *  hint, a goal title and an approved card text are not. */
export const DECISION_SOURCE_VIA = ["chat", "add_to_task", "answer", "lead_answer"] as const;
export function decisionSource(m: Pick<UserMessage, "trimmed" | "via">): boolean {
  return !m.trimmed && (DECISION_SOURCE_VIA as readonly string[]).includes(m.via);
}

export function citesTask(m: Pick<UserMessage, "taskId" | "alsoTaskIds">, taskId: string): boolean {
  return m.taskId === taskId || (m.alsoTaskIds ?? []).includes(taskId);
}

/** True while a live decision for every task rests on this message. */
export function backsProjectDecision(state: Pick<LeadStoreState, "decisions">, messageId: string): boolean {
  return state.decisions.some((d) => d.state === "live" && d.scope === "project" && d.sourceMessageId === messageId);
}

/** Another task already holds this message by the owner's choice, so the Lead may not share it. */
export function heldByOwnerElsewhere(state: Pick<LeadStoreState, "tasks">, m: UserMessage, taskId: string | undefined): { title: string } | undefined {
  if (m.taskId === null || m.binding === "lead" || (taskId !== undefined && citesTask(m, taskId))) return undefined;
  return state.tasks.find((t) => t.id === m.taskId) ?? { title: "another task" };
}

/** Joins a message to a task the Lead chose. Mutates: callers run it on a store
 *  draft, after {@link heldByOwnerElsewhere} has let the message through. */
export function citeMessage(state: Pick<LeadStoreState, "tasks">, m: UserMessage, taskId: string): void {
  if (citesTask(m, taskId)) return;
  if (m.taskId === null) {
    m.taskId = taskId;
    m.binding = "lead";
    return;
  }
  // Without the tasks the store has dropped, the list of a rule cited for months stays inside its schema's cap.
  const kept = (m.alsoTaskIds ?? []).filter((id) => state.tasks.some((t) => t.id === id));
  m.alsoTaskIds = [...kept, taskId];
}

/** Mutates: callers run it on a store draft. Promoting an extra task keeps the
 *  binding 'lead', because only the Lead ever shares a message across tasks. */
export function uncite(m: UserMessage, taskId: string): void {
  const extra = (m.alsoTaskIds ?? []).filter((id) => id !== taskId);
  if (m.taskId === taskId) {
    const promoted = extra.shift();
    if (promoted !== undefined) {
      m.taskId = promoted;
      m.binding = "lead";
    } else {
      m.taskId = null;
      m.binding = null;
    }
  }
  if (extra.length > 0) m.alsoTaskIds = extra;
  else delete m.alsoTaskIds;
}

// ---------------------------------------------------------------------------
// Approvals, needs-you, stall, safeguards
// ---------------------------------------------------------------------------

export const LeadApprovalSchema = z.object({
  id: Id,
  /** Null for a `lead_prompt`: the Lead's own request belongs to no task. */
  taskId: Id.nullable(),
  goalId: Id.optional(),
  kind: z.enum(["worker_prompt", "hard_line", "lead_prompt"]),
  command: Cmd,
  hard: z.boolean(),
  risk: z.string().max(200).optional(),
  workerId: Id.optional(),
  permission: z
    .object({
      permissionId: z.string().max(200),
      allowOnceOptionId: z.string().max(100),
      rejectOptionId: z.string().max(100),
    })
    .optional(),
  /** Longer than what the Lead may write by the sentence Antgrid puts before a message that passes a stop. */
  lineText: z.string().max(LEAD_LINE_MAX + STOP_PASSED_MAX).optional(),
  createdAt: Ms,
  state: z.enum(["open", "approved_once", "denied", "withdrawn"]),
  answeredAt: Ms.optional(),
  answeredBy: z.enum(["app"]).optional(),
});
export type LeadApproval = z.infer<typeof LeadApprovalSchema>;

export const LeadNeedsYouKindSchema = z.enum([
  "approval",
  "worker_exited",
  "no_proof",
  "lead_stopped",
  "cancel_confirm",
  "cleanup_held",
  "worker_question",
  "worker_failed",
  "lead_question",
  "lead_unavailable",
]);
export type LeadNeedsYouKind = z.infer<typeof LeadNeedsYouKindSchema>;

export const QUESTION_PROMPT_MAX = 1000;
export const QUESTION_OPTION_ID_MAX = 200;
export const QUESTION_LABEL_MAX = 200;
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

/** The stored form carries the agent's resolved option ids; the Lead only ever
 *  types 1-based option numbers, which the bridge maps. */
export const LeadQuestionAnswerSchema = z.union([
  S({ optionIds: z.array(Str(1, QUESTION_OPTION_ID_MAX)).min(1).max(QUESTION_OPTIONS_MAX) }),
  S({ text: Str(1, LEAD_ANSWER_TEXT_MAX) }),
]);
export type LeadQuestionAnswer = z.infer<typeof LeadQuestionAnswerSchema>;

export const LeadPlainQuestionSchema = S({
  prompt: Str(1, PLAIN_PROMPT_MAX),
  options: z
    .array(
      S({
        label: Str(1, QUESTION_LABEL_MAX),
        detail: Str(1, QUESTION_DESCRIPTION_MAX).optional(),
        answer: LeadQuestionAnswerSchema,
      }),
    )
    .min(2)
    .max(4),
  recommended: z.number().int().min(0).max(3),
}).refine((p) => p.recommended < p.options.length);
export type LeadPlainQuestion = z.infer<typeof LeadPlainQuestionSchema>;

/** The bridge never formats a clock time; the app formats `at` in the viewer's zone. */
export const LeadAnswerBasisWire = S({
  kind: z.enum(["user_words", "goal", "decision", "your_call"]),
  at: Ms.optional(),
  goalTitle: Str(1, TITLE_MAX).optional(),
});
export type LeadAnswerBasis = z.infer<typeof LeadAnswerBasisWire>;

export const LeadLeadQuestionSchema = z.object({
  questions: z
    .array(
      z.object({
        id: Str(1, 8),
        text: Str(1, 200),
        options: z
          .array(z.object({ id: Str(1, 8), label: Str(1, QUESTION_LABEL_MAX), recommended: z.literal(true).optional() }))
          .min(2)
          .max(4),
      }),
    )
    .min(1)
    .max(MAX_CARD_QUESTIONS),
  // Empty only for a question about a task, such as how a done task ends.
  aboutMessageIds: z.array(Id).min(0).max(5),
  answerMessageIds: z.array(Id).max(MAX_CARD_QUESTIONS).optional(),
  withdrawnBy: Id.optional(),
  /** 0-based index into the items of the latest plan that lists this card; absent when it is about the whole plan. */
  itemIndex: z.number().int().min(0).max(MAX_PLAN_ITEMS - 1).optional(),
});
export type LeadLeadQuestion = z.infer<typeof LeadLeadQuestionSchema>;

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
  /** Absent means the user. A held row is with the Lead and is never pushed or shown as a card. */
  waitsOn: z.enum(["lead", "user"]).optional(),
  /** When the report carrying this question reached the Lead session. */
  leadSeenAt: Ms.optional(),
  plain: LeadPlainQuestionSchema.optional(),
  answeredBy: z.enum(["user", "lead", "session"]).optional(),
  leadAnswer: S({ summary: Str(1, 200), reason: Str(1, LEAD_ANSWER_REASON_MAX), basis: LeadAnswerBasisWire }).optional(),
  handedReason: z
    .enum([
      "lead_passed", "user_opened", "forwarded", "lead_unavailable", "secret", "sensitive", "flagged",
      "task_held", "user_in_control",
    ])
    .optional(),
  ask: LeadLeadQuestionSchema.optional(),
});
export type LeadNeedsYou = z.infer<typeof LeadNeedsYouSchema>;

export const StallCounterSchema = z.object({
  noProgressTurnEnds: z.number().int().nonnegative(),
  recentProgressKeys: z.array(z.string().max(200)).max(PROGRESS_KEY_MEMORY),
  /** When the Lead was last told the agent made no progress; it gates nothing. */
  toldAt: Ms.optional(),
});
export type StallCounter = z.infer<typeof StallCounterSchema>;

export const LeadSafeguardSchema = z.object({
  id: Id,
  at: Ms,
  goalId: Id.optional(),
  kind: z.enum(["soft_warning", "hard_held", "snapshot"]),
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
    "goal_added", "goal_dropped", "goal_done", "goal_reopened",
    "message_bound", "message_rebound",
    "worker_started", "worker_stopped", "worker_exited", "worker_restarted", "worker_replaced",
    "approval_opened", "approval_answered",
    "stall",
    "user_stepped_in", "user_returned",
    "worker_resumed", "worker_adopted",
    "question_asked", "question_answered", "question_withdrawn", "worker_failed", "worker_retried",
    "question_answered_by_lead", "question_forwarded", "question_to_user",
    "lead_question_asked", "lead_question_answered", "lead_question_withdrawn",
    "goal_replaced", "goal_stop", "words_forwarded", "triage_undone",
    "wake_set", "wake_cleared", "wake_fired",
    "hand_over_waiting", "hand_over_failed", "hand_over_cancelled", "hand_over_released",
  ]),
  goalId: Id.optional(),
  text: z.string().max(200),
});
export type HistoryEvent = z.infer<typeof HistoryEventSchema>;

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

export const LeadNowSchema = z.object({ text: z.string().max(NOW_TEXT_MAX), at: Ms, by: z.enum(["worker", "bridge"]) });
export type LeadNow = z.infer<typeof LeadNowSchema>;

export const LandsOnBaseSchema = S({ branch: Str(1, 200), quote: Str(1, 500), userMessageId: Id });
export const LandsOnNewBranchSchema = S({
  name: Str(1, 100),
  from: Str(1, 200).optional(),
  fromQuote: Str(1, 500).optional(),
  userMessageId: Id.optional(),
});
/** Where a to-do item's work starts from: a branch the user named, or a new branch the agent works on, named by the user. */
export const LandsOnSchema = z.union([S({ base: LandsOnBaseSchema }), S({ newBranch: LandsOnNewBranchSchema })]);
export type LandsOn = z.infer<typeof LandsOnSchema>;

export const TodosChangeKindSchema = z.enum([
  "added", "confirmed", "moved", "dep_added", "dep_removed", "reworded", "scope_proposed", "split_proposed",
  "merge_proposed", "drop_proposed", "suggested", "suggestion_added", "suggestion_dismissed", "dropped", "ok",
  "started", "ready", "dep_gone",
]);
export const TodosChangeSchema = z.object({
  id: Id,
  at: Ms,
  actor: z.enum(["user_panel", "user_chat", "lead", "bridge"]),
  userMessageId: Id.optional(),
  kind: TodosChangeKindSchema,
  detail: z.string().max(120),
  reason: z.string().max(200).optional(),
});
export type TodosChange = z.infer<typeof TodosChangeSchema>;

export const LeadTodosMetaSchema = z.object({
  source: z.enum(["user", "agent", "lead"]),
  fromFile: z.string().max(260).optional(),
  link: LeadTodoLinkSchema.optional(),
  foundInTaskId: Id.optional(),
  why: z.string().max(200).optional(),
  whyQuoted: z.boolean().optional(),
  whyMessageId: Id.optional(),
  confirmed: z
    .object({ at: Ms, by: z.enum(["plan", "card", "panel", "suggestion"]), planId: Id.optional(), okMessageId: Id })
    .optional(),
  suggested: z.object({ at: Ms }).optional(),
  needsOk: z.object({ at: Ms, reason: z.string().max(120), changeId: Id }).optional(),
  /** A Lead proposal the owner has not OK'd; it never touches live goals. */
  pending: z
    .object({
      title: z.string().min(1).max(TITLE_MAX).optional(),
      short: z.string().min(1).max(SHORT_TITLE_MAX).optional(),
      goals: z
        .array(
          z.object({
            title: z.string().min(1).max(TITLE_MAX),
            ref: z.string().min(1).max(GOAL_REF_MAX).optional(),
            text: z.string().max(500),
            proof: ProofSpecSchema,
            expects: Str(1, 300),
            needsEvidence: z.literal(true).optional(),
            fromIssue: z.literal(true).optional(),
            stop: LeadGoalStopWire.optional(),
          }),
        )
        .max(10)
        .optional(),
      /** A link change waits for the owner's OK with the rest of the proposed scope. */
      link: LeadTodoLinkSchema.optional(),
      drop: z.object({ why: z.string().max(120) }).optional(),
    })
    .optional(),
  handPlaced: z.boolean().default(false),
  orderNote: z.string().max(60).optional(),
  dropped: z
    .object({
      at: Ms,
      by: z.enum(["user", "bridge"]),
      userMessageId: Id.optional(),
      reason: z.string().max(120).optional(),
      leadSuggested: z.string().max(120).optional(),
    })
    .optional(),
  startedBy: z
    .object({ kind: z.enum(["user", "keep_going", "message"]), userMessageId: Id.optional(), at: Ms })
    .optional(),
  changes: z.array(TodosChangeSchema).max(30),
});
export type LeadTodosMeta = z.infer<typeof LeadTodosMetaSchema>;

export const LeadTaskBaseSchema = z.object({
  branch: z.string().min(1).max(200),
  by: z.enum(["default", "lead", "user"]),
  at: Ms,
  quote: z.string().max(500).optional(),
  sourceMessageId: Id.optional(),
});
export type LeadTaskBase = z.infer<typeof LeadTaskBaseSchema>;

export const DONE_BRANCHES_MAX = 10;
export const DONE_BRANCH_TEXT_MAX = 200;

/** What the task's agents committed, counted from their copies. Absent is unknown, 0 files is none. For the app only. */
export const LeadTaskChangesSchema = z.object({
  files: z.number().int().nonnegative(),
  additions: z.number().int().nonnegative(),
  deletions: z.number().int().nonnegative(),
  /** When it was worked out. */
  at: Ms,
});
export type LeadTaskChanges = z.infer<typeof LeadTaskChangesSchema>;

export const LeadChangedFileSchema = z.object({
  path: z.string(),
  oldPath: z.string().optional(),
  status: z.enum(["M", "A", "D", "R"]),
  additions: z.number().int().nonnegative(),
  deletions: z.number().int().nonnegative(),
  binary: z.literal(true).optional(),
});
export type LeadChangedFile = z.infer<typeof LeadChangedFileSchema>;

export const HandOverStepSchema = z.enum(["planned", "waiting", "restarting", "running", "released"]);

/** A task that continues one of the user's own sessions instead of starting an agent. */
export const LeadHandOverSchema = z.object({
  sessionId: Id,
  name: Str(1, 60),
  tool: Str(1, 64),
  step: HandOverStepSchema,
  /** When `step` was entered. */
  since: Ms,
  /** The user chose not to wait for the open turn. */
  now: z.literal(true).optional(),
  /** Only with step "planned". `code` is a LeadErrorCode kept as a string, so a renamed code cannot make the store unreadable. */
  failed: z.object({ code: Str(1, 64), message: Str(1, 300) }).optional(),
  /** Only with step "released". */
  takenBack: z.literal(true).optional(),
  /** The user cancelled the hand over, so only they resume the task. Not on the wire. */
  cancelled: z.literal(true).optional(),
  /** The branch the session was on when it was given back. Not on the wire. */
  branch: z.string().max(200).optional(),
  /** The Lead's first message, kept until the session has it. Not on the wire. */
  instruction: Str(1, LEAD_LINE_MAX).optional(),
});
export type LeadHandOver = z.infer<typeof LeadHandOverSchema>;

export const LeadHandOverWire = LeadHandOverSchema.omit({ tool: true, branch: true, instruction: true, cancelled: true }).extend({
  /** The app has its own words for each code. */
  failed: z.object({ code: Str(1, 64) }).optional(),
});
export type LeadHandOverWire = z.infer<typeof LeadHandOverWire>;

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
  /** Who closed a finished task. Absent on a dismissed to-do, a discarded draft and a task closed before this was kept. */
  closedBy: z.enum(["user", "timer"]).optional(),
  /** The branches the close left the work on, for the done record. */
  branchesLeft: z.array(z.string().min(1).max(DONE_BRANCH_TEXT_MAX)).max(DONE_BRANCHES_MAX).optional(),
  firstMessageId: Id,
  goals: z.array(LeadGoalSchema).max(MAX_GOALS_PER_TASK),
  now: LeadNowSchema.optional(),
  lastActivityAt: Ms.optional(),
  afterTaskIds: z.array(Id).max(MAX_TASK_DEPS).default([]),
  todos: LeadTodosMetaSchema.optional(),
  wake: z.object({ dueAt: Ms, note: z.string().max(WAKE_NOTE_MAX), setAt: Ms }).optional(),
  /** Why the user holds a paused task, in their words; cleared on resume. It is a fact for the Lead to weigh and suppresses nothing. */
  waitingOn: Str(1, WAITING_ON_MAX).optional(),
  /** The task a paused task was declared to wait for: Antgrid queues it again when that one is done. Not on the wire. */
  waitingOnTaskId: Id.optional(),
  /** The one worker runs in the user's own project folder and changes nothing. */
  noBranch: z.literal(true).optional(),
  handOver: LeadHandOverSchema.optional(),
  /** When what the task found was last kept (answers.ts); it stays set while a follow-up is worked on. */
  answeredAt: Ms.optional(),
  changes: LeadTaskChangesSchema.optional(),
  /** The tasks whose kept answers its agent was given (earlier-answers.ts), for a fresh agent to be given too. */
  earlierTaskIds: z.array(Id).max(MAX_EARLIER_TASKS).optional(),
  /** The branch the task's work starts from. */
  base: LeadTaskBaseSchema.optional(),
  /** The branch the user asked the task's agent to work on; one task per name. */
  newBranch: z.object({ name: BranchNameSchema, at: Ms, quote: Str(1, 500).optional(), sourceMessageId: Id.optional() }).optional(),
  stall: StallCounterSchema,
  hold: z.object({ kind: z.enum(["lead_stopped"]), since: Ms }).optional(),
  busy: z
    .object({
      op: z.enum(["start_worker", "restart_worker", "close_task", "cancel_task"]),
      attemptId: Id,
      /** The branch a starting agent was given, which exists before its worker row is written. */
      branch: BranchNameSchema.optional(),
      /** Whose close this is, so a restart in the middle knows whether to finish it. */
      by: z.enum(["user", "timer"]).optional(),
      since: Ms,
    })
    .optional(),
  doneSummary: z.string().max(120).optional(),
  doneWithoutProof: z.boolean().optional(),
  /** Set when a finished task was reopened to take an ending goal (a merge, a pull request, a push). */
  reopenedAfterDone: z.object({ at: Ms, goalId: Id, userMessageId: Id }).optional(),
  /** When a finished task last went back to work, for a new goal or for one the user reopened. */
  reopenedAt: Ms.optional(),
  /** Set when the Lead proves a pull request goal with the link from the agent's report. */
  pr: z.object({ url: Str(1, 500), at: Ms, goalId: Id }).optional(),
  history: z.array(HistoryEventSchema).max(MAX_HISTORY_PER_TASK),
  historyDropped: z.number().int().nonnegative().optional(),
  safeguards: z.array(LeadSafeguardSchema).max(MAX_SAFEGUARDS_PER_TASK),
});
export type LeadTask = z.infer<typeof LeadTaskSchema>;

/** Nothing more will be done on it, whether or not it is closed yet. */
export const isFinished = (t: { state: LeadTask["state"] }): boolean => t.state === "done" || t.state === "cancelled";

/** Every task keeps its reports for the app; only without a branch is the report itself the result. */
export const hasAnswer = (t: Pick<LeadTask, "answeredAt" | "noBranch">): boolean => t.noBranch === true && t.answeredAt !== undefined;

/** Finished with an answer, so there is something to read and nothing to review. */
export const isAnswered = (t: Pick<LeadTask, "answeredAt" | "noBranch"> & { state: string }): boolean =>
  t.state === "done" && hasAnswer(t);

/** False when the answer is from before the task was last reopened, so what finished it now left none. */
export const isAnswerNew = (t: Pick<LeadTask, "answeredAt" | "reopenedAt">): boolean =>
  t.answeredAt !== undefined && t.answeredAt > (t.reopenedAt ?? 0);

/** The branch the task's work starts from. */
export function taskBaseBranch(task: Pick<LeadTask, "base">): string | undefined {
  return task.base?.branch;
}

/** True when every live goal asks only for a report, so the task changes nothing. */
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
  checkoutPath: z.string(),
  /** Absent for a worker that runs in the user's own folder: there is no copy to scope git to. */
  gitRoots: z.object({ common: z.string(), worktreeId: z.string(), branchFamily: z.string() }).optional(),
});
export type DriverWorkerProfile = z.infer<typeof DriverWorkerProfileSchema>;
// Compile-time check: a drift between this mirror and the agents interface fails typecheck.
const _profileMatchesAgents: AgentsDriverWorkerProfile = null as unknown as DriverWorkerProfile;
void _profileMatchesAgents;

const WORKER_BRANCH_MAX = 200;
/** A branch the user named can be longer than the store takes, and a refused write would lose everything else in it. */
export const branchToStore = (branch: string): string => branch.slice(0, WORKER_BRANCH_MAX);

export const LeadWorkerSchema = z.object({
  sessionId: Id,
  taskId: Id,
  tool: z.string().min(1).max(64),
  name: z.string().max(60),
  branch: z.string().max(WORKER_BRANCH_MAX).nullable(),
  checkoutKind: z.enum(["managed-worktree", "project"]),
  /** The user's own session, in whichever folder it already had. */
  handedOver: z.literal(true).optional(),
  startedAt: Ms,
  stoppedAt: Ms.optional(),
  wantRunning: z.boolean(),
  gone: z.boolean().optional(),
  /** First time a copy removal for this row was held; a retry skips the folder checks Git may have half-deleted, and the timer asks the user after a day. */
  cleanupHeldSince: Ms.optional(),
  /** Since when a copy that outlived its task's close has been found removable at this commit; it goes only after a day of that, so nobody loses a folder they are still working in. */
  copyFreeSince: z.object({ at: Ms, head: z.string().max(64) }).optional(),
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
  decisionIdsSent: z.array(Id).max(2 * MAX_LIVE_DECISIONS_PER_SCOPE).optional(),
  decisionIdsSeen: z.array(Id).max(MAX_DECISIONS_STORED).optional(),
  profile: DriverWorkerProfileSchema,
});
export type LeadWorker = z.infer<typeof LeadWorkerSchema>;

export const isHandedOver = (w: Pick<LeadWorker, "handedOver">): boolean => w.handedOver === true;

/** Where an agent works and what it may do there. */
export type WorkerPlace = "copy" | "read_only_folder" | "handed_over";
export const workerPlace = (w: Pick<LeadWorker, "handedOver" | "checkoutKind">): WorkerPlace =>
  isHandedOver(w) ? "handed_over" : w.checkoutKind === "project" ? "read_only_folder" : "copy";

/** The task's work happens in the user's own folder or session, so it has no base branch. */
export const inUsersPlace = (t: Pick<LeadTask, "noBranch" | "handOver">): boolean => t.noBranch === true || t.handOver !== undefined;

/** The folder is the user's project folder, so its changes may be anyone's. */
export const sharesProjectFolder = (w: Pick<LeadWorker, "checkoutKind">): boolean => w.checkoutKind === "project";

// ---------------------------------------------------------------------------
// Decisions, to-do list
// ---------------------------------------------------------------------------

export const LeadDecisionStateSchema = z.enum(["live", "replaced", "undone", "dropped"]);
/** `lead` is how the Lead reports to the user; it is never sent to an agent. */
export const LeadDecisionScopeSchema = z.enum(["task", "project", "lead"]);

export const LeadDecisionSchema = z.object({
  id: Id,
  text: z.string().min(1).max(DECISION_TEXT_MAX),
  quote: z.string().min(1).max(500),
  sourceMessageId: Id,
  why: z.object({ quote: z.string().min(1).max(500), sourceMessageId: Id }).optional(),
  scope: LeadDecisionScopeSchema,
  /** Null for project scope, and for a task-scope decision not on a task yet. */
  taskId: Id.nullable(),
  /** Its message is on another task. It still moves with that message, which is not
   *  cited for this task: a citation would lift the message's commands here too. */
  followsMessage: z.literal(true).optional(),
  scopeQuote: z.string().min(1).max(200).optional(),
  scopeBy: z.enum(["lead", "user"]),
  state: LeadDecisionStateSchema,
  replaces: Id.optional(),
  replacedBy: Id.optional(),
  at: Ms,
  endedAt: Ms.optional(),
  endedBy: z.enum(["lead", "user"]).optional(),
});
export type LeadDecision = z.infer<typeof LeadDecisionSchema>;

export const TodosPlanSchema = z.object({
  id: Id,
  at: Ms,
  status: z.enum(["waiting", "confirmed", "replaced"]),
  source: z.discriminatedUnion("kind", [
    z.object({ kind: z.literal("file"), path: z.string().max(1000) }),
    z.object({ kind: z.literal("chat"), userMessageIds: z.array(Id).min(1).max(10) }),
    z.object({ kind: z.literal("tracker"), name: Str(1, 60) }),
  ]),
  askedBy: Id.optional(),
  intro: z.string().max(200),
  items: z
    .array(
      z.object({
        title: z.string().min(1).max(TITLE_MAX),
        short: z.string().min(1).max(SHORT_TITLE_MAX),
        why: z.string().max(200).optional(),
        orderNote: z.string().max(60).default(""),
        after: z.array(z.number().int().min(1)).max(10),
        link: LeadTodoLinkSchema.optional(),
        goals: z
          .array(
            z.object({
              title: z.string().min(1).max(TITLE_MAX),
              quote: z.string().min(1).max(300),
              userMessageId: Id.optional(),
              proof: ProofSpecSchema,
              expects: Str(1, 300),
              needsEvidence: z.literal(true).optional(),
              stop: LeadGoalStopWire.optional(),
            }),
          )
          .min(1)
          .max(10),
        landsOn: LandsOnSchema.optional(),
        /** Decisions the item's task takes on when the owner confirms the plan. */
        decisionIds: z.array(Id).max(MAX_LIVE_DECISIONS_PER_SCOPE).optional(),
      }),
    )
    .min(1)
    .max(MAX_PLAN_ITEMS),
  leftOut: z.array(z.object({ text: z.string().max(120), why: z.string().max(80) })).max(20),
  questionIds: z.array(Id).max(MAX_PLAN_QUESTIONS),
  confirmedAt: Ms.optional(),
  taskIds: z.array(Id).optional(),
});
export type TodosPlan = z.infer<typeof TodosPlanSchema>;

export const TodosChangeSetSchema = z.object({
  id: Id,
  at: Ms,
  finishedTaskId: Id.optional(),
  changeIds: z.array(Id).max(20),
  nextUpTaskId: Id.optional(),
  nextUp: z.enum(["offered", "started", "declined", "none"]),
});
export type TodosChangeSet = z.infer<typeof TodosChangeSetSchema>;

export const LeadTodosStateSchema = z.object({
  keepGoing: z.boolean().default(false),
  keepGoingAt: Ms.optional(),
  replanPending: z.object({ taskId: Id, since: Ms }).optional(),
  imports: z
    .array(
      z
        .object({ path: z.string().max(260).optional(), url: z.string().max(500).optional(), at: Ms, planId: Id })
        .refine((i) => (i.path === undefined) !== (i.url === undefined), { message: "An import has a path or a url, not both." }),
    )
    .max(MAX_FILE_IMPORTS_KEPT + MAX_LINK_IMPORTS_KEPT)
    .default([]),
  plans: z.array(TodosPlanSchema).max(10).default([]),
  leftOut: z
    .array(z.object({ id: Id, text: z.string().max(120), why: z.string().max(80), planId: Id, at: Ms }))
    .max(50)
    .default([]),
  changeSets: z.array(TodosChangeSetSchema).max(20).default([]),
});
export type LeadTodosState = z.infer<typeof LeadTodosStateSchema>;

/** The newest imports under each kind's own cap, in their original order. */
export function keepRecentImports<T extends { path?: unknown; url?: unknown }>(imports: readonly T[]): T[] {
  let files = 0;
  let links = 0;
  const keep: T[] = [];
  for (let i = imports.length - 1; i >= 0; i--) {
    const x = imports[i]!;
    if (x.url !== undefined ? ++links <= MAX_LINK_IMPORTS_KEPT : ++files <= MAX_FILE_IMPORTS_KEPT) keep.push(x);
  }
  return keep.reverse();
}
export function emptyLeadTodos(): LeadTodosState {
  return { keepGoing: false, imports: [], plans: [], leftOut: [], changeSets: [] };
}

// ---------------------------------------------------------------------------
// Store root
// ---------------------------------------------------------------------------

/** How much a worker may do without asking the user: auto = the agent's own judgment, default = the vendor's own default (it asks before edits and commands), full = no prompts. */
export const LEAD_WORKER_MODES = ["auto", "default", "full"] as const;
export const LeadWorkerModeSchema = z.enum(LEAD_WORKER_MODES);
export type LeadWorkerMode = z.infer<typeof LeadWorkerModeSchema>;

/** Days after a task finished that the timer marks it done; null never. */
export const LeadMarkDoneAfterDaysSchema = z.union([z.literal(1), z.literal(3), z.literal(5)]).nullable();
export type LeadMarkDoneAfterDays = z.infer<typeof LeadMarkDoneAfterDaysSchema>;
export const DEFAULT_MARK_DONE_AFTER_DAYS = 5;
/** The period under its first name and values, which released apps and bridges still read: 5 is never written here, because both refuse a value they do not know. */
export const LeadCleanupAfterDaysSchema = z.union([z.literal(1), z.literal(3), z.literal(7)]).nullable();
export type LeadCleanupAfterDays = z.infer<typeof LeadCleanupAfterDaysSchema>;
export const DEFAULT_CLEANUP_AFTER_DAYS = 7;
export const DAY_MS = 86_400_000;
/** How long the timer retries a copy Windows holds before it asks the user. */
export const CLEANUP_HELD_CARD_MS = DAY_MS;

/** The only push kinds the user may mute: everything else is a request for their answer or a Lead outage. */
export const LEAD_QUIET_PUSH_KINDS = ["done", "worker_exited"] as const;
export const LeadQuietPushKindSchema = z.enum(LEAD_QUIET_PUSH_KINDS);
export type LeadQuietPushKind = z.infer<typeof LeadQuietPushKindSchema>;

export const LeadStoreStateSchema = z.object({
  version: z.literal(LEAD_STORE_VERSION),
  projectId: z.string(),
  lead: z
    .object({
      sessionId: Id,
      tool: z.string().min(1).max(64),
      concurrency: z.number().int().min(1).max(5),
      workerMode: LeadWorkerModeSchema.default("auto"),
      cleanupAfterDays: LeadCleanupAfterDaysSchema.default(DEFAULT_CLEANUP_AFTER_DAYS),
      /** Absent until the user picks a period; `cleanupPeriodDays` then reads `cleanupAfterDays`. */
      markDoneAfterDays: LeadMarkDoneAfterDaysSchema.optional(),
      /** Push kinds the user turned off; approvals, questions, needs-you rows and Lead outages are never listed. */
      quietPushes: z.array(LeadQuietPushKindSchema).max(2).optional(),
      status: z.enum(["running", "paused", "stopped", "closed"]),
      pausedAt: Ms.optional(),
      stoppedAt: Ms.optional(),
      openedAt: Ms,
      /** The Lead row a fresh start replaced; this row was given none of its conversation. */
      freshFrom: Id.optional(),
      /** When the conversation now held was started fresh. Apart from `openedAt`, which a tool switch moves. */
      freshAt: Ms.optional(),
      /** Which copy of the user's custom instructions this conversation was given: its revision, "none" once it was told they are gone, or "lost" when it may no longer hold the copy. Absent when it was given none. */
      customInstructionsRead: z.string().max(64).optional(),
      closedAt: Ms.optional(),
      unavailable: z
        .object({
          reason: z.enum(["usage_limit", "sign_in", "error"]),
          since: Ms,
          resetsAt: Ms.optional(),
          message: z.string().max(200).optional(),
          wokenAt: Ms.optional(),
        })
        .optional(),
    })
    .nullable(),
  pastLeadSessionIds: z.array(Id).max(MAX_PAST_LEAD_SESSIONS),
  tasks: z.array(LeadTaskSchema).max(MAX_TASKS_STORED),
  userMessages: z.array(UserMessageSchema).max(MAX_USER_MESSAGES),
  approvals: z.array(LeadApprovalSchema).max(MAX_APPROVALS_KEPT),
  needsYou: z.array(LeadNeedsYouSchema).max(MAX_NEEDS_YOU_KEPT),
  workers: z.array(LeadWorkerSchema).max(MAX_WORKERS_STORED),
  decisions: z.array(LeadDecisionSchema).max(MAX_DECISIONS_STORED),
  todos: LeadTodosStateSchema.default(() => emptyLeadTodos()),
  sweptHandlerDataAt: Ms.optional(),
  /** The timer's own record. Tasks that came due after `graceFrom` are left open until `graceUntil`, so a long absence or a shorter period never closes work the user has had no chance to see. */
  cleanup: z.object({ lastPassAt: Ms, graceFrom: Ms.optional(), graceUntil: Ms.optional() }).optional(),
});
export type LeadStoreState = z.infer<typeof LeadStoreStateSchema>;

/** A store written before `freshAt` has only the fresh start's mark, and its row opened at that start. */
export const freshStartedAt = (lead: NonNullable<LeadStoreState["lead"]>): number | undefined =>
  lead.freshAt ?? (lead.freshFrom ? lead.openedAt : undefined);

// ---------------------------------------------------------------------------
// Row predicates and fail-closed persisted parsers
// ---------------------------------------------------------------------------

export interface LeadRowFields {
  id: string;
  role?: "lead" | "unreadable";
  leadTaskId?: string;
  /** The user's own session, which must never be deleted or archived as one the Lead made. */
  leadHandedOver?: true;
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

export const ToolProof = z.discriminatedUnion("kind", [
  S({ kind: z.literal("report") }),
  S({ kind: z.literal("merge"), into: BranchNameSchema }),
  S({ kind: z.literal("pull_request"), into: BranchNameSchema.optional() }),
]);

const TriageOutcomeInput = z.enum(["discussion", "follow_up", "new_goal", "new_ask", "unclear"]);

const AgentAnswerNumbers = S({
  options: z.array(z.number().int().min(1).max(QUESTION_OPTIONS_MAX)).min(1).max(QUESTION_OPTIONS_MAX),
});

// Field descriptions shared by the goal-shaped inputs. TodosGoalInput carries none: it repeats in every to-do
// operation, so the to-do tools explain its fields once in their own description.
const GoalRef = Str(1, GOAL_REF_MAX).optional().describe('Short noun for the goal, e.g. "the toggle".');
const GoalQuote = Str(1, 500).describe("Verbatim words from that message.");
const Expects = Str(1, 300).describe("What the agent's report must show.");
const NeedsEvidence = z.literal(true).optional().describe("Proof is a file; only if the user asked for one.");
const Stop = LeadStopKindSchema.optional().describe("The agent stops after this goal until you (check) or the user (user) agree.");
const Because = Str(1, CHANGED_BECAUSE_MAX)
  .optional()
  .describe("Only when a finding, not the user, is behind it; shown to the user, never quoted.");
const ShortTitle = Str(1, SHORT_TITLE_MAX).describe("Task strip label, one or two words.");

const TodosGoalInput = S({
  title: Str(1, TITLE_MAX),
  quote: Str(1, 300),
  userMessageId: Id.optional(),
  proof: ToolProof,
  expects: Str(1, 300),
  needsEvidence: z.literal(true).optional(),
  stop: LeadStopKindSchema.optional(),
});
const TodoItemBody = S({
  title: Str(1, TITLE_MAX),
  short: Str(1, SHORT_TITLE_MAX),
  goals: z.array(TodosGoalInput).min(1).max(10),
});

const ChangeTaskInput = z.discriminatedUnion("op", [
  S({ taskId: Id, op: z.literal("move"), beforeTaskId: Id.nullable().describe("null moves it to the end.") }),
  S({ taskId: Id, op: z.literal("pause"), waitingOn: Str(1, WAITING_ON_MAX).optional(), waitingOnTaskId: Id.optional() }),
  S({ taskId: Id, op: z.literal("resume") }),
  S({ taskId: Id, op: z.literal("cancel") }),
  S({ taskId: Id, op: z.literal("rename"), title: Str(1, TITLE_MAX), short: Str(1, SHORT_TITLE_MAX).optional() }),
  S({ taskId: Id, op: z.literal("drop_goal"), goalId: Id, because: Because, userMessageId: Id.optional(), quote: Str(1, 500).optional() }),
  S({
    taskId: Id,
    op: z.literal("set_stop"),
    goalId: Id,
    stop: LeadStopKindSchema.nullable().describe("null removes it."),
    userMessageId: Id.optional(),
    quote: Str(1, 500).optional(),
  }),
]);

const UpdateTodosOp = z.discriminatedUnion("op", [
  S({ op: z.literal("move"), taskId: Id, toPosition: z.number().int().min(1).describe("1-based, not counting suggestions."), why: Str(1, 200) }),
  S({ op: z.literal("add_dep"), taskId: Id, afterTaskId: Id.describe("The task it waits on."), why: Str(1, 200) }),
  S({ op: z.literal("remove_dep"), taskId: Id, afterTaskId: Id, why: Str(1, 200) }),
  S({ op: z.literal("reword"), taskId: Id, title: Str(1, TITLE_MAX).optional(), short: Str(1, SHORT_TITLE_MAX).optional(), why: Str(1, 200) }),
  S({
    op: z.literal("change_scope"),
    taskId: Id,
    goals: z.array(TodosGoalInput).min(1).max(10).optional(),
    fromFile: Str(1, 1000).optional(),
    link: LeadTodoLinkSchema.optional(),
    why: Str(1, 200),
  }),
  S({ op: z.literal("split"), taskId: Id, into: z.array(TodoItemBody).min(2).max(4), why: Str(1, 200) }),
  S({ op: z.literal("merge"), taskIds: z.array(Id).min(2).max(4), into: TodoItemBody, why: Str(1, 200) }),
  S({ op: z.literal("drop"), taskId: Id, why: Str(1, 120) }),
  S({
    op: z.literal("add"),
    title: Str(1, TITLE_MAX),
    short: Str(1, SHORT_TITLE_MAX),
    goals: z.array(TodosGoalInput).min(1).max(10),
    after: z.array(Id).max(MAX_TASK_DEPS).optional().describe("Tasks it waits on."),
    foundInTaskId: Id.optional(),
    fromFile: Str(1, 1000).optional(),
    link: LeadTodoLinkSchema.optional(),
    why: Str(1, 200),
  }),
  S({
    op: z.literal("suggest"),
    title: Str(1, TITLE_MAX),
    short: Str(1, SHORT_TITLE_MAX),
    why: Str(1, 200),
    goals: z.array(S({ title: Str(1, TITLE_MAX), text: Str(1, 500).describe("What it should achieve.") })).min(1).max(3),
    after: z.array(Id).max(MAX_TASK_DEPS).optional(),
    foundInTaskId: Id.optional(),
  }),
]);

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

const [firstWorkerTool, ...otherWorkerTools] = LEAD_WORKER_TOOLS;
// An empty enum would make start_worker unusable with an error nobody could trace to the registry.
if (firstWorkerTool === undefined) throw new Error("No agent in the registry is marked leadWorker, so start_worker has no tool to offer.");
const WorkerToolInput = z.enum([firstWorkerTool, ...otherWorkerTools]);

/** How long an idle Lead waits, from the first queued event or report, before it is handed the batch, so a burst of worker turn ends becomes one turn. */
export const LEAD_DELIVERY_SETTLE_MS = 2000;

export const LEAD_TOOL_SPECS = [
  {
    name: "get_state",
    area: "read",
    readOnly: true,
    description:
      "Reads Antgrid's record. With no arguments, the overview: every unfinished task in full (reports by time only), one short entry per finished task, the to-do list, the messages not yet dealt with (untriagedMessages) and the openings of recent ones on no task that were (unboundMessages). With taskIds: those tasks in full, with each agent's last report, what proved each done goal and, for a task without a branch, the kept answers, oldest first, each with the goals it settled (answerKept elsewhere says there are some). With messageIds: those messages in full. With search: the tasks whose title, goals, decisions, closing summary, kept answer, branches or pull request contain all the words, closed ones included, and where a closed one's work is. Pass only one of the three. omitted, when present, says what did not fit and how to read it. A Now line is the agent's own words. closesAt is when the timer marks a finished task Done.",
    input: S({
      taskIds: z.array(Id).min(1).max(GET_STATE_TASK_IDS_MAX).optional().describe("Tasks to read in full."),
      messageIds: z.array(Id).min(1).max(GET_STATE_MESSAGE_IDS_MAX).optional().describe("The user's messages to read in full."),
      search: Str(1, GET_STATE_SEARCH_MAX).optional().describe("Words to find; a task must contain all of them."),
    }),
  },
  {
    name: "read_file",
    area: "read",
    readOnly: true,
    description:
      "Reads a text file from the project, or from one worker's copy when workerId is given. Output is capped; files inside Git internals are refused.",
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
    readOnly: true,
    description:
      "Lists files in the project, or in one worker's copy, honouring .gitignore. glob narrows the list; under starts in a subfolder.",
    input: S({ glob: Str(1, 200).optional(), under: Str(1, 1000).optional(), workerId: Id.optional() }),
  },
  {
    name: "search",
    area: "read",
    readOnly: true,
    description:
      "Searches file contents with a regular expression in the project, or in one worker's copy. Matches are capped.",
    input: S({ pattern: Str(1, 500), glob: Str(1, 200).optional(), under: Str(1, 1000).optional(), workerId: Id.optional() }),
  },
  {
    name: "read_agent_history",
    area: "read",
    readOnly: true,
    description:
      "Reads the recent chat of one of your agents, or of a session the user hands over (workerId is its session id): what it was told, what it answered and the tools it used. Returns the newest turns, capped.",
    input: S({
      workerId: Id,
      turns: z.number().int().min(1).max(AGENT_HISTORY_TURNS_MAX).optional(),
      search: Str(1, AGENT_HISTORY_SEARCH_MAX).optional(),
    }),
  },
  {
    name: "create_task",
    area: "tasks",
    description:
      "Proposes a draft task, which starts when the user presses Start or you call start_task. base is an existing local branch and needs the user's words that name it; without it the default is development when that branch exists, else the checked-out branch. base never merges anything: a merge is a goal with into. newBranch asks for a new branch of exactly that name, made from `from`. noBranch true runs the agent in the user's own project folder, where it must change nothing, and takes no base, newBranch, merge goal or pull request goal. sessionId continues a session that a cited message hands over, where it is, and takes no base, newBranch or noBranch. An agent branch (orchestrator/ or antgrid-orchestrator/) may be a base or from.",
    input: S({
      title: Str(1, TITLE_MAX),
      short: ShortTitle,
      slug: Str(1, SLUG_MAX).optional().describe("For the branch name: up to four lowercase-hyphenated words."),
      areas: z.array(Str(1, AREA_MAX)).max(MAX_AREAS).describe("Parts of the project it touches."),
      userMessageIds: z.array(Id).min(1).max(10),
      goals: z
        .array(
          S({
            title: Str(1, TITLE_MAX),
            ref: GoalRef,
            quote: GoalQuote,
            userMessageId: Id,
            dependsOn: z.array(z.number().int().min(0)).max(10).optional().describe("0-based positions of earlier goals in this call."),
            proof: ToolProof,
            expects: Expects,
            needsEvidence: NeedsEvidence,
            stop: Stop,
            assumed: Str(1, 120).optional().describe("A reading you assumed; shown, never quoted."),
          }),
        )
        .min(1)
        .max(MAX_GOALS_PER_TASK),
      decisionIds: z.array(Id).max(MAX_LIVE_DECISIONS_PER_SCOPE).optional().describe("Decisions this task takes on."),
      afterTaskIds: z.array(Id).max(MAX_TASK_DEPS).optional().describe("Tasks this one waits on."),
      base: LandsOnBaseSchema.optional(),
      newBranch: LandsOnNewBranchSchema.optional(),
      noBranch: z.literal(true).optional(),
      sessionId: Id.optional(),
      replaceDraftId: Id.optional().describe("Rewrites a draft that has not started."),
    }),
  },
  {
    name: "triage_message",
    area: "tasks",
    description:
      "Files a user message as a follow-up to a task (forward true passes the user's words to its agent now) or as discussion about one task. A message left unfiled is recorded as discussion when your turn ends. A message the user put on another task is not moved.",
    input: S({
      userMessageId: Id,
      outcome: TriageOutcomeInput,
      taskIds: z.array(Id).min(1).max(5).optional(),
      forward: z.literal(true).optional(),
      assumed: Str(1, 120).optional(),
    }),
  },
  {
    name: "add_goal",
    area: "tasks",
    description:
      "Adds a goal to a task, and Antgrid tells the task's agent the user's words. The quote must be a verbatim part of a user message that is on this task or not yet on any task the user chose. A task that is done and not closed takes a goal too, and works again. A task may have several merge goals.",
    input: S({
      taskId: Id,
      title: Str(1, TITLE_MAX),
      ref: GoalRef,
      quote: GoalQuote,
      userMessageId: Id,
      dependsOn: z.array(Id).max(10).optional().describe("Goal ids this one depends on."),
      proof: ToolProof,
      expects: Expects,
      needsEvidence: NeedsEvidence,
      stop: Stop,
      because: Because,
    }),
  },
  {
    name: "replace_goal",
    area: "tasks",
    description:
      "Replaces a goal when the user changed what they want, or a finding calls for it within their request (pass because): the old one is dropped, its stop stays, and the task's agent is told. The quote must be a verbatim part of a user message for this task.",
    input: S({
      goalId: Id,
      title: Str(1, TITLE_MAX),
      ref: GoalRef,
      quote: GoalQuote,
      userMessageId: Id,
      proof: ToolProof,
      expects: Expects,
      needsEvidence: NeedsEvidence,
      because: Because,
    }),
  },
  {
    name: "change_task",
    area: "tasks",
    description:
      "Moves, pauses, resumes, renames or cancels a task, or drops a goal the user asked to drop or a finding made unnecessary to their request (pass because). The agent is told of a drop only while another goal is unfinished. set_stop sets or removes the stop after a goal. Changing or dropping an unpassed user stop needs the user's words from after it was set. The user confirms every cancel. A pause with waitingOnTaskId declares that the task waits for that other task: it frees the slot, and Antgrid queues this one again when the other is done. If the other task is cancelled or dropped, this one stays paused and you are told. waitingOn is the reason in words.",
    input: ChangeTaskInput,
  },
  {
    name: "record_decision",
    area: "tasks",
    description:
      "Records a choice the user made in their own words, so every agent working under it is told once. The quote must be verbatim from the user's message and text must say what the quote says. scope project needs scopeQuote, the user's words in the same message that say it holds for every task. scope lead is what the user wants to hear from you and never reaches an agent. Both take taskId null. supersedes names the live decision, in any scope, that the user's newer words replace; replacedScope in the result says which scope ended. otherCopies lists the same rule on other tasks, which this call leaves as they are.",
    input: S({
      taskId: Id.nullable(),
      text: Str(1, DECISION_TEXT_MAX),
      quote: Str(1, 500),
      userMessageId: Id,
      why: S({ quote: Str(1, 500), userMessageId: Id }).optional(),
      scope: LeadDecisionScopeSchema.optional(),
      scopeQuote: Str(1, 200).optional(),
      supersedes: Id.optional(),
    }),
  },
  {
    name: "drop_decision",
    area: "tasks",
    description:
      "Drops a decision when the user said to forget it. The quote must be verbatim from that message. Nothing it replaced comes back. otherCopies is as in record_decision.",
    input: S({ decisionId: Id, quote: Str(1, 500), userMessageId: Id }),
  },
  {
    name: "ask_user",
    area: "tasks",
    description:
      "Puts one card of one to three questions to the user, each with two to four options, at most one of them recommended. The card stays open until the user answers; silence is never an answer. At most three cards are open in the chat and three on each task. With a taskId and no message it asks about the task itself.",
    input: S({
      taskId: Id.nullable().optional(),
      aboutMessageIds: z.array(Id).min(0).max(5),
      questions: z
        .array(
          S({
            text: Str(1, 200),
            options: z
              .array(S({ label: Str(1, QUESTION_LABEL_MAX), recommended: z.literal(true).optional() }))
              .min(2)
              .max(4),
          }),
        )
        .min(1)
        .max(MAX_CARD_QUESTIONS),
    }),
  },
  {
    name: "withdraw_question",
    area: "tasks",
    description:
      "Withdraws your question to the user when a later chat message of theirs says what they meant. Cite that message.",
    input: S({ needsYouId: Id, userMessageId: Id }),
  },
  {
    name: "propose_todos",
    area: "tasks",
    description:
      "Proposes an ordered to-do list, from a file you read or from chat messages, as one plan card. Nothing runs or is authorized until the user's OK, which starts the first item; the others start by themselves only while Keep going is on. Each goal quotes the file or the user's words verbatim and says in expects what the agent's report must show; needsEvidence only when the user asked for a file as proof. stop makes the agent stop after that goal until you (check) or the user (user) agree. An item's decisionIds carry decisions made in the discussion onto its task. For a tracker import the user asked for, use source kind tracker with the tracker's name, askedBy and askedQuote (their words that ask), each item's https issue link, and the issue's own words in the goals. A plan still waiting is replaced by this one; the result lists it. questionIds are your open question cards about the plan; Antgrid adds any you leave out that is about the same messages, or all of them when the plan names no message, so give askedBy when a message asked for it. When one is about a single item, name it in questionItems with that item's 0-based index. After the OK, the first item is held while an open question is about it or the whole plan.",
    input: S({
      source: z.discriminatedUnion("kind", [
        S({ kind: z.literal("file"), path: Str(1, 1000) }),
        S({ kind: z.literal("chat"), userMessageIds: z.array(Id).min(1).max(10) }),
        S({ kind: z.literal("tracker"), name: Str(1, 60) }),
      ]),
      askedBy: Id.optional().describe("Message asking for the import."),
      askedQuote: Str(3, 300).optional(),
      replacesPlanId: Id.optional(),
      intro: z.string().max(200).describe("Line at the top of the plan card."),
      items: z
        .array(
          S({
            title: Str(1, TITLE_MAX),
            short: ShortTitle,
            why: Str(1, 200).optional(),
            orderNote: z.string().max(60).default("").describe("Short note on its place in the order."),
            after: z.array(z.number().int().min(1)).max(MAX_TASK_DEPS).default([]).describe("1-based positions of items in this plan it waits on."),
            link: LeadTodoLinkSchema.optional().describe("Tracker issue it came from."),
            goals: z.array(TodosGoalInput).min(1).max(10),
            landsOn: LandsOnSchema.optional().describe("Where its work starts."),
            decisionIds: z.array(Id).max(MAX_LIVE_DECISIONS_PER_SCOPE).optional(),
          }),
        )
        .min(1)
        .max(MAX_PLAN_ITEMS),
      leftOut: z.array(S({ text: Str(1, 120), why: Str(1, 80) })).max(20).default([]).describe("What you did not include, and why."),
      questionIds: z.array(Id).max(3).optional(),
      questionItems: z.array(S({ questionId: Id, itemIndex: z.number().int().min(0).max(MAX_PLAN_ITEMS - 1) })).max(3).optional(),
    }),
  },
  {
    name: "update_todos",
    area: "tasks",
    description:
      "Changes the to-do list: move, add or remove an ordering dependency, reword, change scope, split, merge, drop, add or suggest an item. All changes apply together. Cite the user's asking message and a verbatim quote for what they asked; changes you propose without one wait for the user's OK. In goals, quote is the asking words verbatim; the other fields are as in propose_todos. fromFile on add or change_scope marks an item from a file the user asked you to read again; its goals quote that file. link is the https issue link of a tracker issue the user asked for. finishedTaskId names the finished task this call answers, which lets keep going start the next item; it needs no changes when the list still fits.",
    // A finish that needs no to-do change must still be able to end the re-plan wait, so finishedTaskId or nextUpTaskId alone is a call.
    input: S({
      finishedTaskId: Id.optional().describe("The finished task this call answers."),
      userMessageId: Id.optional(),
      quote: Str(3, 500).optional(),
      changes: z.array(UpdateTodosOp).max(20).default([]),
      nextUpTaskId: Id.optional().describe("Item to run next."),
    }).refine((i) => i.changes.length > 0 || i.finishedTaskId !== undefined || i.nextUpTaskId !== undefined, {
      message: "Give at least one change, or finishedTaskId or nextUpTaskId.",
      path: ["changes"],
    }),
  },
  {
    name: "start_items",
    area: "tasks",
    description:
      "Starts confirmed to-do items because the user's message asked for it. Cite that message and quote the words that ask.",
    input: S({ taskIds: z.array(Id).min(1).max(5), userMessageId: Id, quote: Str(3, 500) }),
  },
  {
    name: "start_task",
    area: "tasks",
    description:
      "Starts a draft because the user's message asks for the work. Cite the message and quote the words that ask. Refused for a to-do item (start_items).",
    input: S({ taskId: Id, userMessageId: Id, quote: Str(3, 500) }),
  },
  {
    name: "wake_me",
    area: "tasks",
    description:
      "Asks Antgrid to tell you about a started task (running, queued or paused) after afterMinutes. One wake per task: a new one replaces the old, clear removes it and a pause keeps it. It ends when it fires, or when the task finishes, is cancelled or closed.",
    input: z.discriminatedUnion("op", [
      S({
        op: z.literal("set"),
        taskId: Id,
        afterMinutes: z.number().int().min(WAKE_MIN_MINUTES).max(WAKE_MAX_MINUTES),
        note: Str(1, WAKE_NOTE_MAX),
      }),
      S({ op: z.literal("clear"), taskId: Id }),
    ]),
  },
  {
    name: "start_worker",
    area: "workers",
    description:
      `Starts the task's one agent, in its own copy of the project or, for a task without a branch, in the user's folder, and sends it the instruction with every goal of the task and what each expects. The task must be started and not on hold. A second start is refused while the task still has an agent: send_to_worker reaches the running one, and restart_worker continues a stopped one. A handed-over session keeps its own tool and name, and restarts with the instruction once its reply or question ends. tool is the kind of agent: one of ${LEAD_WORKER_TOOLS.join(", ")}.`,
    input: S({
      taskId: Id,
      tool: WorkerToolInput,
      name: Str(1, 40),
      instruction: Str(1, LEAD_LINE_MAX),
      earlierTaskIds: z
        .array(Id)
        .min(1)
        .max(MAX_EARLIER_TASKS)
        .optional()
        .describe("Tasks this work builds on. The agent gets their kept reports whole, as a file to look things up in; put what matters most in instruction."),
    }),
  },
  {
    name: "send_to_worker",
    area: "workers",
    description:
      "Sends a message to a running worker. It is queued until the worker finishes its current turn and is refused while the user is in control of that worker. pastStop lets the agent go on past the stop after that goal; a user stop needs the user's words about it, from after it was set.",
    input: S({
      workerId: Id,
      text: Str(1, LEAD_LINE_MAX),
      pastStop: Id.optional().describe("Goal id."),
      userMessageId: Id.optional(),
      quote: Str(1, 500).optional(),
    }),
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
    description:
      "Restarts a stopped worker in the same copy and conversation. fresh: true instead hands the task to a new agent in the same copy and branch, with an empty conversation and the open goals; tool picks its kind and defaults to the old agent's. A running worker is refused either way.",
    input: S({ workerId: Id, fresh: z.boolean().optional(), tool: WorkerToolInput.optional() }),
  },
  {
    name: "answer_agent_question",
    area: "workers",
    description:
      "Answers an agent's question. It is refused unless the user's words for this task, a goal of this task or a recorded decision settles it; cite it as the basis, which the user sees in the chat with the answer. yourCall is for when the agent asks how to do the work, and takes no basis.",
    input: S({
      needsYouId: Id,
      answer: z.union([AgentAnswerNumbers, S({ text: Str(1, LEAD_ANSWER_TEXT_MAX) }), S({ yourCall: z.literal(true).describe("The agent decides how.") })]),
      reason: Str(1, LEAD_ANSWER_REASON_MAX),
      basis: z
        .discriminatedUnion("kind", [
          S({ kind: z.literal("user_words"), userMessageId: Id, quote: Str(3, 400) }),
          S({ kind: z.literal("goal"), goalId: Id }),
          S({ kind: z.literal("decision"), decisionId: Id }),
        ])
        .optional(),
    }),
  },
  {
    name: "forward_agent_question",
    area: "workers",
    description:
      "Sends an agent's question to the user now, with a plain rewrite: options in the user's terms, one recommended (0-based), each mapped to the agent's answer (its option numbers, or text). The user still sees the agent's own question.",
    input: S({
      needsYouId: Id,
      plain: S({
        prompt: Str(1, PLAIN_PROMPT_MAX),
        options: z
          .array(
            S({
              label: Str(1, QUESTION_LABEL_MAX),
              detail: Str(1, QUESTION_DESCRIPTION_MAX).optional(),
              answer: z.union([AgentAnswerNumbers, S({ text: Str(1, LEAD_ANSWER_TEXT_MAX) })]),
            }),
          )
          .min(2)
          .max(4),
        recommended: z.number().int().min(0).max(3),
      }).optional(),
    }),
  },
  {
    name: "mark_goal_done",
    area: "proof",
    description:
      "Marks a goal done from a citation: a verbatim part of a report of this task's agents, which must give the confirmation the goal expects. A pull request goal takes the http or https link in the citation. A goal marked needsEvidence also takes evidence: file paths exactly as a report wrote them; only files of known text, image and PDF types are kept, and not secrets. On a task without a branch, the whole report the citation is in is kept, and it is what the user reads as the answer. A refusal reports the misses on the goal since the agent's last report and the closest report line. askUser true, without a citation, puts the question of marking it done anyway to the user, who decides.",
    input: S({
      goalId: Id,
      summary: Str(1, 60).describe("One line shown to the user on the goal."),
      citation: Str(1, 2000).optional().describe("Verbatim text from a report."),
      evidence: z.array(Str(1, 1000)).max(EVIDENCE_PER_GOAL_MAX).optional().describe("File paths as a report wrote them."),
      askUser: z.literal(true).optional().describe("Ask the user to mark it done without proof."),
      blocker: Str(1, 300).optional().describe("With askUser: one line shown on the card saying what stands in the way of the proof."),
    }),
  },
] as const;

export type LeadToolSpec = (typeof LEAD_TOOL_SPECS)[number];
export type LeadToolName = LeadToolSpec["name"];

const READ_ONLY_LEAD_TOOLS: ReadonlySet<string> = new Set(
  LEAD_TOOL_SPECS.filter((spec) => (spec as { readOnly?: true }).readOnly === true).map((spec) => spec.name),
);

/** A call that changes nothing, so a turn that only made such calls can be retried and the MCP hop may repeat one that failed in transit. */
export function isReadOnlyLeadTool(name: string): boolean {
  return READ_ONLY_LEAD_TOOLS.has(name);
}

export type LeadToolResult =
  | { ok: true; result: Record<string, unknown> }
  | { ok: false; error: { code: LeadErrorCode; message: string; detail?: Record<string, unknown> } };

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
  closesAt: Ms.optional(),
  n: z.number().int().nonnegative(),
  m: z.number().int().nonnegative(),
  goals: z
    .array(
      z.object({
        id: Id,
        title: z.string().min(1).max(TITLE_MAX),
        ref: z.string().min(1).max(GOAL_REF_MAX),
        state: GoalStateSchema,
        proofKind: z.enum(["report", "merge", "pull_request"]),
        /** The branch a merge or pull request goal lands on, so several such goals can be told apart. */
        into: Str(1, 200).optional(),
        expects: Str(1, 300),
        replacedBy: Id.optional(),
        replaces: Id.optional(),
        assumed: Str(1, 120).optional(),
        /** Left out before any goal row is when the task is over its share of the frame; get_task still has it. */
        changedBecause: Str(1, CHANGED_BECAUSE_MAX).optional(),
        needsEvidence: z.literal(true).optional(),
        stop: LeadGoalStopWire.optional(),
        /** Only when above zero; the files themselves come with get_task. */
        evidenceCount: z.number().int().positive().optional(),
      }),
    )
    .max(MAX_GOALS_PER_TASK),
  now: LeadNowSchema.optional(),
  hold: z.object({ kind: z.enum(["lead_stopped"]), since: Ms }).optional(),
  busy: z.boolean(),
  lastActivityAt: Ms.optional(),
  doneSummary: z.string().max(120).optional(),
  doneWithoutProof: z.boolean().optional(),
  /** The branch the task's agent works on, when the user asked for a new one. */
  newBranch: z.string().max(200).optional(),
  /** The agent works in the user's own project folder and changes nothing. */
  noBranch: z.literal(true).optional(),
  handOver: LeadHandOverWire.optional(),
  /** Set when `get_answer` has something to give: when a report was last kept. */
  reportAt: Ms.optional(),
  /** The same time, only on a task without a branch: an older app shows any done task that has it as answered. */
  answeredAt: Ms.optional(),
  changes: LeadTaskChangesSchema.optional(),
  /** The issue this task's to-do item came from. */
  link: LeadTodoLinkSchema.optional(),
  /** Set when the Lead proved the pull request goal with the agent's link. */
  pr: z.object({ url: z.string().max(500), at: Ms }).optional(),
  afterTaskIds: z.array(Id).max(MAX_TASK_DEPS),
  /** The newest held agent question: with the Lead, not yet with the user. */
  questionWithLead: z.object({ id: Id, since: Ms, workerId: Id.optional(), goalId: Id.optional() }).nullable().optional(),
  wake: z.object({ dueAt: Ms, note: z.string().max(WAKE_NOTE_MAX) }).optional(),
  /** Why the user holds this paused task. */
  waitingOn: z.string().max(WAITING_ON_MAX).optional(),
  /** The task a paused task waits for, when the Lead named one. */
  waitingOnTaskId: Id.optional(),
  /** The task this one waits for was cancelled or removed, so the wait cannot end. The frame leaves such tasks out. */
  waitGone: z.object({ title: z.string().max(TITLE_MAX).optional() }).optional(),
  needsYouIds: z.array(Id).max(MAX_NEEDS_YOU_KEPT),
  safeguardCount: z.number().int().nonnegative(),
  routineCount: z.number().int().nonnegative(),
  reportOnly: z.boolean(),
});
export type LeadTaskWire = z.infer<typeof LeadTaskWire>;

export const LeadDraftWire = LeadTaskSchema.omit({
  history: true,
  historyDropped: true,
  stall: true,
  todos: true,
  branchesLeft: true,
  earlierTaskIds: true,
  changes: true,
}).extend({
  todos: LeadTodosMetaSchema.omit({ changes: true, pending: true }).optional(),
  handOver: LeadHandOverWire.optional(),
  state: z.literal("draft"),
  firstWords: z.string().max(200),
  needsYouIds: z.array(Id).max(MAX_NEEDS_YOU_KEPT),
  /** What Start or OK authorizes, echoed back so a change since the card was read is refused. */
  digest: z.string().min(1).max(64),
});
export type LeadDraftWire = z.infer<typeof LeadDraftWire>;

export const LeadApprovalWire = LeadApprovalSchema.omit({ permission: true, lineText: true });
export type LeadApprovalWire = z.infer<typeof LeadApprovalWire>;

export const LeadNeedsYouWire = LeadNeedsYouSchema;
export type LeadNeedsYouWire = LeadNeedsYou;

export const LeadWorkerWire = z.object({
  sessionId: Id,
  taskId: Id,
  tool: z.string().min(1).max(64),
  branch: z.string().max(200).nullable(),
  checkoutKind: z.enum(["managed-worktree", "project"]),
  handedOver: z.literal(true).optional(),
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
  via: z.enum(USER_MESSAGE_WIRE_VIA),
  preview: z.string().max(USER_MESSAGE_PREVIEW_MAX + 1),
  triage: LeadMessageTriageSchema.optional(),
  alsoTaskIds: z.array(Id).max(MAX_TASKS_STORED).optional(),
  answerTo: z.object({ needsYouId: Id, question: Str(1, 200) }).optional(),
  handOver: z.object({ sessionId: Id, name: Str(1, 60) }).optional(),
});
export type LeadUserMessageWire = z.infer<typeof LeadUserMessageWire>;

export const LeadDecisionWireSchema = z.object({
  id: Id,
  text: z.string().min(1).max(DECISION_TEXT_MAX),
  quote: z.string().max(200),
  quoteClipped: z.boolean(),
  why: z.string().max(200).optional(),
  scope: LeadDecisionScopeSchema,
  taskId: Id.nullable(),
  scopeBy: z.enum(["lead", "user"]),
  state: LeadDecisionStateSchema,
  replaces: Id.optional(),
  replacedBy: Id.optional(),
  at: Ms,
  endedAt: Ms.optional(),
  endedBy: z.enum(["lead", "user"]).optional(),
});
export type LeadDecisionWire = z.infer<typeof LeadDecisionWireSchema>;

export const LeadTodoItemWire = z.object({
  id: Id,
  title: z.string().min(1).max(TITLE_MAX),
  short: z.string().min(1).max(SHORT_TITLE_MAX),
  /** Rank among open items that are not suggestions; 0 for a suggestion. */
  position: z.number().int().nonnegative(),
  source: LeadTodosMetaSchema.shape.source,
  fromFile: z.string().max(260).optional(),
  link: LeadTodoLinkSchema.optional(),
  foundInTitle: z.string().max(TITLE_MAX).optional(),
  why: z.string().max(200).optional(),
  afterTaskIds: z.array(Id).max(MAX_TASK_DEPS),
  /** Title of the first dependency that is not done. */
  waitsOn: z.string().max(TITLE_MAX).optional(),
  confirmedAt: Ms.optional(),
  needsOk: z.object({ reason: z.string().max(120) }).optional(),
  suggested: z.boolean(),
  handPlaced: z.boolean(),
  ready: z.boolean(),
  orderNote: z.string().max(60).optional(),
  firstMessageId: Id.optional(),
  digest: z.string().min(1).max(64),
});
export type LeadTodoItemWire = z.infer<typeof LeadTodoItemWire>;

/** Never carries goals or commands: the plan card fetches the whole plan on demand. */
export const LeadPlanHeaderWire = z.object({
  id: Id,
  at: Ms,
  status: TodosPlanSchema.shape.status,
  sourceLabel: z.string().max(1000),
  sourceKind: z.enum(["file", "chat", "tracker"]),
  itemCount: z.number().int().nonnegative(),
  itemTitles: z.array(z.string().max(TITLE_MAX)).max(MAX_PLAN_ITEMS),
  questionIds: z.array(Id).max(MAX_PLAN_QUESTIONS),
  askedBy: Id.optional(),
  confirmedAt: Ms.optional(),
  answered: z.number().int().nonnegative(),
});
export type LeadPlanHeaderWire = z.infer<typeof LeadPlanHeaderWire>;

export const LeadChangeSetWire = z.object({
  id: Id,
  at: Ms,
  finishedTaskId: Id.optional(),
  nextUpTaskId: Id.optional(),
  nextUp: TodosChangeSetSchema.shape.nextUp,
  changes: z
    .array(
      z.object({
        kind: TodosChangeKindSchema,
        title: z.string().max(TITLE_MAX),
        why: z.string().max(200).optional(),
        actor: TodosChangeSchema.shape.actor,
        taskId: Id,
      }),
    )
    .max(20),
});
export type LeadChangeSetWire = z.infer<typeof LeadChangeSetWire>;

export const LeadDroppedWire = z.object({
  id: Id,
  title: z.string().max(TITLE_MAX),
  at: Ms,
  by: z.enum(["user", "bridge"]),
  reason: z.string().max(120).optional(),
  leadSuggested: z.string().max(120).optional(),
});
export type LeadDroppedWire = z.infer<typeof LeadDroppedWire>;

export const LeadTodosWire = z.object({
  keepGoing: z.boolean(),
  keepGoingWaits: z.boolean().optional(),
  items: z.array(LeadTodoItemWire).max(MAX_OPEN_TODOS),
  plans: z.array(LeadPlanHeaderWire),
  leftOut: z.array(z.object({ id: Id, text: z.string().max(120), why: z.string().max(80), at: Ms })).max(20),
  changeSets: z.array(LeadChangeSetWire).max(5),
  dropped: z.array(LeadDroppedWire).max(20),
  droppedCount: z.number().int().nonnegative(),
  nextReadyId: Id.optional(),
});
export type LeadTodosWire = z.infer<typeof LeadTodosWire>;

export const LeadAnswerWire = S({
  id: Id,
  taskId: Id,
  at: Ms,
  summary: Str(1, 200),
  reason: Str(1, LEAD_ANSWER_REASON_MAX),
  basis: LeadAnswerBasisWire,
  agentQuestion: Str(1, 200),
});
export type LeadAnswerWire = z.infer<typeof LeadAnswerWire>;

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
      /** Slots taken now, counted by the bridge so the app never recomputes `holdsSlot`. */
      slotsUsed: z.number().int().min(0).max(5),
      workerMode: LeadWorkerModeSchema,
      cleanupAfterDays: LeadCleanupAfterDaysSchema,
      markDoneAfterDays: LeadMarkDoneAfterDaysSchema,
      quietPushes: z.array(LeadQuietPushKindSchema).max(2),
      since: z.number().optional(),
      freshFrom: z.string().optional(),
      freshAt: z.number().optional(),
      /** The user's compaction is running, so lines wait for it to end. */
      compacting: z.boolean().optional(),
    })
    .nullable(),
  tasks: z.array(z.union([LeadTaskWire, LeadDraftWire])).max(MAX_TASKS_STORED),
  approvals: z.array(LeadApprovalWire).max(50),
  needsYou: z.array(LeadNeedsYouWire).max(50),
  workers: z.array(LeadWorkerWire).max(MAX_WORKERS_PER_LEAD * 4),
  userMessages: z.array(LeadUserMessageWire).max(100),
  quiet: z.boolean(),
  // New fields go after `quiet`: the app's mirror gate reads the first enum after this declaration.
  leadAnswers: z.array(LeadAnswerWire).max(WIRE_LEAD_ANSWERS_MAX),
  decisions: z.array(LeadDecisionWireSchema).max(MAX_DECISIONS_STORED),
  todos: LeadTodosWire,
  /** Rows in the done record, which `list_done` pages through; closed tasks are not in `tasks`. */
  doneCount: z.number().int().nonnegative(),
});
export type LeadStateWire = z.infer<typeof LeadStateWireSchema>;

/** `get_evidence` result: one chunk of at most EVIDENCE_CHUNK_BYTES raw bytes, base64 in `data`. */
export const LeadEvidenceChunkSchema = z.object({
  name: Str(1, 200),
  mediaType: Str(1, 100),
  size: z.number().int().nonnegative(),
  offset: z.number().int().nonnegative(),
  data: z.string(),
  eof: z.boolean(),
});
export type LeadEvidenceChunk = z.infer<typeof LeadEvidenceChunkSchema>;

/** `get_task`: the full task without its bridge-only ring. */
export const LeadTaskDetailSchema = LeadTaskSchema.omit({ history: true, historyDropped: true, stall: true, branchesLeft: true, earlierTaskIds: true })
  .extend({ handOver: LeadHandOverWire.optional() });
export type LeadTaskDetail = z.infer<typeof LeadTaskDetailSchema>;

export const DONE_PAGE_MAX = 50;
/** One closed task, kept for good after the store has pruned the task itself. */
export const LeadDoneRecordSchema = z.object({
  id: Id,
  title: z.string().min(1).max(TITLE_MAX),
  summary: z.string().max(120).optional(),
  state: z.enum(["done", "cancelled"]),
  finishedAt: Ms,
  closedAt: Ms,
  /** Absent for a task closed before this was kept. */
  closedBy: z.enum(["user", "timer"]).optional(),
  /** Goals done, of goals live. */
  n: z.number().int().nonnegative(),
  m: z.number().int().nonnegative(),
  /** Branches that still held the work when the task closed. */
  branches: z.array(z.string().max(200)).max(10),
  /** Where merge goals landed the work. */
  mergedInto: z.array(z.string().max(200)).max(5),
  pr: z.string().max(500).optional(),
  noBranch: z.literal(true).optional(),
  /** It ran in the user's own session, so its folder outlives the task. */
  handedOver: z.literal(true).optional(),
  /** The user took their session back, which ended the task. */
  takenBack: z.literal(true).optional(),
  /** `get_answer` still has what the task found. */
  answer: z.literal(true).optional(),
  changes: LeadTaskChangesSchema.optional(),
  /** Copies still on disk after the close. Only when above zero. */
  copiesKept: z.number().int().positive().optional(),
});
export type LeadDoneRecord = z.infer<typeof LeadDoneRecordSchema>;
/** `list_done`: newest first. */
export const LeadDonePageSchema = z.object({
  rows: z.array(LeadDoneRecordSchema).max(DONE_PAGE_MAX),
  total: z.number().int().nonnegative(),
});
export type LeadDonePage = z.infer<typeof LeadDonePageSchema>;

/** One report that proved goals of a task. */
export const LeadAnswerSchema = z.object({
  /** The goals it settled, titled as they were then: the record of a task the store has dropped names none. */
  goals: z.array(z.object({ id: Id, title: z.string() })).min(1),
  /** The agent's own Markdown. */
  text: z.string().min(1),
  /** When the agent sent it: answers are in the order their goals were proved. Absent on an older one. */
  at: Ms.optional(),
  /** The end was too long to keep. */
  endCut: z.literal(true).optional(),
});
export type LeadAnswer = z.infer<typeof LeadAnswerSchema>;
/** `get_answer`, and the file it reads (answers.ts): oldest first. */
export const LeadAnswersSchema = z.object({
  answers: z.array(LeadAnswerSchema).min(1),
  /** Older answers went to make room. */
  olderDropped: z.literal(true).optional(),
});
export type LeadAnswers = z.infer<typeof LeadAnswersSchema>;

/** `get_changes`: the files the task's agents committed. */
export const LeadChangesReplySchema = z.object({
  files: z.array(LeadChangedFileSchema.extend({
    /** What `get_change_diff` takes. */
    id: z.string().min(1).max(64),
  })),
  /** Counts every file, listed or not. */
  totals: LeadTaskChangesSchema.omit({ at: true }),
  notListed: z.number().int().nonnegative(),
});
export type LeadChangesReply = z.infer<typeof LeadChangesReplySchema>;

/** `get_change_diff`: one file's patches. */
export const LeadChangeDiffReplySchema = z.object({
  path: z.string(),
  oldPath: z.string().optional(),
  diff: z.string(),
  truncated: z.literal(true).optional(),
});
export type LeadChangeDiffReply = z.infer<typeof LeadChangeDiffReplySchema>;

export const LeadAdvertSummarySchema = z.object({
  open: z.boolean(),
  status: z.enum(["running", "paused", "stopped", "closed"]),
  sessionId: z.string().optional(),
  /** The tool id of the store's Lead, open or not. */
  tool: z.string().min(1).max(64).optional(),
  tasks: z.number().int().nonnegative(),
  /** Tasks proposed but not started. */
  drafts: z.number().int().nonnegative(),
  /** Finished tasks that ended in an answer; not in `tasks`. */
  answered: z.number().int().positive().optional(),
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

const QuestionAnswer = z.object({
  questionId: Str(1, 8),
  /** The card the question is on: question ids are numbered per card. */
  needsYouId: Id.optional(),
  optionId: Str(1, 8).optional(),
  text: Str(1, USER_TEXT_MAX).optional(),
});
const CardAnswers = z.array(QuestionAnswer).min(1).max(MAX_CARD_QUESTIONS);
/** One OK carries the answers to every card on the plan. */
const PlanAnswers = z.array(QuestionAnswer).min(1).max(MAX_PLAN_QUESTIONS * MAX_CARD_QUESTIONS);

const NeedsYouChoice = z.enum([
  "stop_task", "hand_to_fresh", "restart", "mark_done_anyway",
  "ask_for_proof", "retry", "restart_lead", "cancel_task", "keep_working", "answer", "take", "wake_lead",
]);

export const LeadActionSchema = z.discriminatedUnion("kind", [
  z.object({ kind: z.literal("open"), tool: Str(1, 64), concurrency: z.number().int().min(1).max(5).default(DEFAULT_CONCURRENCY) }),
  z.object({ kind: z.literal("close") }),
  z.object({ kind: z.literal("pause_lead") }),
  z.object({ kind: z.literal("resume_lead") }),
  z.object({ kind: z.literal("stop_all") }),
  z.object({ kind: z.literal("restart_lead") }),
  S({ kind: z.literal("switch_tool"), tool: Str(1, 64) }),
  z.object({ kind: z.literal("compact_lead") }),
  z.object({ kind: z.literal("start_fresh") }),
  z.object({ kind: z.literal("set_concurrency"), concurrency: z.number().int().min(1).max(5) }),
  S({ kind: z.literal("set_worker_mode"), mode: LeadWorkerModeSchema }),
  S({ kind: z.literal("set_cleanup_after"), days: z.union([LeadMarkDoneAfterDaysSchema, z.literal(DEFAULT_CLEANUP_AFTER_DAYS)]) }),
  z.object({ kind: z.literal("say"), text: Str(1, USER_TEXT_MAX), targetTaskId: Id.optional(), replyToTaskId: Id.optional(),
    handOverSessionId: Id.optional() }),
  z.object({ kind: z.literal("rebind_message"), userMessageId: Id, taskId: Id.nullable() }),
  z.object({ kind: z.literal("start_task"), taskId: Id, digest: z.string().min(1).max(64).optional() }),
  z.object({ kind: z.literal("discard_draft"), taskId: Id }),
  z.object({
    kind: z.literal("edit_draft"),
    taskId: Id,
    title: Str(1, TITLE_MAX).optional(),
    short: Str(1, SHORT_TITLE_MAX).optional(),
    goalEdits: z.array(z.object({ goalId: Id, title: Str(1, TITLE_MAX) })).max(MAX_GOALS_PER_TASK).optional(),
    removeGoalIds: z.array(Id).max(MAX_GOALS_PER_TASK).optional(),
    base: Str(1, 200).optional(),
  }),
  z.object({ kind: z.literal("list_branches") }),
  z.object({ kind: z.literal("add_goal"), taskId: Id, text: Str(1, 500) }),
  z.object({ kind: z.literal("add_to_task"), taskId: Id, text: Str(1, USER_TEXT_MAX) }),
  z.object({ kind: z.literal("rename_task"), taskId: Id, title: Str(1, TITLE_MAX) }),
  z.object({ kind: z.literal("move_up"), taskId: Id }),
  S({ kind: z.literal("pause_task"), taskId: Id, waitingOn: Str(1, WAITING_ON_MAX).optional() }),
  S({ kind: z.literal("cancel_wake"), taskId: Id }),
  S({ kind: z.literal("set_quiet_pushes"), kinds: z.array(LeadQuietPushKindSchema).max(2) }),
  z.object({ kind: z.literal("resume_task"), taskId: Id }),
  z.object({ kind: z.literal("cancel_task"), taskId: Id, confirmed: z.boolean() }),
  z.object({ kind: z.literal("close_task"), taskId: Id }),
  z.object({ kind: z.literal("close_preview"), taskId: Id }),
  S({ kind: z.literal("list_kept_copies"), taskId: Id }),
  S({ kind: z.literal("remove_kept_copy"), taskId: Id, copyId: Str(1, 100), seen: Str(1, 64) }),
  S({ kind: z.literal("list_done"), offset: z.number().int().nonnegative().default(0), limit: z.number().int().min(1).max(DONE_PAGE_MAX).default(20) }),
  z.object({ kind: z.literal("reopen_goal"), goalId: Id }),
  z.object({ kind: z.literal("answer_approval"), approvalId: Id, decision: z.enum(["deny", "approve_once"]),
    note: Str(1, PERMISSION_NOTE_MAX).optional() }),
  z.object({ kind: z.literal("answer_needs_you"), needsYouId: Id, choice: NeedsYouChoice,
    text: Str(1, 1000).optional(),
    optionIds: z.array(Str(1, QUESTION_OPTION_ID_MAX)).min(1).max(QUESTION_OPTIONS_MAX).optional(),
    plainOptionIndex: z.number().int().min(0).max(3).optional(),
    answers: CardAnswers.optional(),
  }),
  z.object({ kind: z.literal("drop_goal"), goalId: Id }),
  z.object({ kind: z.literal("step_in"), sessionId: Id }),
  z.object({ kind: z.literal("return_to_lead"), sessionId: Id }),
  S({ kind: z.literal("take_back"), sessionId: Id }),
  S({ kind: z.literal("hand_over_now"), taskId: Id }),
  S({ kind: z.literal("cancel_hand_over"), taskId: Id }),
  z.object({ kind: z.literal("view"), visible: z.boolean() }),
  z.object({ kind: z.literal("get_task"), taskId: Id }),
  z.object({ kind: z.literal("undo_safeguard"), safeguardId: Id }),
  z.object({ kind: z.literal("reset_store") }),
  S({ kind: z.literal("undo_decision"), decisionId: Id }),
  S({ kind: z.literal("set_decision_scope"), decisionId: Id, scope: LeadDecisionScopeSchema, taskId: Id.optional() }),
  S({ kind: z.literal("not_this"), userMessageId: Id }),
  S({ kind: z.literal("make_task_from"), userMessageId: Id }),
  S({ kind: z.literal("confirm_plan"), planId: Id, answers: PlanAnswers.optional() }),
  S({ kind: z.literal("get_plan"), planId: Id }),
  S({
    kind: z.literal("get_evidence"),
    taskId: Id,
    goalId: Id,
    evidenceId: Str(8, 40),
    offset: z.number().int().nonnegative().optional(),
  }),
  S({ kind: z.literal("get_answer"), taskId: Id }),
  S({ kind: z.literal("get_changes"), taskId: Id }),
  S({ kind: z.literal("get_change_diff"), taskId: Id, fileId: Str(1, 64) }),
  S({ kind: z.literal("todo_move"), taskId: Id, toPosition: z.number().int().min(1) }),
  S({ kind: z.literal("todo_drop"), taskId: Id }),
  S({ kind: z.literal("todo_ok"), taskId: Id, digest: z.string().min(1).max(64).optional() }),
  S({ kind: z.literal("todo_keep"), taskId: Id }),
  S({ kind: z.literal("suggestion_add"), taskId: Id }),
  S({ kind: z.literal("suggestion_dismiss"), taskId: Id }),
  S({ kind: z.literal("set_keep_going"), on: z.boolean() }),
  S({ kind: z.literal("next_up_not_now"), changeSetId: Id }),
]);
export type LeadAction = z.infer<typeof LeadActionSchema>;

export const LeadNoticeSchema = z.discriminatedUnion("kind", [
  z.object({
    kind: z.literal("closed"),
    kept: z
      .array(z.object({ taskId: z.string(), title: z.string(), branches: z.array(z.string()).max(10) }))
      .max(50),
  }),
]);
export type LeadNotice = z.infer<typeof LeadNoticeSchema>;

// ---------------------------------------------------------------------------
// Service-facing types
// ---------------------------------------------------------------------------

export type CopyKeptReason = "uncommitted" | "unowned" | "no_branch";
export interface ClosePreview {
  /** Copies whose folders go. */
  removable: number;
  /** Branches left behind by copies whose folders go: not merged, or a branch the user named. */
  branchesKept: string[];
  /** Copies left whole. */
  kept: { branch: string; reason: CopyKeptReason }[];
  /** What closing would drop unanswered: open questions, open approvals and user messages the Lead has not dealt with. One line each. */
  asks: { kind: "question" | "approval" | "message"; text: string }[];
}
/** `list_kept_copies`: the copies a closed task still has on disk. */
export const LeadKeptCopySchema = z.object({
  copyId: Str(1, 100),
  path: Str(1, 1_000),
  /** Null for a copy whose agent never had a branch. */
  branch: z.string().max(200).nullable(),
  /** `free`: nothing would be lost, so Antgrid removes it by itself. `missing`: the folder is no longer there. */
  reason: z.enum(["uncommitted", "no_branch", "unowned", "unreadable", "missing", "held", "free"]),
  /** Files with uncommitted changes, untracked ones included. Left out when a whole repository inside the copy is one of the changes. */
  changedFiles: z.number().int().positive().optional(),
  /** The commit no branch has, for `no_branch` and for an uncommitted copy that is also on no branch. */
  looseCommit: z.string().max(64).optional(),
  /** A session on it is open or running. */
  inUse: z.boolean(),
  /** False for a copy that is not this task's to remove. */
  removable: z.boolean(),
  /** What the user is shown stands for this state of the folder; `remove_kept_copy` is refused once it differs. */
  seen: Str(1, 64),
});
export type LeadKeptCopy = z.infer<typeof LeadKeptCopySchema>;
export const LeadKeptCopiesSchema = z.object({ copies: z.array(LeadKeptCopySchema) });
export type LeadKeptCopies = z.infer<typeof LeadKeptCopiesSchema>;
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
  /** The turn ended to wait for the agent's own background work (BackgroundWaits). */
  awaitingBackground?: boolean;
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
  /** `branch` is absent for a worker that runs in the user's own folder. */
  leadWorker?: { taskId: string; branch?: string; checkoutId?: string };
}

export interface LeadServiceApi {
  readonly projectId: string;
  start(): Promise<void>;
  state(): LeadStoreState;
  wire(): LeadStateWire;
  onChange(fn: () => void): () => void;
  request(action: LeadAction, client: LeadClientInfo): Promise<Record<string, unknown>>;
  tool(caller: { terminalId?: string; secret?: string }, name: unknown, rawArgs: unknown, meta?: { callId?: string }): Promise<LeadToolResult>;
  mintToolSecret(leadSessionId: string, runId: string): string;
  /** Called synchronously before the turn end is forwarded, ahead of {@link onWorkerTurnEnd}. */
  onWorkerTurnEnding(sessionId: string, info: Omit<WorkerTurnEndInfo, "reportTail">): void;
  onWorkerTurnEnd(sessionId: string, info: WorkerTurnEndInfo): void;
  /** The Lead's own turn is ending; a question held for it goes to the user if it was read and not answered. */
  onLeadTurnEnding(sessionId: string, info: Omit<WorkerTurnEndInfo, "reportTail">): void;
  /** The Lead's vendor rewrote its context, so what it was told once may be gone. */
  onLeadCompacted(sessionId: string): void;
  /** The Lead's row is starting on an empty vendor conversation, so it holds nothing it was told before. */
  onLeadConversationStarted(sessionId: string): void;
  onWorkerItem(sessionId: string, at: number): void;
  onWorkerPlan(sessionId: string, entries: ReadonlyArray<{ text: string; status: string }>, at: number): void;
  onWorkerPermissionRequest(sessionId: string, req: WorkerPermissionInfo): "held";
  onWorkerRequestRetracted(sessionId: string, permissionId: string): void;
  onWorkerQuestion(sessionId: string, info: WorkerQuestionInfo): void;
  onWorkerQuestionRetracted(sessionId: string, questionId: string): void;
  onWorkerQuestionAnsweredInSession(sessionId: string, questionId: string, answer: string | string[]): void;
  onWorkerExited(sessionId: string, info: { exitCode: number | null; during?: string }): void;
  /** A worker's driver was stopped on purpose: by a person, the Lead, the bridge or a restart. */
  onWorkerStopped(sessionId: string): void;
  onLeadExited(info: { exitCode: number | null }): void;
  onUserPromptToWorker(sessionId: string, text: string, commandId?: string): void;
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
  /** The persisted launch facts plus the mode the worker runs in now, worked out fresh from the Lead's setting. */
  workerProfile(sessionId: string): (DriverWorkerProfile & { mode: LeadWorkerMode }) | undefined;
  /** Nothing the store holds can be told, so an unknown agent may only look unknown. */
  readonly storeUnreadable: boolean;
  guardContext(): LeadGuardContext;
  isCurrentLeadRow(sessionId: string): boolean;
  toolSecret(leadSessionId: string): { secret: string; runId: string } | undefined;
}
