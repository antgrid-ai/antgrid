import type { AgentItem, AgentError } from "../../protocol";
import type { AgentUsageBreakdown } from "../../structured/normalize";
import { agentError, byName, type ErrorClass } from "../../structured/agent-error";
import {
  compaction, message as messageItem, reasoning, toolCall, toolOutput,
  type PlanStatus, type ToolKind, type ToolStatus,
} from "../../structured/tool-card";
import { displayPath, firstLine, shellDisplay, type ToolDisplay } from "../../structured/tool-display";

/** opencode builtin tool name -> normalized toolKind. */
export function toolKind(name: string): ToolKind {
  switch (name) {
    case "bash":
    case "shell": return "shell";
    case "edit":
    case "write":
    case "patch":
    case "apply_patch": return "edit";
    case "read": return "read";
    case "webfetch":
    case "fetch": return "fetch";
    case "grep":
    case "glob":
    case "list":
    case "ls":
    case "websearch":
    case "codesearch": return "search";
    case "task":
    case "subagent": return "task";
    // MCP tools are namespaced "<server>_<tool>"; bare builtins are not.
    default: return name.includes("_") ? "mcp" : "other";
  }
}

function mapToolStatus(s: string | undefined): ToolStatus {
  switch (s) {
    case "pending": return "pending";
    case "running": return "running";
    case "completed": return "completed";
    case "error": return "error";
    default: return "pending";
  }
}

// opencode todo status: pending | in_progress | completed | cancelled.
function mapTodoStatus(s: string | undefined): PlanStatus {
  switch (s) {
    case "in_progress": return "running";
    case "completed": return "completed";
    case "cancelled": return "cancelled";
    default: return "pending";
  }
}

export function mapPlanEntries(todos: unknown): Array<{ text: string; status: PlanStatus }> {
  return (Array.isArray(todos) ? todos : []).map((t: any) => ({
    text: String(t?.content ?? ""),
    status: mapTodoStatus(t?.status),
  }));
}

/** opencode AssistantMessage.tokens -> our AgentUsage breakdown. */
export function mapTokens(tokens: any): AgentUsageBreakdown {
  if (!tokens || typeof tokens !== "object") return {};
  // input + output + cache.read + cache.write.
  const totalTokens = typeof tokens.total === "number"
    ? tokens.total
    : (tokens.input ?? 0) + (tokens.output ?? 0) + (tokens.cache?.read ?? 0) + (tokens.cache?.write ?? 0);
  return {
    totalTokens,
    inputTokens: tokens.input,
    outputTokens: tokens.output,
    reasoningTokens: tokens.reasoning,
    cacheReadTokens: tokens.cache?.read,
  };
}

// opencode NamedError: { name, data:{ message? } } (or a bare string). An
// OpenCode 2 error arrives with its `type` as the name (v2-events `failure`).
const ERROR_BY_NAME: Record<string, ErrorClass> = {
  ProviderAuthError: { category: "auth", retryable: false },
  MessageAbortedError: { category: "aborted", retryable: false },
  MessageOutputLengthError: { category: "context_overflow", retryable: false },
  "provider.auth": { category: "auth", retryable: false },
  // From 2.4.6 an OpenCode Go 403 for a paused, lapsed or ended subscription
  // carries its own type instead of provider.auth. Only the account owner can
  // fix it, so it stays out of the transient path as provider.auth did.
  "provider.go-access": { category: "auth", retryable: false },
  "provider.rate-limit": { category: "rate_limited", retryable: true },
  // OpenCode retries these itself, so one that ends the turn has outlasted that.
  // The outage may still pass, so a later try can succeed.
  "provider.transport": { category: "network", retryable: true },
  "provider.internal": { category: "server_error", retryable: true },
  // A deadline on a queued job. An HTTP timeout arrives as provider.transport.
  "provider.timeout": { category: "network", retryable: true },
  "provider.quota": { category: "quota_exceeded", retryable: false },
  "provider.go-limit": { category: "quota_exceeded", retryable: false },
  "provider.free-limit": { category: "quota_exceeded", retryable: false },
  "provider.budget-limit": { category: "quota_exceeded", retryable: false },
  "provider.model-budget-limit": { category: "quota_exceeded", retryable: false },
  "provider.chatgpt-limit": { category: "quota_exceeded", retryable: false },
  "provider.chatgpt-workspace-limit": { category: "quota_exceeded", retryable: false },
  // The free allowance is spent while a free model is still selected. The Go
  // subscription itself is in good standing, so this is not go-access's auth.
  "provider.go-active": { category: "quota_exceeded", retryable: false },
  "provider.content-filter": { category: "content_filter", retryable: false },
  "provider.context-overflow": { category: "context_overflow", retryable: false },
  aborted: { category: "aborted", retryable: false },
};

const INVALID_REQUEST = "provider.invalid-request";
const TRANSPORT = "provider.transport";
const INVALID_OUTPUT = "provider.invalid-output";

