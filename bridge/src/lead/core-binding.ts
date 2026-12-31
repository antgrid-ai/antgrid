import { createMessage, type AbMessage } from "../protocol";
import { renderSnapshotText } from "../session-inject/structured-adapter";
import {
  REQUEST_REPLAY_MAX,
  REQUEST_REPLAY_TTL_MS,
  STATE_COALESCE_MS,
  type LeadGuardContext,
  type LeadGuardDetail,
  type LeadGuardVerb,
  type LeadStateWire,
  type WorkerPermissionInfo,
} from "./contracts";

/** What `lead:result` carries; a refusal and a success are the same shape on the wire. */
export type LeadResultBody =
  | { ok: true; result: Record<string, unknown> }
  | { ok: false; error: { code: string; message: string; detail?: Record<string, unknown> } };

/** Used when no service can vouch for a task: every `taskClosed` reads as unknown, so a
 *  lead-made worker stays undeletable and unarchivable. */
export const FAIL_CLOSED_GUARD_CONTEXT: LeadGuardContext = {
  taskClosed: () => undefined,
  gatedChatMode: () => false,
  workerLaunchMode: () => undefined,
  permissionOptionKind: () => undefined,
};

/**
 * Trailing coalesce: a burst of changes sends one frame, and the frame is built
 * when it is sent so it reflects the latest state rather than the first change.
 */
export function createLeadStateEmitter(
  send: (w: LeadStateWire) => void,
  ms: number = STATE_COALESCE_MS,
): { schedule(build: () => LeadStateWire): void; dispose(): void } {
  let latest: (() => LeadStateWire) | null = null;
  let timer: ReturnType<typeof setTimeout> | null = null;
  let disposed = false;
  return {
    schedule(build) {
      if (disposed) return;
      latest = build;
      if (timer) return;
      timer = setTimeout(() => {
        timer = null;
        const build = latest;
        latest = null;
        if (!build || disposed) return;
        send(build());
      }, ms);
      timer.unref?.();
    },
    dispose() {
      disposed = true;
      if (timer) clearTimeout(timer);
      timer = null;
      latest = null;
    },
  };
}

const UNCACHED_KINDS: ReadonlySet<string> = new Set(["get_evidence", "get_answer", "get_changes", "get_change_diff"]);

interface ReplayEntry {
  at: number;
  promise: Promise<LeadResultBody>;
}

/**
 * A client that never saw an answer retries the same `requestId`; running the
 * action twice would double a mutation. The key carries the client so one
 * client can never be handed another's result.
 */
export class LeadRequestReplay {
  private readonly entries = new Map<string, ReplayEntry>();
  private readonly ttlMs: number;
  private readonly max: number;
  private readonly now: () => number;

  constructor(opts: { ttlMs?: number; max?: number; now?: () => number } = {}) {
    this.ttlMs = opts.ttlMs ?? REQUEST_REPLAY_TTL_MS;
    this.max = opts.max ?? REQUEST_REPLAY_MAX;
    this.now = opts.now ?? Date.now;
  }

  run(clientKey: string, requestId: string, fn: () => Promise<LeadResultBody>, kind?: string): Promise<LeadResultBody> {
    // These answer with up to a file, a chunk of one or a diff, and running it twice changes nothing,
    // so holding the result would only keep that data in memory for the replay window.
    if (kind !== undefined && UNCACHED_KINDS.has(kind)) return fn();
    const key = `${clientKey}\u0000${requestId}`;
    const at = this.now();
    this.expire(at);
    const known = this.entries.get(key);
    if (known) return known.promise;
    const promise = fn();
    this.entries.set(key, { at, promise });
    // A rejection is not an answer worth replaying; the next try runs again.
    promise.catch(() => {
      if (this.entries.get(key)?.promise === promise) this.entries.delete(key);
    });
    while (this.entries.size > this.max) {
      const oldest = this.entries.keys().next().value;
      if (oldest === undefined) break;
      this.entries.delete(oldest);
    }
    return promise;
  }

  private expire(now: number): void {
    for (const [key, entry] of this.entries) {
      if (now - entry.at < this.ttlMs) break;
      this.entries.delete(key);
    }
  }
}

type AgentPermissionRequestMessage = Extract<AbMessage, { type: "agent:permission-request" }>;

export function permissionInfoFrom(msg: AgentPermissionRequestMessage): WorkerPermissionInfo {
  return {
    permissionId: msg.permissionId,
    // A long command travels as the detail; it is what the user needs to see.
    title: msg.detail ?? msg.title,
    ...(msg.command !== undefined ? { command: msg.command } : {}),
    ...(msg.cwd !== undefined ? { cwd: msg.cwd } : {}),
    options: msg.options,
  };
}

