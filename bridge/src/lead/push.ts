import { logger } from "../logger";
import type { ComposedPush, LeadPushEvent } from "../push/compose";
import { isAnswered, isAnswerNew, type LeadNeedsYouKind, type LeadServiceApi, type LeadStateWire } from "./contracts";
import { needsYouQuestion } from "./lead-advert";
import { clockLabel } from "./turn-outcome";

const log = logger.child({ component: "lead-push" });

type WireTask = LeadStateWire["tasks"][number];

export interface LeadPushPlannerDeps {
  api: Pick<LeadServiceApi, "onChange" | "wire" | "state">;
  projectLabel: () => string;
  send: (composed: ComposedPush, collapseSuffix: string) => void;
}

type NeedsYouRow = LeadStateWire["needsYou"][number];

function eventForKind(kind: LeadNeedsYouKind): Exclude<LeadPushEvent, "done"> {
  switch (kind) {
    case "approval":
    case "no_proof":
    case "cleanup_held":
    case "cancel_confirm":
    case "worker_question":
    case "worker_failed":
    case "lead_question":
      return "needs_you";
    case "worker_exited":
      return "worker_exited";
    case "lead_stopped":
      return "lead_stopped";
    case "lead_unavailable":
      return "lead_unavailable";
    default: {
      const never: never = kind;
      return never;
    }
  }
}

function finish(text: string): string {
  return /[.?!…]$/.test(text) ? text : `${text}.`;
}

/**
 * Turns Lead state changes into phone pushes, one per event. It diffs `wire()`
 * snapshots rather than listening for events: the service has no event stream,
 * and every event worth a push is visible as a transition of the wire.
 */
export class LeadPushPlanner {
  private seeded = false;
  private seedFailed = false;
  private disposed = false;
  private scheduled = false;
  private wasUnreadable = false;
  private readonly seenNeeds = new Set<string>();
  private readonly pushedApprovals = new Set<string>();
  private readonly taskStates = new Map<string, string>();
  private readonly unsubscribe: () => void;

  constructor(private readonly deps: LeadPushPlannerDeps) {
    this.unsubscribe = deps.api.onChange(() => this.schedule());
  }

  /** Takes the current wire as the baseline, so what is already waiting does not ring. */
  seed(): void {
    // Never throws: the service calls this on its start-up path, and a push-side
    // failure must not stop the Lead recovering its work.
    try {
      this.takeBaseline();
      this.seedFailed = false;
    } catch (err) {
      this.seeded = false;
      this.seedFailed = true;
      log.warn("lead push planner seed: %s", err instanceof Error ? err.message : String(err));
    }
  }

  private takeBaseline(): void {
    const w = this.deps.api.wire();
    this.seenNeeds.clear();
    this.pushedApprovals.clear();
    this.taskStates.clear();
    for (const n of w.needsYou) {
      if (n.resolvedAt !== undefined) continue;
      this.seenNeeds.add(n.id);
      if (n.approvalId) this.pushedApprovals.add(n.approvalId);
    }
    for (const a of w.approvals) if (a.state === "open") this.pushedApprovals.add(a.id);
    for (const t of w.tasks) this.taskStates.set(t.id, t.state);
    this.wasUnreadable = !!w.storeUnreadable;
    this.seeded = true;
  }

  dispose(): void {
    this.disposed = true;
    try {
      this.unsubscribe();
    } catch {
      // The service is going away with the planner.
    }
  }

  // Many synchronous mutations give one diff: wire() builds the whole snapshot.
  private schedule(): void {
    if (this.disposed || this.scheduled) return;
    this.scheduled = true;
    queueMicrotask(() => {
      this.scheduled = false;
      if (this.disposed) return;
      // A failed baseline is retried on the next change; diffing without one
      // would announce everything already waiting.
      if (!this.seeded) {
        if (this.seedFailed) this.seed();
        return;
      }
      try {
        this.diff();
      } catch (err) {
        log.warn("lead push planner: %s", err instanceof Error ? err.message : String(err));
      }
    });
  }

  private diff(): void {
    const w = this.deps.api.wire();
    if (w.storeUnreadable) {
      this.wasUnreadable = true;
      return;
    }
    if (this.wasUnreadable) {
      // A store reset replaces everything; announcing its contents would be a burst.
      this.seed();
      return;
    }

    const unresolved = w.needsYou.filter((n) => n.resolvedAt === undefined);
    const live = new Set(unresolved.map((n) => n.id));
    for (const n of unresolved) {
      if (this.seenNeeds.has(n.id)) continue;
      this.seenNeeds.add(n.id);
      if (n.kind === "approval" && n.approvalId && this.pushedApprovals.has(n.approvalId)) continue;
      if (n.approvalId) this.pushedApprovals.add(n.approvalId);
      this.emit(w, eventForKind(n.kind), n.taskId, needsYouQuestion(n, this.deps.api.state()), n);
    }

    const mirrored = new Set(unresolved.map((n) => n.approvalId).filter((id): id is string => !!id));
    for (const a of w.approvals) {
      if (a.state !== "open" || this.pushedApprovals.has(a.id)) continue;
      this.pushedApprovals.add(a.id);
      if (mirrored.has(a.id)) continue;
      this.emit(
        w,
        "needs_you",
        a.taskId,
        a.kind === "lead_prompt" ? "The orchestrator wants to run a command." : "An agent wants to run a command.",
      );
    }

    const present = new Set<string>();
    for (const t of w.tasks) {
      present.add(t.id);
      if (t.state === "done" && this.taskStates.get(t.id) !== "done") this.emitDone(w, t);
      this.taskStates.set(t.id, t.state);
    }
    for (const id of [...this.taskStates.keys()]) if (!present.has(id)) this.taskStates.delete(id);

    for (const id of [...this.seenNeeds]) if (!live.has(id)) this.seenNeeds.delete(id);
  }

