// What the owner decided, in their own words, and how the agents working under
// it learn of a change. A decision is only ever recorded from a message the
// owner wrote or an answer they gave; the Lead cites it, it never writes one.

import { randomUUID } from "node:crypto";
import { logger } from "../../logger";
import {
  LeadRefusal,
  MAX_LIVE_DECISIONS_PER_SCOPE,
  MAX_DECISIONS_STORED,
  citesTask,
  decisionSource,
  type LeadDecision,
  type LeadStoreState,
  type UserMessage,
} from "../contracts";
import { findLiveDuplicate, groundedIn, liveDecisionsFor, workersToSync } from "../decisions";
import { ring } from "../store";
import type { LeadCtx } from "../service";
import { renderWorkerDecisionsUpdate } from "../templates";
import { sendThroughGate } from "./workers";
import { findTask, messageById, quoteIn, refuseHeldElsewhere, requireUser, unfinishedForGoal, type Actor, type Result } from "./tasks";

const log = logger.child({ component: "lead" });

const NOT_THE_USERS_WORDS =
  "Only the user's own words can be a decision: a message they wrote or an answer they gave. A hint or a plan card is not.";
const UNGROUNDED =
  "The decision must be in the user's words. If the user only agreed, ask them so their own words or pick say it.";

function decisionMessage(state: LeadStoreState, id: string): UserMessage {
  const m = messageById(state, id);
  if (!decisionSource(m)) throw new LeadRefusal("INVALID_ARGUMENT", NOT_THE_USERS_WORDS);
  return m;
}

/** A decision is only taken back or replaced by words the user said after the ones it rests on; its own source cannot undo it. */
function saidAfterSource(d: LeadStoreState, m: UserMessage, decision: LeadDecision): boolean {
  if (m.id === decision.sourceMessageId) return false;
  const at = d.userMessages.findIndex((x) => x.id === decision.sourceMessageId);
  const here = d.userMessages.findIndex((x) => x.id === m.id);
  return at >= 0 && here >= 0 ? here > at : m.at > decision.at;
}

const NOT_NEWER = "That message is not newer than the one the decision came from. Cite what the user said after it.";

const liveIn = (state: Pick<LeadStoreState, "decisions">, scope: LeadDecision["scope"], taskId: string | null): LeadDecision[] =>
  state.decisions.filter((d) => d.state === "live" && d.scope === scope && (scope !== "task" || d.taskId === taskId));

function scopeLabel(state: LeadStoreState, d: Pick<LeadDecision, "scope" | "taskId">): string {
  if (d.scope === "project") return "every task";
  if (d.scope === "lead") return "how you report to the user";
  const task = d.taskId ? state.tasks.find((t) => t.id === d.taskId) : undefined;
  return task ? `task "${task.title}"` : "no task yet";
}

/** The tasks a change to this decision reaches, for the state block of the event. */
const reachedTaskIds = (d: Pick<LeadDecision, "scope" | "taskId">): string[] => (d.scope === "task" && d.taskId ? [d.taskId] : []);

/** The same rule held by other tasks: one task's copy changing leaves these as they were. */
function otherCopies(d: LeadStoreState, of: LeadDecision): Array<{ decisionId: string; taskId: string; task: string }> {
  if (of.scope !== "task") return [];
  return d.decisions.flatMap((x) =>
    x !== of && x.state === "live" && x.scope === "task" && x.taskId !== null && x.taskId !== of.taskId &&
    x.sourceMessageId === of.sourceMessageId && x.quote === of.quote
      ? [{ decisionId: x.id, taskId: x.taskId, task: d.tasks.find((t) => t.id === x.taskId)?.title ?? "" }]
      : [],
  );
}

function endDecision(d: LeadDecision, state: LeadDecision["state"], at: number, by: "lead" | "user"): void {
  d.state = state;
  d.endedAt = at;
  d.endedBy = by;
}

// ---------------------------------------------------------------------------
// Lead tools
// ---------------------------------------------------------------------------

