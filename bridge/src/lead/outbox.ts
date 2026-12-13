// The Lead's own delivery queue: the session bus's turn-boundary queue, built
// with the Lead's kinds, its own file and its own admission rules. Same class
// on purpose: "never a line mid-turn, never a line silently lost" is the bus
// queue's hard-won guarantee, and a second implementation would have to earn it
// again.

import { existsSync, readFileSync, renameSync } from "node:fs";
import { join } from "node:path";
import { z } from "zod";
import { atomicWriteFile } from "../discovery";
import { logger } from "../logger";
import { errorName } from "../line-key";
import { MAX_DELIVERY_CHARS } from "../session-bus/delivery";
import {
  MAX_SUBMIT_ATTEMPTS,
  QueuedLineSchema,
  SessionBusDeliveryQueue,
  emptyDeliveries,
  type BusInjectOutcome,
  type DeliveryQueueState,
  type QueuedLine,
} from "../session-bus/delivery-queue";
import { OUTBOX_LEAD_CAP, OUTBOX_WORKER_CAP } from "./contracts";
import { LeadDeliveryKindSchema, eventLinesOf, renderLeadEvent } from "./templates";

const log = logger.child({ component: "lead" });

export interface LeadOutboxDeps {
  abDir: string;
  projectId: string;
  /** `busDeliverable` and the Lead's own gates, supplied by the service. */
  canDeliver(sessionId: string): boolean;
  inject(line: QueuedLine): BusInjectOutcome;
  /** The Lead's session id, so the caps and the merge know which target is which. */
  leadSessionId(): string | undefined;
  /** A line for a worker was dropped for exhausting its attempts. */
  onWorkerDrop(line: QueuedLine): void;
  now?: () => number;
}

const OutboxFileSchema = z.object({ lines: z.array(QueuedLineSchema) });

export function outboxPath(abDir: string, projectId: string): string {
  return join(abDir, "agents", projectId, "lead-outbox.json");
}

/** A parse failure keeps the bytes beside the store and loads empty: what is
 *  lost is at most lines nobody has read yet, which the Lead re-reads from its
 *  state. Failing instead would refuse to start the Lead over a cache. */
function loadOutbox(path: string, now: () => number): DeliveryQueueState {
  if (!existsSync(path)) return emptyDeliveries();
  try {
    const parsed = OutboxFileSchema.parse(JSON.parse(readFileSync(path, "utf8")));
    return { lines: parsed.lines };
  } catch (err) {
    log.warn({ reason: errorName(err) }, "lead_outbox_unreadable");
    try {
      renameSync(path, `${path}.bad-${now()}`);
    } catch (renameErr) {
      log.warn({ reason: errorName(renameErr) }, "lead_outbox_unreadable_keep_failed");
    }
    return emptyDeliveries();
  }
}

function saveOutbox(path: string, s: DeliveryQueueState): void {
  atomicWriteFile(path, JSON.stringify({ lines: s.lines }), { dirMode: 0o700, fileMode: 0o600 });
}

const isUnsent = (l: QueuedLine): boolean => l.sentAt === undefined;
const isBatchable = (l: QueuedLine): boolean => l.kind === "lead-event" || l.kind === "lead-report";

/** Merge two rendered Lead lines into one, or null when it will not fit.
 *  Events batch into a single event list; a report is its own block, so a merge
 *  that includes one keeps the blocks whole, separated by a blank line. */
function mergeText(older: QueuedLine, newer: QueuedLine): { kind: string; text: string } | null {
  if (older.kind === "lead-event" && newer.kind === "lead-event") {
    const a = eventLinesOf(older.text);
    const b = eventLinesOf(newer.text);
    if (a && b) {
      const all = [...a, ...b];
      const text = renderLeadEvent(all);
      // Only a batch the renderer kept whole: a cut one would lose events.
      if (text.length <= MAX_DELIVERY_CHARS && eventLinesOf(text)?.join("\n") === all.join("\n")) return { kind: "lead-event", text };
    }
    return null;
  }
  const text = `${older.text}\n\n${newer.text}`;
  if (text.length > MAX_DELIVERY_CHARS) return null;
  return { kind: "lead-report", text };
}

export function createLeadOutbox(deps: LeadOutboxDeps): SessionBusDeliveryQueue {
  const now = deps.now ?? Date.now;
  const path = outboxPath(deps.abDir, deps.projectId);

  const isLeadTarget = (l: QueuedLine): boolean => {
    const lead = deps.leadSessionId();
    return lead !== undefined ? l.sessionId === lead : l.kind !== "lead-instruction";
  };

  const admit = (
    s: DeliveryQueueState,
    line: QueuedLine,
  ): { ok: true; next: DeliveryQueueState } | { ok: false; code: "QUEUE_FULL" } => {
    if (s.lines.some((l) => l.id === line.id)) return { ok: true, next: s };

    if (!isLeadTarget(line)) {
      const pending = s.lines.filter((l) => l.sessionId === line.sessionId).length;
      if (pending >= OUTBOX_WORKER_CAP) return { ok: false, code: "QUEUE_FULL" };
      return { ok: true, next: { lines: [...s.lines, line] } };
    }

    let lines = [...s.lines];
    if (isBatchable(line)) {
      // The newest unsent batchable line for the Lead, unless a user line was
      // queued after it: merging past one would deliver this fact before words
      // the user sent first.
      for (let i = lines.length - 1; i >= 0; i--) {
        const c = lines[i]!;
        if (!isLeadTarget(c)) continue;
        if (c.kind === "lead-user") break;
        if (!isBatchable(c) || !isUnsent(c)) continue;
        const merged = mergeText(c, line);
        if (merged) {
          lines[i] = { ...c, kind: merged.kind, text: merged.text };
          return { ok: true, next: { lines } };
        }
        break;
      }
    }

    lines.push(line);
    const leadLines = () => lines.filter(isLeadTarget);
    while (leadLines().length > OUTBOX_LEAD_CAP) {
      const victim =
        lines.find((l) => isLeadTarget(l) && isUnsent(l) && l.kind === "lead-report") ??
        lines.find((l) => isLeadTarget(l) && isUnsent(l) && l.kind === "lead-event");
      // Nothing droppable: only user lines (never dropped) or already-submitted
      // ones. A user line is admitted past the cap; anything else is refused.
      if (!victim) return line.kind === "lead-user" ? { ok: true, next: { lines } } : { ok: false, code: "QUEUE_FULL" };
      if (victim === line) return { ok: false, code: "QUEUE_FULL" };
      lines = lines.filter((l) => l !== victim);
    }
    return { ok: true, next: { lines } };
  };

  return new SessionBusDeliveryQueue({
    abDir: deps.abDir,
    projectId: deps.projectId,
    canDeliver: deps.canDeliver,
    inject: deps.inject,
    now,
    load: () => loadOutbox(path, now),
    save: (s) => saveOutbox(path, s),
    kindSchema: LeadDeliveryKindSchema,
    admit,
    // The user's own words are never dropped, but past the cap they are parked
    // rather than re-injected on a timer, which would stack copies in the composer.
    maxAttempts: () => MAX_SUBMIT_ATTEMPTS,
    keepAtCap: (l) => l.kind === "lead-user",
    onDrop: (l) => {
      if (isLeadTarget(l)) {
        log.warn({ kind: l.kind, attempts: l.attempts }, "lead_delivery_dropped");
        return;
      }
      deps.onWorkerDrop(l);
    },
  });
}