// OpenCode's own list (model-retry.ts, CERTIFICATE_FAILURE). It sends these as
// provider.transport, but nothing changes until someone fixes the certificate
// or the trust store.
const CERTIFICATE_TEXT =
  /ERR_CERT_|ERR_TLS_CERT_|DEPTH_ZERO_SELF_SIGNED_CERT|SELF_SIGNED_CERT_IN_CHAIN|UNABLE_TO_VERIFY_LEAF_SIGNATURE|UNABLE_TO_GET_ISSUER_CERT|CERT_HAS_EXPIRED|CERT_NOT_YET_VALID|CERT_SIGNATURE_FAILURE|CERT_REVOKED|HOSTNAME_MISMATCH|UNKNOWN_CA|certificate verify failed|self[ -]signed certificate/i;

// A reply cut off by a closed connection shares its type with a reply that does
// not decode, and only the first can come out differently next time.
const CUT_OFF_TEXT = /\bstream ended without finish_reason\b|\bprovider response ended unexpectedly\b/i;

const OVERFLOW_CODE = /"(?:code|type|error_type)"\s*:\s*"(?:context_length_exceeded|model_context_window_exceeded)"/i;
const OVERFLOW_TEXT = [
  /\bcontext[_ ]length[_ ]exceeded\b/i,
  /\bmaximum context length (?:is|of)\b/i,
  /\bexceed(?:s|ed)?\b.{0,40}\bcontext (?:window|length|limit|size)\b/i,
  /\bcontext (?:window|limit)\b.{0,30}\bexceed(?:s|ed)\b/i,
  /\blonger than the model'?s context length\b/i,
  /\bprompt is too long\b/i,
  /\binput is too long for (?:the )?(?:requested|selected) model\b/i,
  /\binput token count\b.{0,40}\bexceeds the maximum\b/i,
  /\btoo large for the model'?s configured input limit\b/i,
  // OpenCode's own overflow list has these too, some of them looser. Its bare
  // "exceeds the limit of N", "too many tokens", "token limit exceeded" and
  // "request_too_large" also match a rate limit, an oversized body or image, or
  // a bad parameter.
  /\bmaximum prompt length is \d/i,
  /\bprompt token count\b.{0,40}\bexceeds the limit of \d/i,
  /\bexceeded model token limit\b/i,
  /\btokens in request more than max tokens allowed\b/i,
  /\btoo large for model with \d+ maximum context length\b/i,
  /\brange of input length should be\b/i,
  /\b(?:tokens|prompt)\b.{0,60}\bis greater than the context length\b/i,
  /\bcontext length is only \d+ tokens\b/i,
  /\binput length\b.{0,40}\bexceeds\b.{0,40}\b(?:context|maximum input) length\b/i,
  /\bprompt (?:too long|exceeds max length)\b/i,
  /\bprompt has [\d,]+ tokens?, but the configured context size is \d/i,
  /\bexceeds (?:the )?maximum allowed input length of \d/i,
];

/** OpenCode 2 sends one type for a full context, an oversized body, too many
 *  attachments and a bad parameter alike, so only the provider's own code or
 *  wording can tell them apart. Prose is read from the message alone: a
 *  response body can echo the user's prompt. */
function isContextOverflow(err: any, message: string): boolean {
  // Some gateways put the overflow code on a request over their byte cap.
  const codeCounts = err?.data?.statusCode !== 413;
  const body = err?.data?.response?.body;
  return (codeCounts && typeof body === "string" && OVERFLOW_CODE.test(body))
    || OVERFLOW_TEXT.some((pattern) => pattern.test(message));
}

/** Whether this failure ends the turn for good: waiting and sending the same
 *  request again cannot succeed. A name we do not know is not final. */
export function isFinalOpencodeFailure(err: any, category: AgentError["category"]): boolean {
  return category === "auth" || category === "context_overflow" || category === "content_filter"
    || err?.name === INVALID_REQUEST
    || (err?.name === TRANSPORT && category === "unknown");
}

function classify(err: any, name: string, message: string): ErrorClass {
  if (name === INVALID_REQUEST && isContextOverflow(err, message)) return ERROR_BY_NAME["provider.context-overflow"]!;
  if (name === TRANSPORT && CERTIFICATE_TEXT.test(message)) return { category: "unknown", retryable: false };
  if (name === INVALID_OUTPUT && CUT_OFF_TEXT.test(message)) return ERROR_BY_NAME[TRANSPORT]!;
  return byName(ERROR_BY_NAME, name);
}

export function mapOpencodeError(err: any): AgentError {
  const name: string = typeof err === "string" ? err : (err?.name ?? "unknown");
  const message: string =
    (err && typeof err === "object" ? (err.data?.message ?? err.message) : undefined) ??
    (typeof err === "string" ? err : "agent error");
  const mapped = classify(err, name, message);
  const retryAfterMs: unknown = err?.data?.retryAfterMs;
  return agentError({
    category: mapped.category, message, retryable: mapped.retryable,
    ...(typeof retryAfterMs === "number" ? { retryAfterMs } : {}),
    provider: "opencode", raw: err,
  });
}