export async function recordDecision(
  ctx: LeadCtx,
  actor: Actor,
  i: {
    taskId: string | null;
    text: string;
    quote: string;
    userMessageId: string;
    why?: { quote: string; userMessageId: string };
    scope?: "task" | "project" | "lead";
    scopeQuote?: string;
    supersedes?: string;
  },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator records decisions.");
  const out = await ctx.mutate((d) => {
    const m = decisionMessage(d, i.userMessageId);
    const whyMessage = i.why ? decisionMessage(d, i.why.userMessageId) : undefined;
    if (!quoteIn(i.quote, m.text)) {
      throw new LeadRefusal("QUOTE_NOT_FOUND", "That quote is not in the user's message. Copy it verbatim.");
    }
    if (i.why && whyMessage && !quoteIn(i.why.quote, whyMessage.text)) {
      throw new LeadRefusal("QUOTE_NOT_FOUND", "The why quote is not in the user's message. Copy it verbatim.");
    }
    const scope = i.scope ?? "task";
    if (scope === "project") {
      if (i.taskId !== null) throw new LeadRefusal("INVALID_ARGUMENT", "A decision for every task names no task.");
      if (i.scopeQuote === undefined) {
        throw new LeadRefusal("INVALID_ARGUMENT", "A decision for every task needs scopeQuote: the user's words, in the same message, that say so.");
      }
    }
    // How the Lead reports is the Lead's own conduct: it reaches no agent, so it needs no scope quote.
    if (scope === "lead" && i.taskId !== null) throw new LeadRefusal("INVALID_ARGUMENT", "A decision about how you report names no task.");
    if (i.scopeQuote !== undefined && !quoteIn(i.scopeQuote, m.text)) {
      throw new LeadRefusal("QUOTE_NOT_FOUND", "The scope quote is not in the user's message. Copy it verbatim.");
    }
    if (!groundedIn(i.text, i.quote)) throw new LeadRefusal("QUOTE_NOT_FOUND", UNGROUNDED);

    const taskId = scope === "task" ? i.taskId : null;
    if (taskId !== null) {
      const task = findTask(d, taskId);
      unfinishedForGoal(task);
      refuseHeldElsewhere(d, m, taskId);
    }

    const duplicate = findLiveDuplicate(d, { sourceMessageId: m.id, quote: i.quote, scope, taskId });
    if (duplicate) {
      return { decision: duplicate, replaced: undefined, replacedScope: undefined, workers: [] as string[], duplicate: true, others: [] as ReturnType<typeof otherCopies> };
    }

    let old: LeadDecision | undefined;
    if (i.supersedes !== undefined) {
      old = d.decisions.find((x) => x.id === i.supersedes);
      if (!old) throw new LeadRefusal("UNKNOWN_DECISION", "There is no decision with that id.");
      if (old.state !== "live") throw new LeadRefusal("INVALID_ARGUMENT", "That decision is no longer live; there is nothing to supersede.");
      // Another task's copy is the user's rule held there too; ending it from here would change that task unseen.
      if (scope === "task" && old.scope === "task" && old.taskId !== taskId) {
        const owner = d.tasks.find((t) => t.id === old!.taskId);
        throw new LeadRefusal(
          "INVALID_ARGUMENT",
          `That decision belongs to ${owner ? `"${owner.title}"` : "another task"}; give that task's id to supersede it.`,
        );
      }
      if (!saidAfterSource(d, m, old)) throw new LeadRefusal("MESSAGE_NOT_ASKING", NOT_NEWER);
    }
    // The replaced decision frees a place only in the scope it was counted in.
    const frees = old !== undefined && old.scope === scope && (scope !== "task" || old.taskId === taskId) ? 1 : 0;
    if (liveIn(d, scope, taskId).length - frees >= MAX_LIVE_DECISIONS_PER_SCOPE) {
      throw new LeadRefusal("INVALID_ARGUMENT", "Supersede one or ask the user which to drop.");
    }

    const at = ctx.now();
    const decision: LeadDecision = {
      id: randomUUID(),
      text: i.text,
      quote: i.quote,
      sourceMessageId: m.id,
      ...(i.why ? { why: { quote: i.why.quote, sourceMessageId: i.why.userMessageId } } : {}),
      scope,
      taskId,
      ...(scope === "project" && i.scopeQuote !== undefined ? { scopeQuote: i.scopeQuote } : {}),
      scopeBy: "lead",
      ...(taskId !== null && m.taskId !== null && !citesTask(m, taskId) ? { followsMessage: true as const } : {}),
      state: "live",
      ...(old ? { replaces: old.id } : {}),
      at,
    };
    if (old) {
      endDecision(old, "replaced", at, "lead");
      old.replacedBy = decision.id;
    }
    ring.decision(d, decision);
    const reach = [...(taskId === null ? [] : [taskId]), ...(old ? reachedTaskIds(old) : [])];
    const workers = workersToSync(d, scope === "project" || old?.scope === "project" ? "all" : reach).map((w) => w.sessionId);
    return {
      decision,
      replaced: old?.id,
      replacedScope: old ? scopeLabel(d, old) : undefined,
      workers,
      duplicate: false,
      others: old ? otherCopies(d, old) : [],
    };
  });

  if (out.workers.length > 0) await syncWorkerDecisions(ctx, out.workers);
  const { decision } = out;
  return {
    decisionId: decision.id,
    state: "live",
    scope: decision.scope,
    taskId: decision.taskId,
    unused: decision.scope === "task" && decision.taskId === null,
    ...(out.replaced ? { replaced: out.replaced, replacedScope: out.replacedScope } : {}),
    ...(out.duplicate ? { existing: true } : {}),
    workersToUpdate: out.workers.length,
    ...(out.others.length > 0 ? { otherCopies: out.others } : {}),
  };
}

