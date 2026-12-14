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
  aborted: { category: "aborted", retryable: false },
};

export function mapOpencodeError(err: any): AgentError {
  const name: string = typeof err === "string" ? err : (err?.name ?? "unknown");
  const message: string =
    (err && typeof err === "object" ? (err.data?.message ?? err.message) : undefined) ??
    (typeof err === "string" ? err : "agent error");
  const mapped = byName(ERROR_BY_NAME, name);
  return agentError({
    category: mapped.category, message, retryable: mapped.retryable, provider: "opencode", raw: err,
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
        itemId, toolKind: kind,
        ...(display ? { display } : {}),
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
        ...(target
          ? { display: { action: "edit" as const, target, ...(files.length > 1 ? { more: files.length - 1 } : {}) } }
          : {}),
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
