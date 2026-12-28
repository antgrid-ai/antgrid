// The one door a line takes from the Lead to a worker. The guard order itself
// (floor, partition, snapshot, presence) lives in
// `safety/outbound-pipeline.ts`; this file only maps its verdict onto the Lead's
// records, so the two can never disagree about the order.

import { createHash, randomUUID } from "node:crypto";
import { logger } from "../logger";
import { lineKey } from "../line-key";
import { describeWarning } from "../safety/destructive-floor";
import { runOutboundPipeline } from "../safety/outbound-pipeline";
import type { InstructionAuthorization } from "../safety/authorization";
import type { SnapshotLedger } from "../safety/snapshot-ledger";
import type { QueuedLine } from "../session-bus/delivery-queue";
import { COMMAND_MAX, type LeadApproval, type LeadSafeguard, type LeadTask } from "./contracts";
import { renderLeadInstruction, renderUserRelay } from "./templates";

const log = logger.child({ component: "lead" });

export interface OutboundGateDeps {
  /** The WORKER's checkout path: the floor's path rules resolve against it. */
  projectPath: string;
  ledger: SnapshotLedger;
  workerPresent: (sessionId: string) => boolean;
  enqueue: (line: Omit<QueuedLine, "queuedAt">) => { ok: true } | { ok: false; code: "QUEUE_FULL" };
  now?: () => number;
}

/** Marks a line in the delivery queue, so it can be replaced or taken back there. */
export type LineIdPrefix = "decisions" | `goal-dropped:${string}` | `goal-stop:${string}` | `stop-passed:${string}`;

export type GateOutcome =
  /** `savedCopyFor` names the soft-warned text a restore point was saved for, so the
   *  sender learns it from its own tool result instead of a later Lead turn. */
  | { status: "queued"; lineId: string; safeguards: LeadSafeguard[]; savedCopyFor?: string }
  | { status: "held_for_approval"; approval: LeadApproval; safeguards: LeadSafeguard[] }
  | { status: "refused"; code: "WORKER_GONE" | "QUEUE_FULL"; message: string };

/** The one-shot key for an approved HARD line: the whole trimmed text, exactly.
 *  Never `normalizeCommand` and never `lineKey`: a spacing difference is a
 *  different line, and `lineKey` is a 12-character logging digest that two
 *  different lines could share. */
export function leadLineDigest(s: string): string {
  return createHash("sha256").update(s.replace(/\s+$/u, ""), "utf8").digest("hex");
}

const cut = (s: string, max: number): string => (s.length > max ? s.slice(0, max) : s);

/** CR becomes LF because an injected CR submits early on a PTY; the tail is trimmed so
 *  the same line always digests the same. Nothing else about the text is judged. */
export function normalizeOutboundText(text: string): string {
  return text.replace(/\r\n?/g, "\n").replace(/\s+$/u, "");
}

/** The text the outside-project path rule reads: `allowed` and anything under it
 *  drop out. Every other tier still reads the whole line. */
export function pathTextWithout(text: string, allowed: string | undefined): string {
  if (!allowed) return text;
  const escaped = allowed.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  // A `..` step can climb out of the folder, so such a path stays for the rule to judge.
  return text.replace(new RegExp(`${escaped}(?![^\\\\/\\s'"])[^\\s'"]*`, process.platform === "win32" ? "gi" : "g"), (m) =>
    /(^|[\\/])\.\.([\\/]|$)/.test(m.slice(allowed.length)) ? m : " ",
  );
}

