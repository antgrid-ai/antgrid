import type { AgentItem, AgentError } from "../../protocol";
import type { AgentUsageBreakdown } from "../../structured/normalize";
import { agentError, byName, type ErrorClass } from "../../structured/agent-error";
import {
  compaction, message as messageItem, reasoning, subtask, toolCall,
  type PlanStatus, type ToolStatus,
} from "../../structured/tool-card";
import {
  displayPath, firstLine, isReadOnlyScript, shellDisplay, unwrapShellDetailed,
  type ToolDisplay,
} from "../../structured/tool-display";

// codex CommandExecutionStatus / PatchApplyStatus / McpToolCallStatus all use:
// "inProgress" | "completed" | "failed" | "declined".
function mapToolStatus(s: string | undefined): ToolStatus {
  switch (s) {
    case "inProgress": return "running";
    case "completed": return "completed";
    case "failed": return "error";
    case "declined": return "error";
    default: return "pending";
  }
}

// codex CollabAgentStatus: pendingInit|running|interrupted|completed|errored|shutdown|notFound
function mapSubtaskStatus(s: string | undefined): ToolStatus {
  switch (s) {
    case "inProgress":
    case "running":
    case "pendingInit": return "running";
    case "completed": return "completed";
    case "errored":
    case "failed": return "error";
    case "interrupted":
    case "shutdown":
    case "notFound": return "cancelled";
    default: return "running";
  }
}

// codex TurnPlanStepStatus: "pending" | "inProgress" | "completed".
export function mapPlanStepStatus(s: string | undefined): PlanStatus {
  switch (s) {
    case "inProgress": return "running";
    case "completed": return "completed";
    default: return "pending";
  }
}

/** Map a codex TokenUsageBreakdown to our AgentUsage shape. */
export function mapTokenBreakdown(b: any): AgentUsageBreakdown {
  if (!b || typeof b !== "object") return {};
  return {
    totalTokens: b.totalTokens,
    inputTokens: b.inputTokens,
    outputTokens: b.outputTokens,
    cacheReadTokens: b.cachedInputTokens,
    reasoningTokens: b.reasoningOutputTokens,
  };
}

/** What a commandExecution ran, as a plain script: codex's own parse when it
 *  split the command into exactly one action, else the command with any
 *  `sh -c` / `powershell -Command` wrapper removed. */
export function codexCommandScript(raw: any): string {
  const acts = wellTypedActions(raw?.commandActions);
  if (acts.length === 1) return acts[0].command;
  return unwrapShellDetailed(String(raw?.command ?? "")).script;
}

function wellTypedActions(v: unknown): any[] {
  if (!Array.isArray(v)) return [];
  return v.filter((a) =>
    a && typeof a === "object" && typeof a.command === "string"
    && (a.type === "read" || a.type === "listFiles" || a.type === "search" || a.type === "unknown"));
}

function codexCommandDisplay(raw: any, cwd: string | undefined): ToolDisplay | undefined {
  const rel = (p: unknown) => displayPath(String(p), cwd);
  const { script, powershell } = unwrapShellDetailed(String(raw?.command ?? ""));
  const windows = powershell || /^[A-Za-z]:/.test(String(raw?.cwd ?? ""));
  const acts = wellTypedActions(raw?.commandActions);
  // codex parses the argv, not the shell, and drops tee/xargs/awk and similar
  // from a pipeline it summarises, so its actions are only believed when the
  // whole unwrapped command is read-only.
  if (acts.length > 0 && acts.every((a) => a.type !== "unknown") && isReadOnlyScript(script, { windows })) {
    const a = acts[0];
    let d: ToolDisplay | undefined;
    if (a.type === "read") {
      const p = a.path ?? a.name;
      if (typeof p === "string" && p !== "") d = { action: "read", target: rel(p) };
    } else if (a.type === "listFiles") {
      d = { action: "list", target: rel(a.path ?? ".") };
    } else if (typeof a.query === "string" && a.query !== "") {
      d = {
        action: "search", target: firstLine(a.query),
        ...(typeof a.path === "string" && a.path !== "" ? { scope: rel(a.path) } : {}),
      };
    } else {
      d = { action: "list", target: rel(a.path ?? ".") };
    }
    if (d) {
      if (acts.length > 1) d.more = acts.length - 1;
      return d;
    }
  }
  return shellDisplay(raw?.command, undefined, cwd, { windows });
}

