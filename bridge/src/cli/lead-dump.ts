import { resolveAbDir } from "../antgrid-dir";
import { loadLeadStore } from "../lead/store";
import { isSafeProjectId } from "../project-id";

/**
 * Replaces every string with its length. Ids and enums are strings too, so
 * keys that name one are kept: the dump exists to diagnose shape and state
 * from a log, and must never carry what the user or an agent wrote.
 */
const KEPT_KEYS = new Set([
  "id", "sessionId", "taskId", "goalId", "workerId", "messageId", "firstMessageId", "userMessageId",
  "evidenceId", "approvalId", "tool", "kind", "state", "status", "role", "via", "by", "op", "version",
  "tip", "sha", "attemptId", "runId", "checkoutId",
  "scope", "scopeBy", "replaces", "replacedBy", "endedBy", "sourceMessageId", "decisionIdsSent",
]);

export function redactLeadState(value: unknown, key?: string): unknown {
  if (typeof value === "string") return key !== undefined && KEPT_KEYS.has(key) && value.length <= 64 ? value : `<${value.length} chars>`;
  if (Array.isArray(value)) return value.map((v) => redactLeadState(v, key));
  if (value && typeof value === "object") {
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, redactLeadState(v, k)]));
  }
  return value;
}

export async function runLeadDumpCli(projectId: string): Promise<void> {
  if (!isSafeProjectId(projectId)) {
    process.stderr.write("Not a valid project id.\n");
    process.exitCode = 1;
    return;
  }
  const load = loadLeadStore(resolveAbDir(), projectId);
  const out =
    load.kind === "ok"
      ? { kind: load.kind, fromPrev: load.fromPrev, trimmed: load.trimmed, state: redactLeadState(load.state) }
      : load.kind === "unreadable"
        ? { kind: load.kind, reason: load.reason, detail: `<${load.detail.length} chars>` }
        : { kind: load.kind };
  process.stdout.write(`${JSON.stringify(out, null, 2)}\n`);
}