export async function dropDecisionTool(
  ctx: LeadCtx,
  actor: Actor,
  i: { decisionId: string; quote: string; userMessageId: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator drops decisions.");
  const out = await ctx.mutate((d) => {
    const m = decisionMessage(d, i.userMessageId);
    if (!quoteIn(i.quote, m.text)) {
      throw new LeadRefusal("QUOTE_NOT_FOUND", "That quote is not in the user's message. Copy it verbatim.");
    }
    const decision = d.decisions.find((x) => x.id === i.decisionId);
    if (!decision) throw new LeadRefusal("UNKNOWN_DECISION", "There is no decision with that id.");
    if (decision.state !== "live") throw new LeadRefusal("ALREADY_ANSWERED", "That decision is no longer in force.");
    if (!saidAfterSource(d, m, decision)) throw new LeadRefusal("MESSAGE_NOT_ASKING", NOT_NEWER);
    endDecision(decision, "dropped", ctx.now(), "lead");
    return {
      workers: workersToSync(d, decision.scope === "project" ? "all" : reachedTaskIds(decision)).map((w) => w.sessionId),
      others: otherCopies(d, decision),
    };
  });
  if (out.workers.length > 0) await syncWorkerDecisions(ctx, out.workers);
  return { dropped: true, workersToUpdate: out.workers.length, ...(out.others.length > 0 ? { otherCopies: out.others } : {}) };
}

// ---------------------------------------------------------------------------
// The owner's own actions
// ---------------------------------------------------------------------------

export async function undoDecision(ctx: LeadCtx, actor: Actor, a: { decisionId: string }): Promise<Result> {
  requireUser(actor, "undo a decision");
  const out = await ctx.mutate((d) => {
    const decision = d.decisions.find((x) => x.id === a.decisionId);
    if (!decision || decision.state !== "live") throw new LeadRefusal("UNKNOWN_DECISION", "That decision is no longer there.");
    const at = ctx.now();
    endDecision(decision, "undone", at, "user");
    // The cap is not applied: the owner's undo must always put back what they had.
    const old = decision.replaces ? d.decisions.find((x) => x.id === decision.replaces) : undefined;
    let restored: LeadDecision | undefined;
    if (old && old.state === "replaced" && old.replacedBy === decision.id) {
      old.state = "live";
      delete old.endedAt;
      delete old.endedBy;
      delete old.replacedBy;
      restored = old;
    }
    return {
      text: decision.text,
      scope: scopeLabel(d, decision),
      taskIds: reachedTaskIds(decision),
      ...(restored ? { restored: restored.text } : {}),
      // A restored project rule comes back for every task, including those that lost it when it was replaced by a narrower one.
      workers: workersToSync(d, decision.scope === "project" || restored?.scope === "project" ? "all" : [...reachedTaskIds(decision), ...(restored ? reachedTaskIds(restored) : [])]).map((w) => w.sessionId),
    };
  });
  ctx.event(
    "decision_undone",
    { text: out.text, scope: out.scope, ...(out.restored ? { restored: out.restored } : {}) },
    out.taskIds,
  );
  if (out.workers.length > 0) await syncWorkerDecisions(ctx, out.workers);
  return {};
}

export async function setDecisionScope(
  ctx: LeadCtx,
  actor: Actor,
  a: { decisionId: string; scope: "task" | "project" | "lead"; taskId?: string },
): Promise<Result> {
  requireUser(actor, "change a decision's scope");
  const out = await ctx.mutate((d) => {
    const decision = d.decisions.find((x) => x.id === a.decisionId);
    if (!decision || decision.state !== "live") throw new LeadRefusal("UNKNOWN_DECISION", "That decision is no longer there.");
    const before = reachedTaskIds(decision);
    const wasProject = decision.scope === "project";
    if (a.scope === "project" || a.scope === "lead") {
      if (a.taskId !== undefined) throw new LeadRefusal("INVALID_ARGUMENT", "A decision that names no task cannot name one.");
      decision.scope = a.scope;
      decision.taskId = null;
    } else {
      if (a.taskId === undefined) throw new LeadRefusal("INVALID_ARGUMENT", "Name the task this decision is for.");
      unfinishedForGoal(findTask(d, a.taskId));
      decision.scope = "task";
      decision.taskId = a.taskId;
    }
    decision.scopeBy = "user";
    delete decision.scopeQuote;
    // Other tasks' copies of the same words would list the rule twice once it holds for every task.
    if (decision.scope === "project") {
      for (const x of d.decisions) {
        if (x === decision || x.state !== "live" || x.scope !== "task") continue;
        if (x.sourceMessageId !== decision.sourceMessageId || x.quote !== decision.quote) continue;
        endDecision(x, "dropped", ctx.now(), "user");
      }
    }
    const after = reachedTaskIds(decision);
    const reached = wasProject || decision.scope === "project" ? ("all" as const) : [...new Set([...before, ...after])];
    return {
      text: decision.text,
      scope: scopeLabel(d, decision),
      taskIds: after,
      workers: workersToSync(d, reached).map((w) => w.sessionId),
    };
  });
  ctx.event("decision_scope", { text: out.text, scope: out.scope }, out.taskIds);
  if (out.workers.length > 0) await syncWorkerDecisions(ctx, out.workers);
  return {};
}

// ---------------------------------------------------------------------------
// Attaching decisions to tasks (inside the caller's mutate)
// ---------------------------------------------------------------------------

/** Task-scope decisions that belong to no task yet become the task's: those
 *  recorded from the messages it cites, and any the caller names. A decision the
 *  caller names that another task already holds is copied, not moved: the
 *  user's one rule applies to every task it is listed for. Returns the ids the
 *  task now holds from this call, never more than it may hold. */
export function adoptDecisions(
  d: LeadStoreState,
  taskId: string,
  userMessageIds: readonly string[],
  decisionIds?: readonly string[],
): string[] {
  const messages = new Set(userMessageIds);
  const named = new Set(decisionIds ?? []);
  const adopted: string[] = [];
  let room = MAX_LIVE_DECISIONS_PER_SCOPE - liveIn(d, "task", taskId).length;
  const same = (x: LeadDecision, holder: string | null) =>
    findLiveDuplicate(d, { sourceMessageId: x.sourceMessageId, quote: x.quote, scope: "task", taskId: holder });
  for (const x of [...d.decisions]) {
    if (room <= 0) break;
    if (x.state !== "live" || x.scope !== "task" || x.taskId === taskId) continue;
    const wanted = named.has(x.id) || (x.taskId === null && messages.has(x.sourceMessageId));
    if (!wanted || same(x, taskId)) continue;
    // A copy a dropped draft let go is taken before another is made, so the rule is never listed twice.
    let own = x.taskId === null ? x : same(x, null);
    if (!own) {
      own = { ...x, id: randomUUID(), taskId };
      delete own.replaces;
      delete own.replacedBy;
      ring.decision(d, own);
    }
    own.taskId = taskId;
    delete own.followsMessage;
    adopted.push(own.id);
    room--;
  }
  return adopted;
}

/** A task gave up its decisions (a discarded draft, a message taken off it):
 *  they wait, unused, for the next task the same words are bound to. */
export function releaseTaskDecisions(d: LeadStoreState, taskId: string, onlyLeadScopedFromMessageIds?: readonly string[]): void {
  const only = onlyLeadScopedFromMessageIds ? new Set(onlyLeadScopedFromMessageIds) : undefined;
  for (const x of d.decisions) {
    if (x.state !== "live" || x.scope !== "task" || x.taskId !== taskId) continue;
    if (only && !(x.scopeBy === "lead" && only.has(x.sourceMessageId))) continue;
    x.taskId = null;
  }
}

/** A message moved to another task takes along the decisions the Lead scoped
 *  from it, off the tasks it leaves. A task that holds its own copy only because
 *  the Lead named it there keeps it, and a copy that would arrive where the same
 *  rule already is ends instead, so the rule is never listed twice. Returns the
 *  tasks a decision left. */
export function followMessageDecisions(
  d: LeadStoreState,
  messageId: string,
  fromTaskIds: readonly string[],
  toTaskId: string | null,
  at: number,
): string[] {
  const from = new Set(fromTaskIds);
  const left = new Set<string>();
  for (const x of d.decisions) {
    if (x.state !== "live" || x.scope !== "task" || x.scopeBy !== "lead" || x.sourceMessageId !== messageId) continue;
    if (x.taskId === toTaskId || (x.taskId !== null && !from.has(x.taskId) && !x.followsMessage)) continue;
    if (x.taskId !== null) left.add(x.taskId);
    delete x.followsMessage;
    if (findLiveDuplicate(d, { sourceMessageId: x.sourceMessageId, quote: x.quote, scope: "task", taskId: toTaskId })) {
      endDecision(x, "dropped", at, "user");
    } else {
      x.taskId = toTaskId;
    }
  }
  return [...left];
}

// ---------------------------------------------------------------------------
// Telling the agents
// ---------------------------------------------------------------------------

/** Brings each running agent up to date with the decisions in force for its
 *  task. What it was told is recorded only once the line is queued or held, so
 *  a refused line is tried again on the next change. */
export async function syncWorkerDecisions(
  ctx: LeadCtx,
  workerIds: readonly string[],
  render: typeof renderWorkerDecisionsUpdate = renderWorkerDecisionsUpdate,
): Promise<void> {
  for (const workerId of workerIds) {
    try {
      await oneAtATime(ctx, workerId, () => syncOne(ctx, workerId, render));
    } catch (err) {
      // A gone agent or a full queue must not stop the others from hearing.
      if (err instanceof LeadRefusal) {
        log.info({ workerId, code: err.code }, "lead_decisions_not_sent");
        continue;
      }
      ctx.deps.reportError(err, "lead:syncWorkerDecisions");
    }
  }
}

const syncChains = new WeakMap<LeadCtx, Map<string, Promise<void>>>();

/** Syncs for one agent run in turn: each reads what the one before it recorded,
 *  so an older update finishing late can never overwrite what a newer one told. */
function oneAtATime(ctx: LeadCtx, workerId: string, run: () => Promise<void>): Promise<void> {
  let chains = syncChains.get(ctx);
  if (!chains) syncChains.set(ctx, (chains = new Map()));
  const next = (chains.get(workerId) ?? Promise.resolve()).then(run);
  const settled = next.catch(() => undefined);
  chains.set(workerId, settled);
  void settled.then(() => {
    if (chains.get(workerId) === settled) chains.delete(workerId);
  });
  return next;
}

async function syncOne(ctx: LeadCtx, workerId: string, render: typeof renderWorkerDecisionsUpdate): Promise<void> {
  const state = ctx.read();
  const worker = state.workers.find((w) => w.sessionId === workerId);
  if (!worker || worker.gone || !worker.wantRunning) return;
  const task = state.tasks.find((t) => t.id === worker.taskId);
  if (!task || task.closedAt !== undefined || task.state === "done" || task.state === "cancelled") return;

  const live = liveDecisionsFor(state, task.id);
  const liveIds = new Set(live.map((x) => x.id));
  const seen = worker.decisionIdsSeen ?? [];
  const ended = seen
    .filter((id) => !liveIds.has(id))
    .map((id) => state.decisions.find((x) => x.id === id))
    .filter((x): x is LeadDecision => x !== undefined);
  const update = render(live, ended);
  const shown = live.slice(0, live.length - update.omitted).map((x) => x.id);
  // An agent already told about exactly this set is not told again: a restart or
  // a change elsewhere in the project would otherwise cost it a turn for nothing.
  // The whole set is compared and recorded, not only the lines that fit: the
  // message counts what was cut, and recording only what fit would keep the
  // agent listed as out of date however often it is told.
  const sent = new Set(worker.decisionIdsSent ?? []);
  if (sent.size === liveIds.size && [...liveIds].every((id) => sent.has(id))) return;

  const outcome = await sendThroughGate(ctx, task.id, workerId, update.text, { lineIdPrefix: "decisions" });
  if (outcome.status === "refused") {
    log.info({ workerId, code: outcome.code }, "lead_decisions_refused");
    return;
  }
  await ctx.mutate((d) => {
    const w = d.workers.find((x) => x.sessionId === workerId);
    if (!w) return;
    w.decisionIdsSent = live.map((x) => x.id);
    // Only what the agent read can later be named to it as no longer in force,
    // and what this update named as ended is not named again in the next one.
    const told = new Set(ended.map((x) => x.id));
    const kept = (w.decisionIdsSeen ?? []).filter((id) => !told.has(id));
    w.decisionIdsSeen = [...new Set([...kept, ...shown])].slice(-MAX_DECISIONS_STORED);
  });
  if (update.omitted > 0) ctx.event("decisions_not_sent", { t: task.title, count: update.omitted }, [task.id]);
}