const PATCH_FILE = /^\*\*\* (Update|Add|Delete) File: (.+?)\s*$/gm;

/** What an opencode tool call did, from its input. Undefined while the input is
 *  absent (a v2 part announced before its arguments arrive) or lacks a field the
 *  tool needs. `state.title` is never read: it is the tool's own free text. */
export function opencodeToolDisplay(name: string, input: unknown, cwd?: string): ToolDisplay | undefined {
  if (!input || typeof input !== "object") return undefined;
  const i = input as Record<string, unknown>;
  const str = (v: unknown): string | undefined => (typeof v === "string" && v.trim() !== "" ? v : undefined);
  const rel = (p: string) => displayPath(p, cwd);
  const p = str(i.filePath) ?? str(i.path);
  const tool = name.toLowerCase();
  switch (tool) {
    case "bash":
    case "shell":
      return shellDisplay(i.command, i.description, cwd);
    case "read":
    case "write":
    case "edit":
      return p ? { action: tool, target: rel(p) } : undefined;
    case "grep":
    case "glob": {
      const pattern = str(i.pattern);
      if (!pattern) return undefined;
      const scope = p ? rel(p) : str(i.include);
      return { action: "search", target: firstLine(pattern), ...(scope ? { scope } : {}) };
    }
    case "list":
    case "ls":
      return { action: "list", target: rel(p ?? ".") };
    case "webfetch":
    case "fetch": {
      const url = str(i.url);
      return url ? { action: "fetch", target: url } : undefined;
    }
    case "websearch":
    case "codesearch": {
      const query = str(i.query);
      return query ? { action: "web", target: firstLine(query) } : undefined;
    }
    case "task":
    case "subagent": {
      const description = str(i.description);
      return description ? { action: "task", target: firstLine(description) } : undefined;
    }
    case "todowrite": return { action: "todo" };
    case "question": return { action: "ask" };
    case "patch":
    case "apply_patch": {
      const text = str(i.patchText);
      if (!text) return undefined;
      const hits = [...text.matchAll(PATCH_FILE)];
      if (hits.length === 0) return undefined;
      const action = hits[0]![1] === "Add" ? "create" : hits[0]![1] === "Delete" ? "delete" : "edit";
      return { action, target: rel(hits[0]![2]!), ...(hits.length > 1 ? { more: hits.length - 1 } : {}) };
    }
    default:
      return name.includes("_") ? { action: "call", target: name } : undefined;
  }
}

/** Map one opencode message Part to a normalized AgentItem, or null if ignored. */
export function mapPart(
  part: any,
  role: "assistant" | "user" = "assistant",
  ctx: { cwd?: string } = {},
): AgentItem | null {
  if (!part || typeof part !== "object") return null;
  const itemId: string = part.id ?? "";
  switch (part.type) {
    case "text":
      return messageItem({
        itemId,
        role,
        text: String(part.text ?? ""),
        ...(part.messageID ? { revertTarget: { messageId: String(part.messageID), partId: itemId } } : {}),
      });
    case "reasoning":
      return reasoning({ itemId, text: String(part.text ?? "") });
    case "tool": {
      const kind = toolKind(String(part.tool ?? ""));
      const state = part.state ?? {};
      const display = opencodeToolDisplay(String(part.tool ?? ""), state.input, ctx.cwd);
      return toolCall({
        itemId, toolKind: kind, display,
        status: mapToolStatus(state.status),
        title: String(state.title ?? part.tool ?? "tool"),
        rawInput: state.input,
        ...(state.status === "completed" && typeof state.output === "string"
          ? { content: toolOutput(kind, state.output) }
          : {}),
        ...(state.status === "error" ? { error: mapOpencodeError(state.error) } : {}),
      });
    }
    case "patch": {
      // PatchPart carries changed file paths, not diff text (the diff body is not
      // on the event); emit a per-file diff stub so the UI lists the touched files.
      const files: string[] = Array.isArray(part.files) ? part.files : [];
      const target = files.length > 0 ? displayPath(String(files[0]), ctx.cwd) : undefined;
      return toolCall({
        itemId, toolKind: "edit", status: "completed", title: "Edit files",
        display: target
          ? { action: "edit", target, ...(files.length > 1 ? { more: files.length - 1 } : {}) }
          : undefined,
        content: files.map((f) => ({ type: "diff" as const, path: String(f), newText: "" })),
      });
    }
    case "compaction":
      return compaction({ itemId });
    default:
      // file (attachment), agent, subtask, step-start/finish, snapshot, retry:
      // subtask is handled via session.created; the rest are not v1 item kinds.
      return null;
  }
}