  private taskTitle(w: LeadStateWire, taskId: string | null): string {
    if (taskId === null) return `The ${this.deps.projectLabel()} orchestrator`;
    // A question about a to-do item names it: items ride the to-do list, not the task list.
    return w.tasks.find((t) => t.id === taskId)?.title ?? w.todos.items.find((i) => i.id === taskId)?.title ?? "A task";
  }

  private emitDone(w: LeadStateWire, t: WireTask): void {
    const summary = ("doneSummary" in t ? t.doneSummary : undefined)?.trim();
    if (isAnswered(t)) {
      const stored = this.deps.api.state().tasks.find((x) => x.id === t.id);
      if (stored && !isAnswerNew(stored)) {
        this.send(w, "done", t.id, `${t.title} is finished`, summary ? `${finish(summary)} Tap to open.` : "Tap to open.");
        return;
      }
      this.send(w, "done", t.id, `${t.title}: the answer is ready`, summary ? `${finish(summary)} Tap to read it.` : "Tap to read it.");
      return;
    }
    // A task that works in the project folder has no branch to open: like a report-only task, its result is the report.
    const reportOnly = ("reportOnly" in t && t.reportOnly) || ("noBranch" in t && t.noBranch === true);
    const body = summary ? `${finish(summary)} ${reportOnly ? "Tap to read them." : "Tap to open."}` : "Tap to open.";
    this.send(w, "done", t.id, `${t.title} is ready for review`, body);
  }

  private emit(
    w: LeadStateWire,
    event: Exclude<LeadPushEvent, "done">,
    taskId: string | null,
    question: string,
    item?: NeedsYouRow,
  ): void {
    const name = this.taskTitle(w, taskId);
    switch (event) {
      case "needs_you":
        this.send(
          w,
          event,
          taskId,
          taskId === null ? `The ${this.deps.projectLabel()} orchestrator needs you` : `${name} needs you`,
          `${finish(question)} Tap to open.`,
        );
        return;
      case "worker_exited":
        this.send(w, event, taskId, `${name} stopped unexpectedly`, "Its work is kept. Tap to open.");
        return;
      case "lead_stopped":
        this.send(
          w,
          event,
          taskId,
          `The ${this.deps.projectLabel()} orchestrator stopped`,
          "Your tasks finish their current step, then wait. Tap to open.",
        );
        return;
      case "lead_unavailable": {
        const label = this.deps.projectLabel();
        const detail = item?.detail;
        const reason = detail?.reason;
        const resetsAt = typeof detail?.resetsAt === "number" ? detail.resetsAt : undefined;
        const tool = typeof detail?.tool === "string" && detail.tool ? detail.tool : "the agent";
        if (reason === "sign_in") {
          this.send(w, event, taskId, `The ${label} orchestrator can't sign in`, `Sign in to ${tool} on this computer, then wake it.`);
        } else if (reason === "usage_limit") {
          const body = resetsAt !== undefined
            ? `Usage limit, resets ${clockLabel(resetsAt, w.at)}. Your tasks wait. Tap to wake it.`
            : "Usage limit. Your tasks wait. Tap to wake it.";
          this.send(w, event, taskId, `The ${label} orchestrator is unavailable`, body);
        } else {
          this.send(w, event, taskId, `The ${label} orchestrator is unavailable`, "It failed twice. Tap to see why.");
        }
        return;
      }
      default: {
        const never: never = event;
        return never;
      }
    }
  }

  private send(w: LeadStateWire, event: LeadPushEvent, taskId: string | null, title: string, body: string): void {
    // Read now, not from the snapshot the diff started with: a lease that ended
    // in between must let this one through, and a suppressed event is gone for good.
    if (this.deps.api.wire().quiet) {
      log.info("lead push %s suppressed: a local client is viewing", event);
      return;
    }
    // Only done and worker-exit are mutable (a worker-exit card still waits in the app); every other kind that asks for an answer has no setting.
    if ((event === "done" || event === "worker_exited") && this.deps.api.wire().lead?.quietPushes?.includes(event)) {
      log.info("lead push %s muted by the user", event);
      return;
    }
    const composed: ComposedPush = {
      title,
      body,
      kind: "lead",
      leadEvent: event,
      sourceMessageId: crypto.randomUUID(),
      ...(taskId ? { taskId } : {}),
      ...(w.lead?.sessionId ? { terminalId: w.lead.sessionId } : {}),
    };
    this.deps.send(composed, `lead:${taskId ?? "lead"}`);
  }
}
