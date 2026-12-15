// The one door a line takes from the Lead to a worker. The guard order itself
// (floor, partition, runaway, snapshot, presence) lives in
// `safety/outbound-pipeline.ts`; this file only maps its verdict onto the Lead's
// records, so the two can never disagree about the order.

import { createHash, randomUUID } from "node:crypto";
import { logger } from "../logger";
import { lineKey } from "../line-key";
import { describeWarning } from "../safety/destructive-floor";
import { checkLineShape } from "../safety/reply-shape";
import { runOutboundPipeline } from "../safety/outbound-pipeline";
import type { InstructionAuthorization } from "../safety/authorization";
import type { SnapshotLedger } from "../safety/snapshot-ledger";
import type { QueuedLine } from "../session-bus/delivery-queue";
import { COMMAND_MAX, type LeadApproval, type LeadSafeguard, type LeadTask } from "./contracts";
import { renderLeadInstruction, renderUserRelay } from "./templates";

const log = logger.child({ component: "lead" });

/** What the gate needs of the runaway guard; `LeadRunawayGuard` satisfies it. */
export interface GateRunaway {
  check(taskId: string, workerId: string, text: string): string | null;
  recordAutoReply(taskId: string, workerId: string, text: string): void;
}

export interface OutboundGateDeps {
  /** The WORKER's checkout path: the floor's path rules resolve against it. */
  projectPath: string;
  runaway: GateRunaway;
  ledger: SnapshotLedger;
  workerPresent: (sessionId: string) => boolean;
  enqueue: (line: Omit<QueuedLine, "queuedAt">) => { ok: true } | { ok: false; code: "QUEUE_FULL" };
  now?: () => number;
}

export type GateOutcome =
  /** `savedCopyFor` names the soft-warned text a restore point was saved for, so the
   *  sender learns it from its own tool result instead of a later Lead turn. */
  | { status: "queued"; lineId: string; safeguards: LeadSafeguard[]; savedCopyFor?: string }
  | { status: "held_for_approval"; approval: LeadApproval; safeguards: LeadSafeguard[] }
  | { status: "refused"; code: "REPLY_SHAPE" | "RUNAWAY" | "WORKER_GONE" | "QUEUE_FULL"; message: string };

/** The one-shot key for an approved HARD line: the whole trimmed text, exactly.
 *  Never `normalizeCommand` and never `lineKey`: a spacing difference is a
 *  different line, and `lineKey` is a 12-character logging digest that two
 *  different lines could share. */
export function leadLineDigest(s: string): string {
  return createHash("sha256").update(s.replace(/\s+$/u, ""), "utf8").digest("hex");
}

const cut = (s: string, max: number): string => (s.length > max ? s.slice(0, max) : s);

export async function gateOutbound(
  deps: OutboundGateDeps,
  input: {
    task: LeadTask;
    workerId: string;
    text: string;
    auth: InstructionAuthorization;
    approvedLines: ReadonlySet<string>;
    /** Marks a line carrying decisions, so the delivery queue can tell it apart. */
    lineIdPrefix?: "decisions";
    /** Whose words the line carries. Every guard runs on the raw text either way. */
    from?: "lead" | "user";
  },
): Promise<GateOutcome> {
  const { task, workerId, auth } = input;
  const now = deps.now ?? Date.now;

  const shape = checkLineShape(input.text);
  if (!shape.ok) {
    log.info({ taskId: task.id, workerId, verdict: "reply_shape", reason: shape.reason }, "lead_gate");
    return { status: "refused", code: "REPLY_SHAPE", message: `The message was not sent: it is ${shape.reason.replace("_", " ")}.` };
  }
  const text = shape.text;
  const key = lineKey(text);

  const verdict = await runOutboundPipeline(
    {
      checkRunaway: (probe) => deps.runaway.check(task.id, workerId, probe),
      prepareSnapshots: (s, tx, p) => deps.ledger.prepare(s, tx, p),
      releaseOutcomes: (o) => deps.ledger.releaseOutcomes(o),
      stillCurrent: () => deps.workerPresent(workerId),
    },
    {
      sessionId: workerId,
      probe: text,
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
      commandExact: false,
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
  if (verdict.kind === "runaway") {
    log.info({ taskId: task.id, workerId, verdict: "runaway", ...key }, "lead_gate");
    return {
      status: "refused",
      code: "RUNAWAY",
      message: "The message was not sent: Antgrid held this task because the messages look like a loop. The user decides whether it continues.",
    };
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
        ? renderUserRelay(task.title, text)
        : renderLeadInstruction({ taskTitle: task.title, text }),
  });
  if (!queued.ok) {
    deps.ledger.releaseOutcomes(snapshots);
    log.info({ taskId: task.id, workerId, verdict: "queue_full", ...key }, "lead_gate");
    return { status: "refused", code: "QUEUE_FULL", message: "The agent already has several messages waiting. Wait for it to catch up, then send again." };
  }

  deps.runaway.recordAutoReply(task.id, workerId, text);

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
