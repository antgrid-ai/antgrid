// Pure SDKMessage → agent:* mappers for the Claude Code driver. No SDK runtime
// imports — only plain-object transforms — so these unit-test in isolation
// (mirrors ../codex/mapping.ts).

import type { AgentError } from "../../protocol";
import { agentError } from "../../structured/agent-error";
import type { ToolKind } from "../../structured/tool-card";
import { displayPath, firstLine, shellDisplay, type ToolAction, type ToolDisplay } from "../../structured/tool-display";

type AbItemToolUse = { id: string; name: string; input: any };

export function mapToolKind(sdkToolName: string): ToolKind {
  if (sdkToolName.startsWith("mcp__")) return "mcp";
  switch (sdkToolName) {
    case "Bash": case "PowerShell": return "shell";
    case "Edit": case "Write": case "MultiEdit": case "NotebookEdit": return "edit";
    case "Read": case "NotebookRead": return "read";
    case "Glob": case "Grep": return "search";
    default: return "other";
  }
}

// Plain-language descriptor for a tool call; the app owns the wording and tense.
// Undefined when a required input is missing so the row keeps its raw title.
export function claudeToolDisplay(name: string, input: any, cwd?: string): ToolDisplay | undefined {
  const inp = input && typeof input === "object" ? input : {};
  const str = (v: unknown): string | undefined => (typeof v === "string" && v !== "" ? v : undefined);
  const rel = (v: unknown): string | undefined => {
    const p = str(v);
    return p === undefined ? undefined : displayPath(p, cwd);
  };
  const fl = (v: unknown): string | undefined => {
    const t = str(v);
    return t === undefined ? undefined : firstLine(t);
  };
  const one = (action: ToolAction, target: string | undefined): ToolDisplay | undefined =>
    target === undefined ? undefined : { action, target };
  switch (name) {
    case "Bash":
      if (typeof inp.command !== "string") return undefined;
      return shellDisplay(inp.command, inp.description, cwd, { background: inp.run_in_background === true });
    case "PowerShell":
      if (typeof inp.command !== "string") return undefined;
      return shellDisplay(inp.command, inp.description, cwd, { background: inp.run_in_background === true, windows: true });
    case "Read": case "NotebookRead": return one("read", rel(inp.file_path ?? inp.notebook_path));
    case "Write": return one("write", rel(inp.file_path));
    case "Edit": case "MultiEdit": case "NotebookEdit": return one("edit", rel(inp.file_path ?? inp.notebook_path));
    case "Glob": {
      const target = fl(inp.pattern);
      if (target === undefined) return undefined;
      const scope = rel(inp.path);
      return { action: "search", target, ...(scope !== undefined ? { scope } : {}) };
    }
    case "Grep": {
      const target = fl(inp.pattern);
      if (target === undefined) return undefined;
      const scope = rel(inp.path) ?? str(inp.glob);
      return { action: "search", target, ...(scope !== undefined ? { scope } : {}) };
    }
    case "LS": return { action: "list", target: rel(inp.path ?? ".") ?? "." };
    case "WebFetch": return one("fetch", str(inp.url));
    case "WebSearch": return one("web", fl(inp.query));
    case "Agent": case "Task": return one("task", fl(inp.description));
    case "TodoWrite": return { action: "todo" };
    case "TaskOutput": case "BashOutput": case "BashOutputTool": case "AgentOutput": case "AgentOutputTool":
      return one("output", str(inp.task_id) ?? str(inp.bash_id));
    case "TaskStop": case "KillShell": case "KillBash":
      return one("stop", str(inp.task_id) ?? str(inp.shell_id));
    case "AskUserQuestion": return { action: "ask" };
    case "ExitPlanMode": return { action: "plan" };
  }
  if (name.startsWith("mcp__")) {
    const rest = name.slice(5);
    const i = rest.indexOf("__");
    if (i > 0 && i < rest.length - 2) return { action: "call", target: `${rest.slice(0, i)}/${rest.slice(i + 2)}` };
  }
  return undefined;
}

export function mapAssistantContent(blocks: any[]): {
  text: string; thinking: string; toolUses: AbItemToolUse[];
} {
  let text = "";
  let thinking = "";
  const toolUses: AbItemToolUse[] = [];
  for (const b of Array.isArray(blocks) ? blocks : []) {
    if (b?.type === "text" && typeof b.text === "string") text += b.text;
    else if (b?.type === "thinking" && typeof b.thinking === "string") thinking += b.thinking;
    else if (b?.type === "tool_use") toolUses.push({ id: String(b.id ?? ""), name: String(b.name ?? ""), input: b.input });
  }
  return { text, thinking, toolUses };
}

