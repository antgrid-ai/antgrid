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
import { Id, LEAD_LINE_TASK_IDS_MAX, OUTBOX_LEAD_CAP, OUTBOX_WORKER_CAP } from "./contracts";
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
  /** What tells this worker that a stop on its task still holds, when one does. */
  stopNote?(sessionId: string): string | undefined;
  /** A line for a worker was dropped for exhausting its attempts. */
  onWorkerDrop(line: QueuedLine): void;
  now?: () => number;
}

const LINE_QUESTION_IDS_MAX = 16;

// A malformed taskIds costs only the state block, never the owner's queued words.
export const LeadQueuedLineSchema = QueuedLineSchema.extend({
  taskIds: z.array(Id).max(LEAD_LINE_TASK_IDS_MAX).optional().catch(undefined),
  /** The held agent questions whose reports this line carries. Delivering the
   *  line is the only evidence the Lead has seen them, and a Lead turn that ends
   *  hands a held question to the user only once it has been seen. */
  needsYouIds: z.array(Id).max(LINE_QUESTION_IDS_MAX).optional().catch(undefined),
});
export type LeadQueuedLine = z.infer<typeof LeadQueuedLineSchema>;

/** The tasks a line was rendered for, for a caller holding the base line type. */
export function leadLineTaskIds(line: QueuedLine): readonly string[] {
  return (line as LeadQueuedLine).taskIds ?? [];
}

/** The held questions a line carries, for a caller holding the base line type. */
export function leadLineNeedsYouIds(line: QueuedLine): readonly string[] {
  return (line as LeadQueuedLine).needsYouIds ?? [];
}

const OutboxFileSchema = z.object({ lines: z.array(LeadQueuedLineSchema) });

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

export const DECISIONS_LINE = "decisions:";
export const STOP_PASSED_LINE = "stop-passed:";
const isDecisions = (l: QueuedLine): boolean => l.id.startsWith(DECISIONS_LINE);

const isUnsent = (l: QueuedLine): boolean => l.sentAt === undefined;
const isBatchable = (l: QueuedLine): boolean => l.kind === "lead-event" || l.kind === "lead-report";
/** Never evicted or dropped: the owner's words, and the only route a held
 *  question has to the Lead. */
const mustKeep = (l: QueuedLine): boolean => l.kind === "lead-user" || leadLineNeedsYouIds(l).length > 0;

const distinct = (ids: readonly string[]): string[] => [...new Set(ids)];

/** Dedupe and cap the ids once on the way in, so the file reloads them whole
 *  instead of losing them all to the schema's cap. */
function withLineIds(line: QueuedLine): QueuedLine {
  const l = line as LeadQueuedLine;
  if (l.taskIds === undefined && l.needsYouIds === undefined) return line;
  const { taskIds: _t, needsYouIds: _n, ...rest } = l;
  const taskIds = distinct(l.taskIds ?? []).slice(0, LEAD_LINE_TASK_IDS_MAX);
  const needsYouIds = distinct(l.needsYouIds ?? []);
  return {
    ...rest,
    ...(taskIds.length > 0 ? { taskIds } : {}),
    ...(needsYouIds.length > 0 ? { needsYouIds } : {}),
  } as LeadQueuedLine;
}

/** The two lines' ids in first-seen order, or null when the questions would not
 *  fit: a question id cut from its line is a question the Lead is never known
 *  to have seen. Task ids only feed the state block, so the oldest are kept. */
