import {
  isLeadRow,
  leadOwned,
  type LeadErrorCode,
  type LeadGuardContext,
  type LeadGuardDetail,
  type LeadGuardVerb,
  type LeadRowFields,
} from "./contracts";

type Refusal = { code: LeadErrorCode; message: string };

// The app maps codes, never these strings; they are for logs and the Lead agent.
const MESSAGES: Partial<Record<LeadErrorCode, string>> = {
  LEAD_USE_SAY: "Send it in the lead chat.",
  LEAD_ROW_LOCKED: "This is the lead's own session.",
  LEAD_REMOTE_PROMPT: "Step in on your computer.",
  LEAD_WORKER_GATED: "The lead manages this session.",
};

function refuse(code: LeadErrorCode): Refusal {
  return { code, message: MESSAGES[code] ?? "Not allowed." };
}

const LEAD_LOCKED_VERBS: ReadonlySet<LeadGuardVerb> = new Set<LeadGuardVerb>([
  "agent:permission-resolve", "agent:question-resolve", "agent:session-action",
  "session:start", "session:stop", "session:restart", "session:rename", "session:archive", "session:unarchive",
  "session:delete", "session:setup", "session:set-mode", "session:fork",
  "terminal:start", "terminal:stop", "terminal:forget", "terminal:input", "terminal:resize",
]);

/** One predicate for every path that can act on a session row. `null` allows.
 *  A call the bridge makes for the lead itself passes `internal` and skips the
 *  tables; the caller of an internal start still checks the row is the current
 *  lead, because this predicate cannot see the store. */
export function leadVerbRefusal(
  entry: LeadRowFields & { tool?: string },
  verb: LeadGuardVerb,
  detail: LeadGuardDetail | undefined,
  client: { local: boolean },
  ctx: LeadGuardContext,
  opts?: { internal?: boolean },
): Refusal | null {
  if (opts?.internal) return null;
  const lead = isLeadRow(entry);
  const worker = leadOwned(entry);
  if (!lead && !worker) return null;

  // Both guards also cover the rows a damaged persisted field turned into markers.
  if (verb === "handler:arm" || verb === "bus:start") {
    return refuse(lead ? "LEAD_ROW_LOCKED" : "LEAD_WORKER_GATED");
  }
  return lead ? leadRowVerdict(verb, detail) : workerVerdict(entry, verb, detail, client, ctx);
}

function leadRowVerdict(verb: LeadGuardVerb, detail: LeadGuardDetail | undefined): Refusal | null {
  if (verb === "agent:prompt") return refuse("LEAD_USE_SAY");
  if (verb === "agent:set-config") {
    return detail?.key === "model" || detail?.key === "effort" ? null : refuse("LEAD_ROW_LOCKED");
  }
  return LEAD_LOCKED_VERBS.has(verb) ? refuse("LEAD_ROW_LOCKED") : null;
}

function workerVerdict(
  entry: LeadRowFields & { tool?: string },
  verb: LeadGuardVerb,
  detail: LeadGuardDetail | undefined,
  client: { local: boolean },
  ctx: LeadGuardContext,
): Refusal | null {
  switch (verb) {
    case "agent:prompt":
      return client.local ? null : refuse("LEAD_REMOTE_PROMPT");
    case "agent:permission-resolve": {
      if (!detail?.permissionId || !detail.optionId) return null;
      // An "always" rule would persist in the agent's own settings past the task.
      return ctx.permissionOptionKind(entry.id, detail.permissionId, detail.optionId) === "allow_always"
        ? refuse("LEAD_WORKER_GATED")
        : null;
    }
    case "agent:set-config": {
      if (detail?.key !== "mode") return null;
      const value = detail.value;
      if (typeof value !== "string") return refuse("LEAD_WORKER_GATED");
      return ctx.gatedChatMode(entry.tool, value) || ctx.workerLaunchMode(entry.id) === value
        ? null
        : refuse("LEAD_WORKER_GATED");
    }
    case "session:set-mode":
    case "session:fork":
    case "session:start":
      return refuse("LEAD_WORKER_GATED");
    case "session:delete":
    case "session:archive": {
      // Unknown (no task, unreadable store, damaged marker) must read as not closed.
      const taskId = entry.leadTaskId;
      return taskId !== undefined && ctx.taskClosed(taskId) === true ? null : refuse("LEAD_WORKER_GATED");
    }
    default:
      return null;
  }
}