export interface ClaudeUsageTotals {
  inputTokens: number;
  outputTokens: number;
  cacheReadTokens: number;
  cacheWriteTokens: number;
  totalTokens: number;
}

export function mapUsage(usage: any): ClaudeUsageTotals {
  const inputTokens = usage?.input_tokens ?? 0;
  const outputTokens = usage?.output_tokens ?? 0;
  return {
    inputTokens,
    outputTokens,
    cacheReadTokens: usage?.cache_read_input_tokens ?? 0,
    cacheWriteTokens: usage?.cache_creation_input_tokens ?? 0,
    totalTokens: inputTokens + outputTokens,
  };
}

/**
 * The context one API call leaves behind; undefined for a missing or all-zero
 * usage (synthetic and API-error assistant messages carry zeros and must not
 * zero the meter). Anthropic's input_tokens leaves out the cached prefix, so
 * the cache fields count here; a result's usage sums every call of the turn,
 * so this only holds for one call.
 */
export function contextTokensOf(usage: any): number | undefined {
  const u = mapUsage(usage);
  const t = u.inputTokens + u.outputTokens + u.cacheReadTokens + u.cacheWriteTokens;
  return t > 0 ? t : undefined;
}

// Accumulates per-turn usage into the session-cumulative total (see
// ClaudeDriver.usageTotal). Explicit per-field adds keep the shape checked at
// compile time instead of via a hand-maintained key array.
export function addUsage(total: ClaudeUsageTotals, delta: ClaudeUsageTotals): void {
  total.inputTokens += delta.inputTokens;
  total.outputTokens += delta.outputTokens;
  total.cacheReadTokens += delta.cacheReadTokens;
  total.cacheWriteTokens += delta.cacheWriteTokens;
  total.totalTokens += delta.totalTokens;
}

/** A rejecting `rate_limit_event` the driver saw before the failure. */
export interface ClaudeRateLimit {
  /** Epoch SECONDS, the unit the CLI emits (it renders `new Date(resetsAt * 1000)`). */
  resetsAt?: number;
  now: number;
}

// The result chunk itself never names the cause, so the caller supplies the
// rate-limit snapshot that arrived on the side channel; without one a failure
// stays deliberately coarse.
export function mapFailureError(message: string, limited?: ClaudeRateLimit): AgentError {
  if (!limited) return agentError({ category: "unknown", message, retryable: false });
  const retryAfterMs = limited.resetsAt !== undefined
    ? Math.max(0, limited.resetsAt * 1000 - limited.now)
    : undefined;
  return agentError({
    category: "rate_limited",
    message,
    retryable: true,
    ...(retryAfterMs !== undefined ? { retryAfterMs } : {}),
  });
}

/**
 * `apiError` is the `error` tag the CLI puts on the turn's assistant message;
 * the result chunk itself rarely names the cause. An explicit auth signal wins
 * over a cached limit snapshot because an undated rejection lingers for 30
 * minutes and would otherwise relabel a sign-in failure as a wait.
 */
export function mapResultError(chunk: any, limited?: ClaudeRateLimit, apiError?: string): AgentError {
  // SDKResultError carries `errors: string[]`; an is_error SDKResultSuccess
  // carries the failure text in `result`. Joining errors gives the actual
  // reason instead of the generic subtype fallback.
  const errors: string[] = Array.isArray(chunk?.errors) ? chunk.errors.filter(Boolean) : [];
  const resultText = chunk?.is_error && typeof chunk?.result === "string" ? chunk.result.trim() : "";
  const message = errors.join("; ") || resultText || `turn failed (${chunk?.subtype ?? "error"})`;
  const status = typeof chunk?.api_error_status === "number" ? chunk.api_error_status : undefined;
  const httpStatus = status !== undefined ? { httpStatus: status } : {};
  if (apiError === "authentication_failed" || apiError === "oauth_org_not_allowed" || status === 401) {
    return agentError({ category: "auth", message, retryable: false, ...httpStatus });
  }
  if (limited) return { ...mapFailureError(message, limited), ...httpStatus };
  if (apiError === "rate_limit" || status === 429) {
    return agentError({ category: "rate_limited", message, retryable: true, ...httpStatus });
  }
  if (apiError === "overloaded" || apiError === "server_error" || (status !== undefined && status >= 500)) {
    return agentError({ category: "server_error", message, retryable: true, ...httpStatus });
  }
  if (chunk?.terminal_reason === "prompt_too_long") {
    return agentError({ category: "context_overflow", message, retryable: false, ...httpStatus });
  }
  return agentError({ category: "unknown", message, retryable: false, ...httpStatus });
}