function unionIds(older: QueuedLine, newer: QueuedLine): Pick<LeadQueuedLine, "taskIds" | "needsYouIds"> | null {
  const needsYouIds = distinct([...leadLineNeedsYouIds(older), ...leadLineNeedsYouIds(newer)]);
  if (needsYouIds.length > LINE_QUESTION_IDS_MAX) return null;
  const taskIds = distinct([...leadLineTaskIds(older), ...leadLineTaskIds(newer)]).slice(0, LEAD_LINE_TASK_IDS_MAX);
  return {
    ...(taskIds.length > 0 ? { taskIds } : {}),
    ...(needsYouIds.length > 0 ? { needsYouIds } : {}),
  };
}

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
    incoming: QueuedLine,
  ): { ok: true; next: DeliveryQueueState } | { ok: false; code: "QUEUE_FULL" } => {
    if (s.lines.some((l) => l.id === incoming.id)) return { ok: true, next: s };
    const line = withLineIds(incoming);

    if (!isLeadTarget(line)) {
      if (isDecisions(line)) {
        const stale = s.lines.findIndex((l) => l.sessionId === line.sessionId && isUnsent(l) && isDecisions(l));
        if (stale !== -1) {
          const lines = [...s.lines];
          lines[stale] = { ...lines[stale]!, id: line.id, text: line.text };
          return { ok: true, next: { lines } };
        }
      }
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
        const ids = merged ? unionIds(c, line) : null;
        if (merged && ids) {
          const { taskIds: _t, needsYouIds: _n, ...base } = c as LeadQueuedLine;
          lines[i] = { ...base, kind: merged.kind, text: merged.text, ...ids } as LeadQueuedLine;
          return { ok: true, next: { lines } };
        }
        break;
      }
    }

    lines.push(line);
    const leadLines = () => lines.filter(isLeadTarget);
    while (leadLines().length > OUTBOX_LEAD_CAP) {
      const droppable = (l: QueuedLine, kind: string) => isLeadTarget(l) && isUnsent(l) && l.kind === kind && !mustKeep(l);
      const victim = lines.find((l) => droppable(l, "lead-report")) ?? lines.find((l) => droppable(l, "lead-event"));
      // Nothing droppable: only kept lines or already-submitted ones. A kept
      // line is admitted past the cap; anything else is refused.
      if (!victim) return mustKeep(line) ? { ok: true, next: { lines } } : { ok: false, code: "QUEUE_FULL" };
      if (victim === line) return { ok: false, code: "QUEUE_FULL" };
      lines = lines.filter((l) => l !== victim);
    }
    return { ok: true, next: { lines } };
  };

  /** Everything waiting for a worker goes in as one message: apart, each line costs it a turn, and it acts on the
   *  first before it has read the rest. */
  const join = (waiting: readonly QueuedLine[]): { line: QueuedLine; count: number } | undefined => {
    const head = waiting[0];
    // A head submitted before keeps its own attempts; joined to it, a line never tried could be dropped with it.
    if (!head || isLeadTarget(head) || (head.attempts ?? 0) > 0) return undefined;
    const note = deps.stopNote?.(head.sessionId);
    let text = head.text;
    let count = 1;
    for (const l of waiting.slice(1)) {
      const longer = `${text}\n\n${l.text}`;
      if (longer.length + (note ? note.length + 1 : 0) > MAX_DELIVERY_CHARS) break;
      text = longer;
      count++;
    }
    const taken = waiting.slice(0, count);
    // A decision reads like a go-ahead to an agent waiting at a stop.
    const holds = note !== undefined && taken.some(isDecisions) && !taken.some((l) => l.id.startsWith(STOP_PASSED_LINE));
    if (count === 1 && !holds) return undefined;
    const withNote = holds ? `${text}\n${note}` : text;
    if (withNote.length > MAX_DELIVERY_CHARS) return undefined;
    // Only a message that is nothing but decisions keeps their id, which marks the turn it opens as not the agent's own progress.
    return { line: { ...head, id: (taken.find((l) => !isDecisions(l)) ?? head).id, text: withNote }, count };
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
    join,
    // Kept lines are never dropped, but past the cap they are parked rather
    // than re-injected on a timer, which would stack copies in the composer.
    maxAttempts: () => MAX_SUBMIT_ATTEMPTS,
    keepAtCap: mustKeep,
    onDrop: (l) => {
      if (isLeadTarget(l)) {
        log.warn({ kind: l.kind, attempts: l.attempts }, "lead_delivery_dropped");
        return;
      }
      deps.onWorkerDrop(l);
    },
  });
}