function fileChangeKind(c: any): string {
  const k = c?.kind;
  const t = typeof k === "string" ? k : k?.type;
  return t === "add" || t === "delete" ? t : "update";
}

function fileChangeDisplay(changes: any[], cwd: string | undefined): ToolDisplay | undefined {
  if (changes.length === 0) return undefined;
  const rel = (p: unknown) => displayPath(String(p ?? ""), cwd);
  const first = changes[0];
  const kinds = new Set(changes.map(fileChangeKind));
  const kind = kinds.size === 1 ? fileChangeKind(first) : "update";
  if (changes.length === 1) {
    const to = typeof first?.kind === "object" ? first.kind?.move_path : undefined;
    if (kind === "update" && typeof to === "string" && to !== "") {
      return { action: "move", target: rel(first.path), scope: rel(to) };
    }
  }
  const action = kind === "add" ? "create" : kind === "delete" ? "delete" : "edit";
  return { action, target: rel(first?.path), ...(changes.length > 1 ? { more: changes.length - 1 } : {}) };
}

function webSearchDisplay(raw: any): ToolDisplay | undefined {
  const a = raw?.action;
  // v2 emits camelCase action tags, the legacy event stream snake_case.
  if ((a?.type === "openPage" || a?.type === "open_page" || a?.type === "findInPage" || a?.type === "find_in_page")
    && typeof a.url === "string" && a.url !== "") {
    return { action: "fetch", target: a.url };
  }
  const q = raw?.query ?? a?.query ?? a?.queries?.[0];
  return typeof q === "string" && q.trim() !== "" ? { action: "web", target: firstLine(q) } : undefined;
}

const HIDDEN_ANSWER = "Codex hid this answer.";
const HELPLINE_ANSWER =
  "Codex hid this answer. If you are going through a hard time, you can talk to someone at a helpline: https://findahelpline.com";
const BLOCKED_ANSWER = "Codex blocked this answer.";
const BLOCK_REASON_TEXT: Record<string, string> = {
  protection: "Codex blocked this answer under its safety policy.",
  cyber: "Codex blocked this answer under its cybersecurity policy.",
};

/** The text to show for a codex agentMessage, honouring its moderation
 *  (AgentMessageModeration, app-server 0.171+). A hidden or blocked answer
 *  never carries its original text past this point: the replacement and the
 *  reason are tags, so the wording is ours. The completed snapshot supersedes
 *  streamed deltas app-side, so this also covers text that streamed live. */
function agentMessageText(raw: any): string {
  const text = String(raw.text ?? "");
  const moderation = raw.moderation;
  if (!moderation || typeof moderation !== "object") return text;
  const display = moderation.display;
  if (!display || typeof display !== "object") return text;
  switch (display.mode) {
    case "show": return text;
    case "hide":
      return display.replacement?.kind === "wellbeingPromptHelpline" ? HELPLINE_ANSWER : HIDDEN_ANSWER;
    case "block": {
      const kind = display.reason?.kind;
      return typeof kind === "string" && Object.hasOwn(BLOCK_REASON_TEXT, kind) ? BLOCK_REASON_TEXT[kind] : BLOCKED_ANSWER;
    }
    default:
      // A display mode newer than this mapping: withhold a flagged answer
      // rather than show what codex may have meant to hide.
      return moderation.moderated === true ? HIDDEN_ANSWER : text;
  }
}