const AGENT_VERBS: ReadonlySet<string> = new Set([
  "agent:prompt", "agent:permission-resolve", "agent:question-resolve", "agent:cancel", "agent:task-stop",
  "agent:set-config", "agent:session-action",
]);
const SESSION_VERBS: ReadonlySet<string> = new Set([
  "session:start", "session:stop", "session:restart", "session:rename", "session:archive", "session:unarchive",
  "session:delete", "session:setup", "session:set-mode", "session:fork",
]);
const TERMINAL_VERBS: ReadonlySet<string> = new Set([
  "terminal:start", "terminal:stop", "terminal:forget", "terminal:input", "terminal:resize",
]);

/** Which guarded verb a frame is, and which row it names; null for every frame the guard does not cover. */
export function guardVerbOf(
  msg: AbMessage,
): { verb: LeadGuardVerb; sessionId: string; detail?: LeadGuardDetail } | null {
  const raw = msg as unknown as Record<string, unknown>;
  const str = (v: unknown): string | undefined => (typeof v === "string" && v.length > 0 ? v : undefined);
  const type = msg.type as string;
  if (AGENT_VERBS.has(type)) {
    const sessionId = str(raw.sessionId);
    if (!sessionId) return null;
    const verb = type as LeadGuardVerb;
    if (type === "agent:set-config") return { verb, sessionId, detail: { key: str(raw.key), value: raw.value } };
    if (type === "agent:permission-resolve") {
      return { verb, sessionId, detail: { permissionId: str(raw.permissionId), optionId: str(raw.optionId) } };
    }
    return { verb, sessionId };
  }
  if (SESSION_VERBS.has(type)) {
    // A fork names its source; the new row is made by the manager.
    const sessionId = str(type === "session:fork" ? raw.sourceSessionId : raw.sessionId);
    return sessionId ? { verb: type as LeadGuardVerb, sessionId } : null;
  }
  if (TERMINAL_VERBS.has(type)) {
    const sessionId = str(raw.terminalId);
    return sessionId ? { verb: type as LeadGuardVerb, sessionId } : null;
  }
  return null;
}

/** The reply a refused frame is owed: `session:*` and `agent:*` have a waiting sender; a terminal frame has none. */
export function refusalReply(msg: AbMessage, r: { code: string; message: string }): AbMessage | null {
  const raw = msg as unknown as Record<string, unknown>;
  if (msg.type.startsWith("session:")) {
    return createMessage("session:result", {
      requestId: typeof raw.requestId === "string" ? raw.requestId : "",
      ok: false,
      error: r.message,
      errorCode: r.code,
    });
  }
  if (msg.type.startsWith("agent:")) {
    return createMessage("agent:error", {
      sessionId: typeof raw.sessionId === "string" ? raw.sessionId : "",
      error: { category: "unknown", message: r.message, retryable: false, raw: { code: r.code } },
    });
  }
  return null;
}

/** Edges only: a row that was running and no longer is. Rows seen for the first time are never "stopped". */
export function runningTransitions(
  prev: ReadonlyMap<string, boolean>,
  rows: readonly { id: string; running: boolean }[],
): { stopped: string[]; next: Map<string, boolean> } {
  const next = new Map<string, boolean>();
  const stopped: string[] = [];
  for (const row of rows) {
    next.set(row.id, row.running);
    if (prev.get(row.id) === true && !row.running) stopped.push(row.id);
  }
  return { stopped, next };
}

const ASSISTANT_PREFIX = "assistant: ";

/**
 * The text of the last assistant message in a transcript snapshot, whole; the Lead's worker handling clips it (report-clip.ts).
 * `since` leaves out what was said before then: a continued conversation replays the user's own part of it with the original times.
 */
export function lastAssistantReport(frames: readonly AbMessage[], since = 0): string {
  let last: AbMessage | undefined;
  const walk = (frame: Record<string, unknown>) => {
    if (frame.type === "agent:transcript-replay") {
      for (const f of (frame.frames as Array<Record<string, unknown>> | undefined) ?? []) walk(f);
      return;
    }
    if (frame.type !== "agent:item-added" && frame.type !== "agent:item-updated") return;
    const item = frame.item as Record<string, unknown> | undefined;
    if (item?.kind === "message" && item.role === "assistant" && typeof item.text === "string" && item.text && !((frame.timestamp as number) < since)) {
      last = frame as unknown as AbMessage;
    }
  };
  for (const f of frames) walk(f as unknown as Record<string, unknown>);
  if (!last) return "";
  const text = renderSnapshotText([last], Number.MAX_SAFE_INTEGER);
  return (text.startsWith(ASSISTANT_PREFIX) ? text.slice(ASSISTANT_PREFIX.length) : text);
}