export async function gateOutbound(
  deps: OutboundGateDeps,
  input: {
    task: LeadTask;
    workerId: string;
    text: string;
    auth: InstructionAuthorization;
    approvedLines: ReadonlySet<string>;
    lineIdPrefix?: LineIdPrefix;
    /** Whose words the line carries. Every guard runs on the raw text either way. */
    from?: "lead" | "user";
    /** The worker runs in the user's own folder, so the wrapper must not speak of a copy. */
    inProjectFolder?: boolean;
    /** The task's evidence inbox: the one folder outside its checkout the agent is
     *  told it may write, so naming it is no outside-project path. */
    evidenceDir?: string;
  },
): Promise<GateOutcome> {
  const { task, workerId, auth } = input;
  const now = deps.now ?? Date.now;

  const text = normalizeOutboundText(input.text);
  const key = lineKey(text);

  const verdict = await runOutboundPipeline(
    {
      prepareSnapshots: (s, tx, p) => deps.ledger.prepare(s, tx, p),
      releaseOutcomes: (o) => deps.ledger.releaseOutcomes(o),
      stillCurrent: () => deps.workerPresent(workerId),
    },
    {
      sessionId: workerId,
      probe: text,
      pathText: pathTextWithout(text, input.evidenceDir),
      written: text,
      projectPath: deps.projectPath,
      auth,
      hardApproved: input.approvedLines.has(leadLineDigest(text)),
    },
  );

  if (verdict.kind === "hard") {
    const at = now();
    const matched = verdict.warning.matched;
    const approval: LeadApproval = {
      id: randomUUID(),
      taskId: task.id,
      kind: "hard_line",
      command: cut(text, 500),
      hard: true,
      risk: cut(verdict.reason, 200),
      workerId,
      lineText: text,
      createdAt: at,
      state: "open",
    };
    const safeguard: LeadSafeguard = {
      id: randomUUID(),
      at,
      kind: "hard_held",
      routine: false,
      command: cut(matched, COMMAND_MAX),
      description: cut(verdict.reason, 200),
    };
    log.info({ taskId: task.id, workerId, verdict: "hard_held", ...key }, "lead_gate");
    return { status: "held_for_approval", approval, safeguards: [safeguard] };
  }
  if (verdict.kind === "gone") {
    log.info({ taskId: task.id, workerId, verdict: "worker_gone", ...key }, "lead_gate");
    return { status: "refused", code: "WORKER_GONE", message: "The agent is no longer running, so the message was not sent." };
  }

  const { warn, authorized, snapshots } = verdict;
  const lineId = input.lineIdPrefix ? `${input.lineIdPrefix}:${randomUUID()}` : randomUUID();
  const queued = deps.enqueue({
    id: lineId,
    sessionId: workerId,
    kind: "lead-instruction",
    text:
      input.from === "user"
        ? renderUserRelay(task.title, text, input.inProjectFolder === true)
        : renderLeadInstruction({ taskTitle: task.title, text, inProjectFolder: input.inProjectFolder === true }),
  });
  if (!queued.ok) {
    deps.ledger.releaseOutcomes(snapshots);
    log.info({ taskId: task.id, workerId, verdict: "queue_full", ...key }, "lead_gate");
    return { status: "refused", code: "QUEUE_FULL", message: "The agent already has several messages waiting. Wait for it to catch up, then send again." };
  }

  const at = now();
  const routine = warn.length === 0;
  const safeguards: LeadSafeguard[] = [];
  let savedCopy = false;
  deps.ledger.recordOutcomes(workerId, snapshots, [...warn, ...authorized], {
    stored(st) {
      savedCopy = true;
      safeguards.push({
        id: randomUUID(),
        at,
        kind: "snapshot",
        routine,
        command: cut(st.entry.trigger, COMMAND_MAX),
        description: cut(`Saved a restore point before "${st.entry.trigger}".`, 200),
        snapshotId: st.entry.id,
        undoUntil: "next_commit",
      });
    },
    unprotected(trigger, detail) {
      safeguards.push({
        id: randomUUID(),
        at,
        kind: "soft_warning",
        routine: false,
        command: cut(trigger, COMMAND_MAX),
        description: cut(`No restore point was saved: ${detail}`, 200),
      });
    },
    irreversible(w) {
      safeguards.push({
        id: randomUUID(),
        at,
        kind: "soft_warning",
        routine: false,
        command: cut(w.matched, COMMAND_MAX),
        description: cut(describeWarning(w), 200),
      });
    },
  });
  for (const w of [...warn, ...authorized]) {
    safeguards.push({
      id: randomUUID(),
      at,
      kind: "soft_warning",
      routine,
      command: cut(w.matched, COMMAND_MAX),
      description: cut(describeWarning(w), 200),
    });
  }
  log.info(
    { taskId: task.id, workerId, verdict: "queued", warnings: warn.length, authorized: authorized.length, ...key },
    "lead_gate",
  );
  return {
    status: "queued",
    lineId,
    safeguards,
    ...(savedCopy && warn.length > 0 ? { savedCopyFor: cut(warn[0]!.matched, COMMAND_MAX) } : {}),
  };
}