/** Map one codex v2 ThreadItem to a normalized AgentItem, or null if ignored. */
export function mapThreadItem(raw: any, ctx: { cwd?: string } = {}): AgentItem | null {
  if (!raw || typeof raw !== "object") return null;
  const itemId: string = raw.id ?? "";
  switch (raw.type) {
    case "agentMessage":
      return messageItem({ itemId, role: "assistant", text: agentMessageText(raw) });
    case "reasoning": {
      // codex carries reasoning in both summary[] and content[]; content is the
      // full text, summary the visible headline. Prefer content, fall back to
      // summary when content is empty (codex often populates only one).
      // content stays a plain "" join (single continuous stream); summary
      // parts are separate paragraphs, matching the live summaryPartAdded
      // separator, so those join with "\n\n".
      const content: string[] = Array.isArray(raw.content) ? raw.content : [];
      const summary: string[] = Array.isArray(raw.summary) ? raw.summary : [];
      const text = content.length > 0 ? content.join("") : summary.join("\n\n");
      return reasoning({ itemId, text });
    }
    case "commandExecution":
      // raw.processId (the OS pid) is deliberately NOT surfaced on the item:
      // under unified exec codex assigns one to every command, foreground
      // included, so it says nothing about background-ness. The backend keys
      // its background registry off it only once a turn ends with the process
      // still alive (see chat-backend's liveExecs/backgroundLive).
      return toolCall({
        itemId, toolKind: "shell",
        status: mapToolStatus(raw.status), title: String(raw.command ?? "shell"),
        rawInput: { command: raw.command, cwd: raw.cwd },
        display: codexCommandDisplay(raw, typeof raw.cwd === "string" ? raw.cwd : ctx.cwd),
        ...(typeof raw.aggregatedOutput === "string" && raw.aggregatedOutput.length > 0
          ? { content: [{ type: "terminal" as const, data: raw.aggregatedOutput }] }
          : {}),
      });
    case "fileChange": {
      const changes: any[] = Array.isArray(raw.changes) ? raw.changes : [];
      return toolCall({
        itemId, toolKind: "edit",
        status: mapToolStatus(raw.status), title: "Edit files",
        display: fileChangeDisplay(changes, ctx.cwd),
        content: changes.map((c) => ({ type: "diff" as const, path: String(c.path ?? ""), newText: String(c.diff ?? "") })),
      });
    }
    case "mcpToolCall":
      return toolCall({
        itemId, toolKind: "mcp",
        status: mapToolStatus(raw.status), title: `${raw.server ?? ""}/${raw.tool ?? ""}`,
        rawInput: raw.arguments, rawOutput: raw.result ?? undefined,
        display: { action: "call", target: `${raw.server ?? ""}/${raw.tool ?? ""}` },
      });
    case "plan":
      // The text-blob plan item is handled in the driver (folded into the same
      // synthetic plan:<turnId> item that turn/plan/updated drives), so the
      // structured step list wins over the blob. Ignored here to avoid a
      // duplicate plan row keyed by codex's own item id.
      return null;
    case "contextCompaction":
      return compaction({ itemId });
    case "collabAgentToolCall": {
      // v1: render the collab tool-call itself as the subtask anchor.
      // codex emits receiver_thread_ids as an ARRAY (Vec<String>); the spawned
      // agent is the first entry. Fall back to the sender when none present.
      const receivers: string[] = Array.isArray(raw.receiverThreadIds) ? raw.receiverThreadIds : [];
      return subtask({
        itemId,
        status: mapSubtaskStatus(raw.status),
        title: String(raw.tool ?? "subagent"),
        agent: receivers[0] ?? raw.senderThreadId,
      });
    }
    case "subAgentActivity":
      return subtask({
        itemId, status: "running",
        title: String(raw.kind ?? "activity"), agent: raw.agentPath ?? raw.agentThreadId,
      });
    case "userMessage": {
      // codex's `text` part carries the user's literal message (mention/skill
      // spans are annotated in-place via text_elements); image/skill/mention
      // also arrive as discrete structured parts. Glue non-text parts with a
      // separating space and give references an `@` sigil so adjacent tokens
      // don't run together into an unreadable blob (was "reviewmain.rs"). Text
      // keeps its own internal spacing.
      const parts: any[] = Array.isArray(raw.content) ? raw.content : [];
      let text = "";
      const glue = (token: string) => {
        if (token.length === 0) return;
        if (text.length > 0 && !/\s$/.test(text)) text += " ";
        text += token;
      };
      for (const c of parts) {
        switch (c?.type) {
          case "text": text += String(c.text ?? ""); break;
          case "image":
          case "localImage": glue("[image]"); break;
          case "skill":
          case "mention": glue(`@${String(c.name ?? "")}`); break;
        }
      }
      return messageItem({ itemId, role: "user", text: text.trimEnd() });
    }
    case "webSearch":
      return toolCall({
        itemId, toolKind: "search", title: String(raw.query ?? "search"),
        display: webSearchDisplay(raw),
      });
    case "imageView":
      return toolCall({
        itemId, toolKind: "read", title: String(raw.path ?? ""),
        display: typeof raw.path === "string" && raw.path !== ""
          ? { action: "view", target: displayPath(raw.path, ctx.cwd) }
          : undefined,
      });
    case "imageGeneration":
      return toolCall({
        itemId, toolKind: "image",
        status: mapToolStatus(raw.status),
        title: typeof raw.revisedPrompt === "string" && raw.revisedPrompt.length > 0
          ? raw.revisedPrompt
          : "Generate image",
      });
    default:
      // Unknown kinds pass through so the app renders a generic row instead of
      // silently dropping the item. rawInput/rawOutput deliberately omitted —
      // arbitrary payloads are unbounded and this rides the relay path.
      return {
        itemId,
        kind: String(raw.type ?? "unknown"),
        ...(typeof raw.text === "string" ? { text: raw.text } : {}),
      };
  }
}

/** Map codex CodexErrorInfo to a normalized AgentError. The app-server sends a
 * unit variant as a bare string ("serverOverloaded") and a variant with data
 * externally tagged ({ httpConnectionFailed: { httpStatusCode: 429 } }), per
 * the schema `codex app-server generate-ts` emits. */
export function mapCodexError(info: any, message: string): AgentError {
  const tag: string = typeof info === "string" ? info : (info?.type ?? Object.keys(info ?? {})[0] ?? "other");
  const variant = info && typeof info === "object" ? info[tag] : undefined;
  const httpStatus: unknown = variant?.httpStatusCode ?? (info && typeof info === "object" ? info.httpStatusCode : undefined);
  const mapped = byName(BY_TAG, tag);
  return agentError({
    category: mapped.category,
    message,
    retryable: mapped.retryable,
    ...(typeof httpStatus === "number" ? { httpStatus } : {}),
    provider: "codex",
    raw: info,
  });
}

const BY_TAG: Record<string, ErrorClass> = {
  contextWindowExceeded: { category: "context_overflow", retryable: false },
  usageLimitExceeded: { category: "quota_exceeded", retryable: false },
  sessionBudgetExceeded: { category: "quota_exceeded", retryable: false },
  rateLimitExceeded: { category: "rate_limited", retryable: true },
  serverOverloaded: { category: "server_error", retryable: true },
  internalServerError: { category: "server_error", retryable: true },
  unauthorized: { category: "auth", retryable: false },
  badRequest: { category: "unknown", retryable: false },
  httpConnectionFailed: { category: "network", retryable: true },
  responseStreamConnectionFailed: { category: "network", retryable: true },
  responseStreamDisconnected: { category: "network", retryable: true },
  sandboxError: { category: "unknown", retryable: false },
};

/** codex TurnStatus -> our turn-end stopReason. */
export function mapTurnStatusToStopReason(status: string): "end_turn" | "cancelled" | "error" {
  switch (status) {
    case "completed": return "end_turn";
    case "interrupted": return "cancelled";
    case "failed": return "error";
    default: return "end_turn";
  }
}
