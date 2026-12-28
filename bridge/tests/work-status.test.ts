import { test, expect } from "bun:test";
import { answerRequest, attentionEdges, becameDeliverable, busDeliverable, clientFocusState, clientGone, closeInterruptedTurn, closeTurn, DEFAULT_TURN_IDLE_MS, expireTurns, hookTurnEnd, initialWorkStatus, isIdleAtPrompt, isStaleIdleNudge, noteHookChannelLost, noteHookChannelRestored, openedTurns, reduceWorkStatus, retractProvisionalTurn, sessionFocus, turnActivity, turnOpenFor, turnStart, UNATTRIBUTED_TURN, userReply, type WorkStatusState } from "../src/work-status";
import type { InboundSource } from "../src/message-bus";

/** The two client classes the read state distinguishes: the phone reaches a core
 *  over the relay, the desktop over its loopback socket. */
const APP: InboundSource = "relay";
const DESKTOP: InboundSource = "loopback";
import type { AbMessage } from "../src/protocol";

function push(notificationType: string, sessionId?: string): AbMessage {
  return { id: "m", timestamp: 0, type: "notification:push", notificationType, sessionId } as any;
}
function entry(id: string, extra: Record<string, unknown> = {}) {
  return { id, name: id, createdAt: 0, lastUsedAt: 0, archived: false, running: true, ...extra };
}
function sessionsOf(...entries: Record<string, unknown>[]): AbMessage {
  return { id: "m", timestamp: 0, type: "session:updated", sessions: entries } as any;
}
function sessions(
  running: number,
  opts: { archived?: number; tool?: string; mode?: string } = {},
): AbMessage {
  const per = {
    ...(opts.tool !== undefined ? { tool: opts.tool } : {}),
    ...(opts.mode !== undefined ? { mode: opts.mode } : {}),
  };
  return sessionsOf(
    ...Array.from({ length: running }, (_, i) => entry(`r${i}`, per)),
    ...Array.from({ length: opts.archived ?? 0 }, (_, i) => entry(`a${i}`, { archived: true })),
  );
}
function question(sessionId: string, questionId = "q1"): AbMessage {
  return { id: "m", timestamp: 0, type: "agent:question", sessionId, questionId, kind: "text", prompt: "?" } as any;
}
function permission(sessionId: string, permissionId = "p1"): AbMessage {
  return { id: "m", timestamp: 0, type: "agent:permission-request", sessionId, permissionId, title: "Allow?", options: [] } as any;
}
function retracted(sessionId: string, ids: { permissionId?: string; questionId?: string }): AbMessage {
  return { id: "m", timestamp: 0, type: "agent:request-retracted", sessionId, ...ids } as any;
}
function turnStartFrame(sessionId: string): AbMessage {
  return { id: "m", timestamp: 0, type: "agent:turn-start", sessionId, turnId: "t" } as any;
}
function turnEndFrame(sessionId: string): AbMessage {
  return { id: "m", timestamp: 0, type: "agent:turn-end", sessionId, turnId: "t", stopReason: "end_turn" } as any;
}
function fold(msgs: AbMessage[], from: WorkStatusState = initialWorkStatus): WorkStatusState {
  return msgs.reduce(reduceWorkStatus, from);
}

test("initial state is done", () => {
  expect(initialWorkStatus.status).toBe("done");
});

test("a running session with no turn in flight is done, NOT working", () => {
  // An open chat is not work — only a prompt actually running is.
  expect(fold([sessions(1)]).status).toBe("done");
});

test("a turn in flight yields working", () => {
  expect(fold([sessions(1), turnStartFrame("r0")]).status).toBe("working");
});

test("a turn that ends returns to done while the session stays alive", () => {
  const s = fold([sessions(1), turnStartFrame("r0"), turnEndFrame("r0")]);
  expect(s.status).toBe("done");
  expect(s.runningCount).toBe(1);
});

test("a sibling's turn-end does not close this session's turn", () => {
  const s = fold([sessions(2), turnStartFrame("r0"), turnStartFrame("r1"), turnEndFrame("r1")]);
  expect(s.status).toBe("working");
});

test("archived running sessions do NOT count as working", () => {
  expect(fold([sessions(0, { archived: 2 })]).status).toBe("done");
});

test("permission_request yields attention (the call-to-action)", () => {
  expect(fold([sessions(1), push("permission_request")]).status).toBe("attention");
});

test("error notification yields error", () => {
  expect(fold([sessions(1), push("error")]).status).toBe("error");
});

test("task_complete / idle resolve to done even while a turn looked open", () => {
  expect(fold([sessions(1), turnStartFrame("r0"), push("task_complete")]).status).toBe("done");
  expect(fold([sessions(1), turnStartFrame("r0"), push("idle")]).status).toBe("done");
});

test("a turn-end notification closes the hook-opened turn (terminal-mode sessions)", () => {
  // Terminal-mode sessions have no turn frames: /turn-start opens the turn and
  // the stop hook's task_complete closes it. Without the close the project
  // would stay "working" forever.
  const working = turnStart(fold([sessions(1)]), "r0");
  expect(working.status).toBe("working");
  const ended = reduceWorkStatus(working, push("task_complete", "r0"));
  expect(ended.activeTurns.has("r0")).toBe(false);
});

test("closeTurn ends a hook-based session's turn on a bare Esc, with no stop hook required", () => {
  // Terminal-mode sessions have no cancel RPC — project-core's onInterrupt
  // calls closeInterruptedTurn (built on closeTurn, exercised directly here)
  // once the transcript confirms the Esc actually interrupted the turn (see
  // agent-core.ts' shouldArmInterruptConfirm and interrupt-confirm.ts), rather
  // than waiting on a Stop hook most CLIs never fire for a manual interrupt.
  const working = turnStart(fold([sessions(1)]), "r0");
  expect(working.status).toBe("working");
  const interrupted = closeTurn(working, "r0");
  expect(interrupted.status).toBe("done");
  expect(interrupted.activeTurns.has("r0")).toBe(false);
});

test("closeTurn also clears whatever the session was blocked on", () => {
  const blocked = fold([sessions(1), turnStartFrame("r0"), push("permission_request", "r0")]);
  expect(blocked.status).toBe("attention");
  expect(closeTurn(blocked, "r0").status).toBe("done");
});

test("closeTurn on a session with nothing open is a no-op (SAME object)", () => {
  const idle = fold([sessions(1)]);
  expect(closeTurn(idle, "r0")).toBe(idle);
  // A late/duplicate Esc after the turn already closed is also a no-op.
  const done = fold([sessions(1), turnStartFrame("r0"), turnEndFrame("r0")]);
  expect(closeTurn(done, "r0")).toBe(done);
});

test("closeTurn leaves a sibling session's turn running", () => {
  const s = fold([sessions(2), turnStartFrame("r0"), turnStartFrame("r1")]);
  const interrupted = closeTurn(s, "r0");
  expect(interrupted.sessionStatuses.get("r0")).toBe("done");
  expect(interrupted.sessionStatuses.get("r1")).toBe("working");
});

test("closeInterruptedTurn closes the turn exactly like closeTurn and additionally marks it", () => {
  const working = turnStart(fold([sessions(1)]), "r0");
  const interrupted = closeInterruptedTurn(working, "r0");
  expect(interrupted.status).toBe("done");
  expect(interrupted.activeTurns.has("r0")).toBe(false);
  expect(interrupted.interruptedTurns.has("r0")).toBe(true);
});

test("closeInterruptedTurn on an already-closed turn still marks it (not a no-op)", () => {
  // closeTurn alone is a no-op here, but the mark itself has to land even when
  // there was nothing left for closeTurn to close — a confirmation racing a
  // Stop hook that beat it must still block turnActivity from reopening.
  const idle = fold([sessions(1)]);
  const marked = closeInterruptedTurn(idle, "r0");
  expect(marked.interruptedTurns.has("r0")).toBe(true);
});

test("closeInterruptedTurn is a true no-op (SAME object) the second time", () => {
  const working = turnStart(fold([sessions(1)]), "r0");
  const once = closeInterruptedTurn(working, "r0");
  expect(closeInterruptedTurn(once, "r0")).toBe(once);
});

test("turnActivity cannot reopen a turn closeInterruptedTurn just closed", () => {
  // The race the mark exists for: a catch-all tool-completion hook already in
  // flight when the confirmation lands resolves afterward, and must not undo it.
  const working = turnStart(fold([sessions(1)]), "r0");
  const interrupted = closeInterruptedTurn(working, "r0");
  expect(turnActivity(interrupted, "r0")).toBe(interrupted);
});

test("a fresh turnStart lifts the interrupted mark, so a LATER turnActivity can reopen again", () => {
  const working = turnStart(fold([sessions(1)]), "r0");
  const interrupted = closeInterruptedTurn(working, "r0");
  const restarted = turnStart(interrupted, "r0");
  expect(restarted.interruptedTurns.has("r0")).toBe(false);
  // An ordinary turn-end for this new turn, then a tool-completion hook — with
  // the mark lifted, this reopens rather than staying a no-op the way it did
  // right after the interrupt.
  const closedOrdinary = closeTurn(restarted, "r0");
  expect(turnActivity(closedOrdinary, "r0").activeTurns.has("r0")).toBe(true);
});

test("a submitted keystroke that opens a new turn lifts the interrupted mark", () => {
  const keystroked = fold([sessions(1, { tool: "cursor-agent" })]);
  const working = turnStart(keystroked, "r0");
  const interrupted = closeInterruptedTurn(working, "r0");
  const resubmitted = userReply(interrupted, "r0", { submitted: true, typed: true });
  expect(resubmitted.interruptedTurns.has("r0")).toBe(false);
});

test("a stopped session's interrupted mark is pruned, not carried forever", () => {
  const working = turnStart(fold([sessions(1)]), "r0");
  const interrupted = closeInterruptedTurn(working, "r0");
  const stopped = fold([sessions(0)], interrupted);
  expect(stopped.interruptedTurns.size).toBe(0);
});

test("awaiting_input yields attention when the turn hasn't resolved yet (a genuine mid-turn block)", () => {
  expect(fold([sessions(1), push("awaiting_input")]).status).toBe("attention");
});

test("awaiting_input after task_complete is a stale nudge and is ignored (stays done)", () => {
  const done = fold([sessions(1), push("task_complete")]);
  expect(done.status).toBe("done");
  const after = reduceWorkStatus(done, push("awaiting_input"));
  expect(after.status).toBe("done");
  expect(after).toBe(done);
});

test("a new session does NOT clear an active awaiting_input (sibling session still blocked)", () => {
  const blocked = fold([sessions(1), push("awaiting_input")]);
  expect(blocked.status).toBe("attention");
  expect(reduceWorkStatus(blocked, sessions(2)).status).toBe("attention");
});

test("a turn-start clears a stale awaiting_input (question answered, work resumed)", () => {
  const blocked = fold([sessions(1), push("awaiting_input")]);
  expect(blocked.status).toBe("attention");
  expect(turnStart(blocked, "r0").status).toBe("working");
});

// ── isStaleIdleNudge (the shared predicate) ─────────────────────────────────
//
// The same question the fold above asks itself, exported so the /handler-event
// path drops the nudge before the core spends a pass on it. One definition, so the two paths cannot drift.

test("isStaleIdleNudge is true only after this session's OWN task_complete", () => {
  expect(isStaleIdleNudge(fold([sessions(1), push("task_complete", "r0")]), "r0")).toBe(true);
  expect(isStaleIdleNudge(fold([sessions(1), push("awaiting_input", "r0")]), "r0")).toBe(false);
  expect(isStaleIdleNudge(fold([sessions(1)]), "r0")).toBe(false);
});

test("a recorded permission_request is never stale", () => {
  // The paired /notify races the /handler-event POST and re-files the same hook
  // firing as permission_request whenever its message isn't the waiting nudge.
  // If that lands first it must UNLATCH the window — a genuine permission block
  // dropped here has no further event able to raise it.
  const s = fold([sessions(1), push("task_complete", "r0"), push("permission_request", "r0")]);
  expect(isStaleIdleNudge(s, "r0")).toBe(false);
});

test("isStaleIdleNudge never reads the unattributed fallback", () => {
  // Mirrors the attributed-vs-fallback rule the fold's own stale check keeps:
  // a config-`terminals:` slot finishing must not silence a real first block on
  // a session that has recorded nothing of its own.
  const s = fold([sessions(2), push("task_complete", "service-terminal-1")]);
  expect(s.notifications.get("")).toBe("task_complete");
  expect(isStaleIdleNudge(s, "r1")).toBe(false);
});

test("a turn-start closes the suppression window", () => {
  const done = fold([sessions(1), push("task_complete", "r0")]);
  expect(isStaleIdleNudge(turnStart(done, "r0"), "r0")).toBe(false);
});

test("a keystroke-inferred turn start also closes the window", () => {
  // An agent with no turn-start hook (cursor-agent) opens its turn off a
  // submitted keystroke — that has to unlatch the window too, or their whole
  // next turn is unsupervised.
  const done = fold([sessions(1, { tool: "cursor-agent" }), push("task_complete", "r0")]);
  const typed = userReply(done, "r0", { typed: true });
  expect(isStaleIdleNudge(userReply(typed, "r0", { submitted: true }), "r0")).toBe(false);
});

// ── isIdleAtPrompt (what /notify absorbs) ───────────────────────────────────

test("isIdleAtPrompt holds on an open turn with nothing waiting on the user", () => {
  // A typed prompt abandoned for a local /compact opens a turn and fires no
  // Stop; the agent's idle nudge 60s later is the only word that it is idle.
  expect(isIdleAtPrompt(turnStart(fold([sessions(1)]), "r0"), "r0")).toBe(true);
  expect(isIdleAtPrompt(fold([sessions(1)]), "r0")).toBe(true);
  expect(isIdleAtPrompt(fold([sessions(1), push("task_complete", "r0")]), "r0")).toBe(true);
});

test("isIdleAtPrompt never holds over a block on record", () => {
  const working = turnStart(fold([sessions(1)]), "r0");
  for (const n of ["permission_request", "question", "awaiting_input", "error"]) {
    expect(isIdleAtPrompt(reduceWorkStatus(working, push(n, "r0")), "r0")).toBe(false);
  }
  expect(isIdleAtPrompt(reduceWorkStatus(working, permission("r0")), "r0")).toBe(false);
});

test("isIdleAtPrompt never answers for a slot that is not a running session", () => {
  // Its notification would fall back to the unattributed key, which cannot
  // prove whose block it would be dismissing.
  expect(isIdleAtPrompt(fold([sessions(1)]), "service-terminal-1")).toBe(false);
});

test("an unknown session id is not stale", () => {
  expect(isStaleIdleNudge(fold([sessions(1), push("task_complete", "r0")]), "not-a-session")).toBe(false);
});

test("attention > error > working precedence: a fresh permission wins over a live turn", () => {
  // error then permission_request: latest turn-end signal wins.
  expect(fold([sessions(1), turnStartFrame("r0"), push("error"), push("permission_request")]).status).toBe("attention");
});

test("a newly-started session alone does not read working (no prompt yet)", () => {
  const after = fold([sessions(1), push("task_complete")]);
  expect(after.status).toBe("done");
  // A second session starts (count 1 → 2): the prior task_complete is cleared,
  // but an idle new session is still not work.
  const two = reduceWorkStatus(after, sessions(2));
  expect(two.notifications.size).toBe(0);
  expect(two.status).toBe("done");
  expect(reduceWorkStatus(two, turnStartFrame("r1")).status).toBe("working");
});

test("all sessions stopping yields done", () => {
  expect(fold([sessions(2), turnStartFrame("r0"), sessions(0)]).status).toBe("done");
});

test("a session that dies mid-turn does not leave the project stuck on working", () => {
  // No turn-end ever arrives for a killed agent — the prune on session:updated
  // is what clears it.
  const orphaned = fold([sessions(2), turnStartFrame("r1"), sessions(1)]);
  expect(orphaned.activeTurns.has("r1")).toBe(false);
  expect(orphaned.status).toBe("done");
});

test("a stale error clears to done once every session stops (no live agent to attend)", () => {
  const errored = fold([sessions(1), push("error")]);
  expect(errored.status).toBe("error");
  expect(reduceWorkStatus(errored, sessions(0)).status).toBe("done");
});

test("a stale attention clears to done once every session stops", () => {
  const blocked = fold([sessions(1), push("permission_request")]);
  expect(blocked.status).toBe("attention");
  expect(reduceWorkStatus(blocked, sessions(0)).status).toBe("done");
});

test("attention/error persist while the blocked session is still running", () => {
  const s = fold([sessions(2), push("permission_request"), sessions(1)]);
  expect(s.status).toBe("attention");
});

test("a new session does NOT clear an active permission_request (sibling session still blocked)", () => {
  const blocked = fold([sessions(1), push("permission_request")]);
  expect(blocked.status).toBe("attention");
  expect(reduceWorkStatus(blocked, sessions(2)).status).toBe("attention");
});

test("a new session does NOT clear an active error", () => {
  const errored = fold([sessions(1), push("error")]);
  expect(errored.status).toBe("error");
  expect(reduceWorkStatus(errored, sessions(2)).status).toBe("error");
});

test("a new session after ALL sessions stopped does not inherit the stale error", () => {
  const stopped = fold([sessions(1), push("error"), sessions(0)]);
  expect(stopped.status).toBe("done");
  const fresh = reduceWorkStatus(stopped, sessions(1));
  expect(fresh.status).toBe("done");
  expect(fresh.notifications.size).toBe(0);
  expect(reduceWorkStatus(fresh, turnStartFrame("r0")).status).toBe("working");
});

test("a new session after ALL sessions stopped does not inherit stale attention", () => {
  const stopped = fold([sessions(1), push("permission_request"), sessions(0)]);
  expect(stopped.status).toBe("done");
  const fresh = reduceWorkStatus(stopped, sessions(1));
  expect(fresh.notifications.size).toBe(0);
  expect(fresh.status).toBe("done");
});

test("a turn-start clears a stale task_complete so a same-session re-run reads working", () => {
  const done = fold([sessions(1), push("task_complete")]);
  expect(done.status).toBe("done");
  expect(turnStart(done, "r0").status).toBe("working");
});

test("a turn-start clears a stale attention (permission granted, work resumed)", () => {
  const blocked = fold([sessions(1), push("permission_request")]);
  expect(blocked.status).toBe("attention");
  expect(turnStart(blocked, "r0").status).toBe("working");
});

test("turn-start is a no-op (SAME object) when that session's turn is already open", () => {
  const working = fold([sessions(1), turnStartFrame("r0")]);
  expect(working.status).toBe("working");
  expect(turnStart(working, "r0")).toBe(working);
});

test("an unattributed hook turn-start works when the hook carried no terminal id", () => {
  const working = turnStart(fold([sessions(1)]));
  expect(working.status).toBe("working");
  // It survives while a session runs (there is no id to match it against) and
  // clears once the project goes idle.
  expect(reduceWorkStatus(working, sessions(0)).status).toBe("done");
});

test("an UNATTRIBUTED turn-start with no running session is dropped entirely", () => {
  // Recording it would be worse than useless: the turn has no session to run in,
  // and the prune keeps it while ANY session is live — so an unrelated session
  // starting later would inherit it and read "working" with no prompt in flight.
  const ignored = turnStart(initialWorkStatus);
  expect(ignored).toBe(initialWorkStatus);
  expect(reduceWorkStatus(ignored, sessions(1)).status).toBe("done");
});

test("an ATTRIBUTED turn-start that beats its first session list is held, then promoted", () => {
  // A session's first turn-start can arrive before the session:updated that
  // lists it. Dropping it left the session reading "done" for the whole turn.
  const held = turnStart(initialWorkStatus, "r0");
  expect(held.status).toBe("done"); // nothing running yet — nothing to show
  expect(held.pendingTurns.has("r0")).toBe(true);
  const promoted = reduceWorkStatus(held, sessions(1));
  expect(promoted.status).toBe("working");
  expect(promoted.pendingTurns.size).toBe(0);
});

test("a held turn-start is discarded when its session is not in the next list", () => {
  // The session list is the answer to the race the hold was for, so whatever it
  // doesn't confirm was never a turn — an unrelated session must not inherit it.
  const held = turnStart(initialWorkStatus, "ghost");
  const other = reduceWorkStatus(held, sessions(1));
  expect(other.status).toBe("done");
  expect(other.pendingTurns.size).toBe(0);
  // ...and it does not come back if the ghost id shows up much later.
  expect(reduceWorkStatus(other, sessionsOf(entry("r0"), entry("ghost"))).status).toBe("done");
});

test("answering a session the list has not shown yet is not swallowed by the hold", () => {
  // A request can be keyed to a session no session:updated has listed (openRequest
  // does not gate on liveness). If the hold branch skipped the block-clear, the
  // answer would be lost and the promoted turn would come back "needs you" for
  // its whole length — pendingRequests outranks an open turn.
  const asked = reduceWorkStatus(initialWorkStatus, question("r0"));
  expect(asked.pendingRequests.has("r0")).toBe(true);
  const answered = answerRequest(asked, "r0");
  expect(answered.pendingRequests.has("r0")).toBe(false);
  expect(answered.pendingTurns.has("r0")).toBe(true);
  const promoted = reduceWorkStatus(answered, sessions(1));
  expect(promoted.sessionStatuses.get("r0")).toBe("working");
});

test("a held turn-start leaves a SIBLING's pending request alone", () => {
  // Same sibling protection the running-session path gives: prompting one
  // session does not answer another's question.
  const asked = fold([sessions(1), question("r0")]);
  const held = turnStart(asked, "later");
  expect(held.pendingRequests.get("r0")?.has("q1")).toBe(true);
  expect(held.sessionStatuses.get("r0")).toBe("attention");
});

test("a repeated hold with nothing left to clear is a no-op (SAME object)", () => {
  const held = turnStart(initialWorkStatus, "r0");
  expect(turnStart(held, "r0")).toBe(held);
});

test("a turn-end closes a still-held turn-start (turn over before the list caught up)", () => {
  const held = turnStart(initialWorkStatus, "r0");
  const ended = reduceWorkStatus(held, turnEndFrame("r0"));
  expect(ended.pendingTurns.size).toBe(0);
  expect(reduceWorkStatus(ended, sessions(1)).status).toBe("done");
  // Same via the hook path a terminal-mode session uses.
  const byHook = reduceWorkStatus(turnStart(initialWorkStatus, "r0"), push("task_complete", "r0"));
  expect(byHook.pendingTurns.size).toBe(0);
});

test("a sibling's turn-start does NOT clear an active permission_request", () => {
  // Session r0 is blocked on a prompt; the user prompts r1 instead. Prompting a
  // different session doesn't answer r0's question — same sibling protection
  // session:updated gives, which the per-session turn ids now make possible.
  const blocked = fold([sessions(2), push("permission_request", "r0")]);
  expect(blocked.status).toBe("attention");
  const sibling = reduceWorkStatus(blocked, turnStartFrame("r1"));
  expect(sibling.notifications.get("r0")).toBe("permission_request");
  expect(sibling.status).toBe("attention");
  // r0's own turn-start still clears it (the permission was granted).
  expect(reduceWorkStatus(sibling, turnStartFrame("r0")).status).toBe("working");
});

test("an unattributed notification is cleared by any turn-start", () => {
  // A hook with no ANTGRID_TERMINAL_ID leaves us no way to tell whose block it
  // was; keeping it would strand the project on a dot nobody can clear.
  const blocked = fold([sessions(2), push("permission_request")]);
  expect(blocked.status).toBe("attention");
  expect(reduceWorkStatus(blocked, turnStartFrame("r1")).status).toBe("working");
});

test("turn-activity does not reopen a turn its own task_complete already closed (SAME object)", () => {
  // The catch-all is async and can race behind the REAL last Stop of a turn,
  // with no further tool call coming to close what it would reopen — the agent
  // has stopped, and only a fresh prompt starts it again. Reopening here would
  // also delete the task_complete record isStaleIdleNudge depends on.
  const done = fold([sessions(1), turnStartFrame("r0"), push("task_complete", "r0")]);
  expect(done.status).toBe("done");
  const after = turnActivity(done, "r0");
  expect(after).toBe(done);
  expect(isStaleIdleNudge(after, "r0")).toBe(true);
});

test("a late tool-done after task_complete leaves the post-completion nudge suppressed", () => {
  const done = fold([sessions(1), turnStartFrame("r0"), push("task_complete", "r0")]);
  const after = turnActivity(done, "r0");
  // The generic idle nudge and a genuine mid-turn block share one hook message
  // — isStaleIdleNudge is what tells them apart, so it must survive the race.
  const nudged = reduceWorkStatus(after, push("awaiting_input", "r0"));
  expect(nudged.status).toBe("done");
});

test("turn-activity on an open turn with a pending question is a no-op (SAME object)", () => {
  // The AskUserQuestion tool fires its own synchronous hook AND the catch-all
  // this reducer answers to — the second must never clear the question the
  // first just opened.
  const asked = fold([sessions(1), turnStartFrame("r0"), question("r0")]);
  expect(asked.status).toBe("attention");
  expect(turnActivity(asked, "r0")).toBe(asked);
});

test("turn-activity leaves an own permission_request untouched", () => {
  const blocked = fold([sessions(1), turnStartFrame("r0"), push("permission_request", "r0")]);
  expect(blocked.status).toBe("attention");
  expect(turnActivity(blocked, "r0")).toBe(blocked);
});

test("turn-activity on a not-yet-listed session is held, then promoted", () => {
  const held = turnActivity(initialWorkStatus, "r0");
  expect(held.status).toBe("done");
  expect(held.pendingTurns.has("r0")).toBe(true);
  const promoted = reduceWorkStatus(held, sessions(1));
  expect(promoted.status).toBe("working");
  expect(promoted.pendingTurns.size).toBe(0);
});

test("turn-activity leaves an unattributed task_complete standing and keeps an unattributed awaiting_input", () => {
  // Same race as the attributed case: a config-terminal's unattributed
  // task_complete is that project-wide slot's own word that it is done, and a
  // sibling session's tool-done must not undo it on nothing else's behalf.
  const doneAnon = fold([sessions(1), turnStartFrame("r0"), push("task_complete")]);
  expect(doneAnon.status).toBe("done");
  expect(turnActivity(doneAnon, "r0")).toBe(doneAnon);

  const waitingAnon = fold([sessions(1), turnStartFrame("r0"), push("awaiting_input")]);
  expect(waitingAnon.status).toBe("attention");
  const after = turnActivity(waitingAnon, "r0");
  expect(after.notifications.get(UNATTRIBUTED_TURN)).toBe("awaiting_input");
  expect(after.status).toBe("attention");
});

test("turn-activity does not reopen a turn a StopFailure already ended in error (SAME object)", () => {
  // No answer is coming to lift an `error` — the agent is stopped — so
  // reopening the turn here would only flip busDeliverable false and confirm a
  // session-bus line against a turn nobody is reading, with nothing left to
  // close it again.
  const errored = fold([push("error", "r0")], turnStart(fold([sessions(1)]), "r0"));
  expect(errored.status).toBe("error");
  expect(busDeliverable(errored, "r0")).toBe(true);
  const after = turnActivity(errored, "r0");
  expect(after).toBe(errored);
  expect(after.notifications.get("r0")).toBe("error");
  expect(after.status).toBe("error");
  expect(busDeliverable(after, "r0")).toBe(true);
  expect(openedTurns(errored, after)).toEqual([]);
});

test("a count change with an unchanged status yields a NEW state (advert re-push trigger)", () => {
  // 1 → 2 running sessions: status stays "done", but the count moved — the
  // control-plane advert must re-push (commitWork keys off status OR count) so
  // the phone re-peeks the session list and shows the new desktop-started row.
  const one = fold([sessions(1)]);
  const two = reduceWorkStatus(one, sessions(2));
  expect(two).not.toBe(one);
  expect(two.runningCount).toBe(2);
});

// ── What SessionEntry.workStatus reports ────────────────────────────────────
// `sessionStatuses` is the ONLY per-session reduction; SessionManager stamps it
// onto session:updated rather than folding its own. The mode-switch dialog reads
// the result, so these pin the three answers it branches on.

test("a live session with no turn in flight reports done, not working", () => {
  // The reason the mode switch migrated here: the old per-session projection
  // called any running session "working", so an idle chat — and every session of
  // a hookless agent, permanently — claimed a reply was about to be lost.
  const s = fold([sessions(1)]);
  expect(s.sessionStatuses.get("r0")).toBe("done");
});

test("a session blocked on a request reports attention the instant the frame goes out", () => {
  // Terminal-mode sessions reach this through their hook; a chat session has no
  // notification at all, so pendingRequests is the only thing that can say the
  // pending call would be dropped by a restart.
  const s = fold([sessions(1, { mode: "chat" }), question("r0")]);
  expect(s.sessionStatuses.get("r0")).toBe("attention");
});

test("a stopped session has NO entry, so the wire carries no status for it", () => {
  // undefined reaches the app as a null workStatus — "the bridge didn't say" —
  // which is right: a stopped session is not restarted by a mode flip, so there
  // is nothing to warn about.
  const stopped = fold([sessions(1), push("permission_request", "r0"), sessions(0)]);
  expect(stopped.sessionStatuses.has("r0")).toBe(false);
});

test("re-emitting the session list after a status move settles (no feedback loop)", () => {
  // ProjectCore.commitWork asks SessionManager to re-emit session:updated
  // whenever the per-session map moves, so the stamped workStatus stays current.
  // That frame folds straight back through here. Termination depends ENTIRELY on
  // foldSessions returning the SAME state for an unchanged session set — if a
  // future edit makes it allocate unconditionally, the re-emit becomes infinite.
  const list = sessions(2);
  const working = fold([list, turnStartFrame("r0")]);
  expect(working.sessionStatuses.get("r0")).toBe("working");
  // The re-emit the status move triggered, and every one after it.
  const echoed = reduceWorkStatus(working, list);
  expect(echoed).toBe(working);
  expect(reduceWorkStatus(echoed, list)).toBe(echoed);
});

test("an irrelevant frame and a no-op change return the SAME object (identity)", () => {
  const s = fold([sessions(1)]);
  const irrelevant = { id: "m", timestamp: 0, type: "terminal:output", data: "x" } as any;
  expect(reduceWorkStatus(s, irrelevant)).toBe(s);
  // Same running count again → no input change → identical object.
  expect(reduceWorkStatus(s, sessions(1))).toBe(s);
  // Same notification repeated → identical object.
  const a = reduceWorkStatus(s, push("permission_request"));
  expect(reduceWorkStatus(a, push("permission_request"))).toBe(a);
  // A turn-end for a session with no open turn changes nothing.
  expect(reduceWorkStatus(s, turnEndFrame("r0"))).toBe(s);
});

// ── Per-session statuses ────────────────────────────────────────────────────

test("only running sessions get a status", () => {
  const s = fold([sessions(2)]);
  expect([...s.sessionStatuses.keys()].sort()).toEqual(["r0", "r1"]);
  expect(fold([sessions(0)]).sessionStatuses.size).toBe(0);
});

test("a blocked session does not drag its working sibling's dot with it", () => {
  // The whole point of the per-session view: r0 is blocked on a permission while
  // r1 has a prompt in flight. Project-wide status alone painted both amber.
  const s = fold([sessions(2), turnStartFrame("r1"), push("permission_request", "r0")]);
  expect(s.sessionStatuses.get("r0")).toBe("attention");
  expect(s.sessionStatuses.get("r1")).toBe("working");
  expect(s.status).toBe("attention"); // rollup
});

test("an unattributed notification applies to every running session", () => {
  // A hook with no ANTGRID_TERMINAL_ID gives us no id — the honest reading is
  // that the project-wide signal covers each session.
  const s = fold([sessions(2), push("permission_request")]);
  expect(s.sessionStatuses.get("r0")).toBe("attention");
  expect(s.sessionStatuses.get("r1")).toBe("attention");
});

test("a session's own notification beats the unattributed fallback", () => {
  const s = fold([sessions(2), push("permission_request"), push("task_complete", "r1")]);
  expect(s.sessionStatuses.get("r0")).toBe("attention");
  expect(s.sessionStatuses.get("r1")).toBe("done");
});

test("a question makes ONLY its session need you, immediately", () => {
  // Chat sessions never reach the notification hook path — the request frame is
  // the signal, and it must land on the asking session alone.
  const s = fold([sessions(2), turnStartFrame("r0"), turnStartFrame("r1"), question("r0")]);
  expect(s.sessionStatuses.get("r0")).toBe("attention");
  expect(s.sessionStatuses.get("r1")).toBe("working");
});

test("answering flips that session straight back to working", () => {
  const asked = fold([sessions(1), turnStartFrame("r0"), question("r0")]);
  expect(asked.status).toBe("attention");
  // The inbound question-resolve routes through answerRequest (see agent-core).
  expect(answerRequest(asked, "r0").sessionStatuses.get("r0")).toBe("working");
});

test("answering one of two prompts leaves the session on attention", () => {
  // Parallel tool calls ask permission per call, so a chat session can be
  // stopped on two at once. Answering one clears one; the dot dropping to
  // "working" here is the whole call-to-action signal lying about a session
  // that still needs the user — and it never self-corrects, since the request
  // left open is what keeps the turn from ending.
  const asked = fold([
    sessions(1), turnStartFrame("r0"), permission("r0", "p1"), permission("r0", "p2"),
  ]);
  expect(asked.sessionStatuses.get("r0")).toBe("attention");
  const one = answerRequest(asked, "r0", "p1");
  expect(one.pendingRequests.get("r0")).toEqual(new Set(["p2"]));
  expect(one.sessionStatuses.get("r0")).toBe("attention");
  const both = answerRequest(one, "r0", "p2");
  expect(both.pendingRequests.has("r0")).toBe(false);
  expect(both.sessionStatuses.get("r0")).toBe("working");
});

test("a resolve for a request the retraction already took opens no turn, even beside a live sibling", () => {
  // The retraction-race guard, now that "something pending" is no longer a
  // stand-in for "the answered one was pending". p1 is gone, so this resolve has
  // nothing to resume — and a turn opened on the strength of p2 is one no
  // turn-end closes, which is the wedge on "working" the guard exists for.
  const asked = fold([
    sessions(1), permission("r0", "p1"), permission("r0", "p2"),
    retracted("r0", { permissionId: "p1" }),
  ]);
  expect(asked.activeTurns.has("r0")).toBe(false);
  expect(answerRequest(asked, "r0", "p1")).toBe(asked);
});

test("a resolve with nothing pending does NOT open a turn (no wedge on working)", () => {
  // A resolve can race the retraction that already closed the request, or arrive
  // for one the turn took down. Opening a turn then would leave the session on
  // "working" with no turn-end coming — worse than the dot it was fixing.
  const idle = fold([sessions(1)]);
  expect(answerRequest(idle, "r0")).toBe(idle);
  const retractedFirst = fold([
    sessions(1), turnStartFrame("r0"), permission("r0", "p1"),
    retracted("r0", { permissionId: "p1" }), turnEndFrame("r0"),
  ]);
  expect(retractedFirst.status).toBe("done");
  expect(answerRequest(retractedFirst, "r0")).toBe(retractedFirst);
  // A turn-end state is not something to answer either.
  const done = fold([sessions(1), push("task_complete", "r0")]);
  expect(answerRequest(done, "r0")).toBe(done);
});

test("a permission request blocks its session until retracted", () => {
  const asked = fold([sessions(1), turnStartFrame("r0"), permission("r0", "p7")]);
  expect(asked.status).toBe("attention");
  const cleared = reduceWorkStatus(asked, retracted("r0", { permissionId: "p7" }));
  expect(cleared.sessionStatuses.get("r0")).toBe("working");
});

test("retracting one of two open requests leaves the session blocked", () => {
  const asked = fold([sessions(1), turnStartFrame("r0"), permission("r0", "p1"), question("r0", "q1")]);
  const one = reduceWorkStatus(asked, retracted("r0", { permissionId: "p1" }));
  expect(one.status).toBe("attention");
  expect(reduceWorkStatus(one, retracted("r0", { questionId: "q1" })).status).toBe("working");
});

test("a turn-end clears a request the agent never retracted", () => {
  const asked = fold([sessions(1), turnStartFrame("r0"), question("r0")]);
  expect(reduceWorkStatus(asked, turnEndFrame("r0")).status).toBe("done");
});

test("a request dies with its session (no permanently blocked ghost)", () => {
  const asked = fold([sessions(1), turnStartFrame("r0"), question("r0")]);
  expect(reduceWorkStatus(asked, sessions(0)).status).toBe("done");
});

test("a duplicate request frame is a no-op (SAME object)", () => {
  const asked = fold([sessions(1), question("r0", "q1")]);
  expect(reduceWorkStatus(asked, question("r0", "q1"))).toBe(asked);
  // ...as is retracting one that was never open.
  expect(reduceWorkStatus(asked, retracted("r0", { questionId: "nope" }))).toBe(asked);
});

test("a sibling's notification replaces the map, so the push is not deduped away", () => {
  // project-core keys its push-redundancy check on notifications identity: two
  // sessions raising the same TYPE are two separate call-to-actions.
  const first = fold([sessions(2), push("permission_request", "r0")]);
  const second = reduceWorkStatus(first, push("permission_request", "r1"));
  expect(second.notifications).not.toBe(first.notifications);
  // An exact repeat on the same session is still redundant.
  expect(reduceWorkStatus(second, push("permission_request", "r1")).notifications)
    .toBe(second.notifications);
});

test("typing into a blocked terminal session clears its block without claiming a turn", () => {
  // Terminal-mode sessions have no resolve frame — the keystroke IS the answer.
  const blocked = fold([sessions(1), push("permission_request", "r0")]);
  expect(blocked.status).toBe("attention");
  const replied = userReply(blocked, "r0");
  // No turn was open, so it falls back to done — NOT "working": typing in an
  // idle session is not work.
  expect(replied.status).toBe("done");
  expect(replied.notifications.size).toBe(0);
});

test("a reply mid-turn returns the session to working", () => {
  const blocked = fold([sessions(1), turnStartFrame("r0"), push("permission_request", "r0")]);
  expect(userReply(blocked, "r0").status).toBe("working");
});

test("a reply never clears a SIBLING's block or an unattributed one", () => {
  const sibling = fold([sessions(2), push("permission_request", "r1")]);
  expect(userReply(sibling, "r0")).toBe(sibling);
  // Unattributed: no id to say whose block it was, so a keystroke can't answer it.
  const anon = fold([sessions(2), push("permission_request")]);
  expect(userReply(anon, "r0")).toBe(anon);
});

test("a reply on an unblocked session is a no-op (SAME object)", () => {
  const done = fold([sessions(1), push("task_complete", "r0")]);
  expect(userReply(done, "r0")).toBe(done);
  expect(userReply(done, "not-a-session")).toBe(done);
});

// ── Keystroke-inferred turn starts (agents with no pre-turn hook) ────────────

test("a submitted prompt opens the turn for an agent that has no turn-start hook", () => {
  // cursor-agent declares a turn-END hook only, so the CR is the sole turn-start
  // signal its terminal-mode sessions have. Without this they read "done" for
  // the whole turn.
  const idle = fold([sessions(1, { tool: "cursor-agent" })]);
  expect(idle.status).toBe("done");
  // A PTY sends one keystroke per frame: the prompt text, then the CR.
  const typed = userReply(idle, "r0", { typed: true });
  const working = userReply(typed, "r0", { submitted: true });
  expect(working.status).toBe("working");
  // Their stop hook is what closes it — the inferred turn can never wedge.
  expect(reduceWorkStatus(working, push("task_complete", "r0")).status).toBe("done");
});

test("a submit that arrives as one chunk (paste / send-to-agent) opens the turn", () => {
  const idle = fold([sessions(1, { tool: "cursor-agent" })]);
  expect(userReply(idle, "r0", { typed: true, submitted: true }).status).toBe("working");
});

test("a bare enter with nothing typed does NOT open a turn", () => {
  // Enter on an empty prompt, or to dismiss a TUI menu, starts no turn — so no
  // stop hook is coming and an inferred turn would hang the session on
  // "working" until some unrelated later turn ended.
  const idle = fold([sessions(1, { tool: "cursor-agent" })]);
  expect(userReply(idle, "r0", { submitted: true })).toBe(idle);
  expect(userReply(idle, "r0", { submitted: true }).status).toBe("done");
});

test("the typed marker is consumed by the turn it opens", () => {
  // The next bare enter has to earn its own content, or one prompt would license
  // every subsequent stray CR.
  const idle = fold([sessions(1, { tool: "cursor-agent" })]);
  const working = userReply(idle, "r0", { typed: true, submitted: true });
  const done = reduceWorkStatus(working, push("task_complete", "r0"));
  expect(done.status).toBe("done");
  expect(userReply(done, "r0", { submitted: true })).toBe(done);
});

test("a bare keystroke (no CR) is not a submitted prompt", () => {
  const idle = fold([sessions(1, { tool: "cursor-agent" })]);
  expect(userReply(idle, "r0")).toBe(idle);
  expect(userReply(idle, "r0", { submitted: false })).toBe(idle);
});

test("a submitted prompt is NOT inferred for an agent that reports its own turns in time", () => {
  // Claude has a real /turn-start hook that lands fast enough on its own —
  // guessing from keystrokes there could only be wrong.
  // Typed content is present, so the tool gate is the only thing keeping this
  // session out of an inferred turn.
  const submit = (s: WorkStatusState) =>
    userReply(userReply(s, "r0", { typed: true }), "r0", { submitted: true });

  const claude = fold([sessions(1, { tool: "claude-code" })]);
  expect(submit(claude).status).toBe("done");
  expect(submit(claude).provisionalTurns.size).toBe(0);
});

// codex's UserPromptSubmit hook is real but lands seconds after Enter, so a
// submitted prompt opens its turn provisionally and the hook confirms it.
const codexSubmit = (s: WorkStatusState, now = 1_000) =>
  userReply(userReply(s, "r0", { typed: true }, now), "r0", { submitted: true }, now);
const codexIdle = () => fold([sessions(1, { tool: "codex" })]);

test("a submitted codex prompt reads working at once, provisionally", () => {
  const s = codexSubmit(codexIdle());
  expect(s.status).toBe("working");
  expect(s.provisionalTurns.get("r0")).toBe(1_000);
});

test("codex's own turn-start confirms a provisional turn, so its retraction finds nothing", () => {
  const confirmed = turnStart(codexSubmit(codexIdle()), "r0", undefined, 2_000);
  expect(confirmed.provisionalTurns.has("r0")).toBe(false);
  expect(confirmed.status).toBe("working");
  expect(retractProvisionalTurn(confirmed, "r0", 1_000)).toBe(confirmed);
});

test("a tool completion confirms a provisional turn too", () => {
  const s = turnActivity(codexSubmit(codexIdle()), "r0", 2_000);
  expect(s.provisionalTurns.has("r0")).toBe(false);
  expect(s.status).toBe("working");
});

test("an unconfirmed provisional turn is retracted to done, with no unread mark", () => {
  // Someone is watching a DIFFERENT session, so a real turn ending here would
  // turn blue; a retraction is a guess taken back and must not.
  const watching = sessionFocus(fold([sessions(2, { tool: "codex" })]), "r1", APP);
  const retracted = retractProvisionalTurn(codexSubmit(watching), "r0", 1_000);
  expect(retracted.sessionStatuses.get("r0")).toBe("done");
  expect(retracted.unreadSessions.has("r0")).toBe(false);
  expect(retracted.provisionalTurns.has("r0")).toBe(false);
});

test("a retraction armed by an earlier Enter leaves a later provisional turn alone", () => {
  const second = codexSubmit(hookTurnEnd(codexSubmit(codexIdle(), 1_000), "r0"), 5_000);
  expect(retractProvisionalTurn(second, "r0", 1_000)).toBe(second);
  expect(second.status).toBe("working");
});

test("a turn end settles a provisional turn", () => {
  const s = reduceWorkStatus(codexSubmit(codexIdle()), push("task_complete", "r0"));
  expect(s.provisionalTurns.has("r0")).toBe(false);
  expect(s.status).toBe("done");
});

test("a codex slash command or bare enter opens no provisional turn", () => {
  const idle = codexIdle();
  const command = userReply(userReply(idle, "r0", { typed: true, command: true }), "r0", { submitted: true });
  expect(command.status).toBe("done");
  expect(userReply(idle, "r0", { submitted: true })).toBe(idle);
});

test("a codex session whose hook channel is dead opens no provisional turn", () => {
  const dead = noteHookChannelLost(codexIdle(), "r0");
  expect(codexSubmit(dead).status).toBe("done");
  expect(codexSubmit(reduceWorkStatus(dead, sessions(1, { tool: "codex" }))).status).toBe("done");
});

test("a chat codex session opens no provisional turn", () => {
  expect(codexSubmit(fold([sessions(1, { tool: "codex", mode: "chat" })])).status).toBe("done");
});

test("a provisional codex turn is not exempt from the idle decay", () => {
  const decayed = expireTurns(codexSubmit(codexIdle(), 1_000), 1_000 + DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS);
  expect(decayed.status).toBe("done");
  expect(decayed.provisionalTurns.has("r0")).toBe(false);
});

// Copilot reports its own turn start (userPromptSubmitted) and tool activity
// (postToolUse), so its submit is provisional like codex's, never an inferred
// turn, and its open turn decays unless a tool hook keeps it alive.
const copilotIdle = () => fold([sessions(1, { tool: "github-copilot" })]);
const copilotSubmit = codexSubmit;

test("a submitted copilot prompt opens a provisional turn, not a keystroke-inferred one", () => {
  const idle = copilotIdle();
  expect(idle.keystrokeTurnSessions.has("r0")).toBe(false);
  const s = copilotSubmit(idle);
  expect(s.status).toBe("working");
  expect(s.provisionalTurns.get("r0")).toBe(1_000);
  expect(turnStart(s, "r0", undefined, 2_000).provisionalTurns.has("r0")).toBe(false);
});

test("copilot's agent-stop turn_end closes its turn", () => {
  const started = turnStart(copilotIdle(), "r0", undefined, 0);
  expect(started.status).toBe("working");
  expect(hookTurnEnd(started, "r0").status).toBe("done");
});

test("a copilot turn decays when idle, and its tool hook's activity holds it open", () => {
  const started = turnStart(copilotIdle(), "r0", undefined, 0);
  const late = DEFAULT_TURN_IDLE_MS + 1;
  expect(expireTurns(started, late, DEFAULT_TURN_IDLE_MS).status).toBe("done");
  const active = turnActivity(started, "r0", late - 1);
  expect(expireTurns(active, late, DEFAULT_TURN_IDLE_MS)).toBe(active);
});

test("a submitted prompt is NOT inferred for a hookless agent (nothing would close it)", () => {
  // opencode/kilo/kimi/mistral-vibe install no lifecycle hooks, so an inferred
  // turn would run until the session stopped.
  const submit = (s: WorkStatusState) =>
    userReply(userReply(s, "r0", { typed: true }), "r0", { submitted: true });

  const hookless = fold([sessions(1, { tool: "opencode" })]);
  expect(submit(hookless).status).toBe("done");
  // ...and an entry with no `tool` and no project default (custom `agent.command`)
  // is treated the same.
  const untooled = fold([sessions(1)]);
  expect(submit(untooled).status).toBe("done");
});

test("a submitted prompt is NOT inferred for a chat session either", () => {
  // Chat sessions get precise structured `agent:turn-start` frames from their
  // own driver regardless of agent, so the keystroke gate must exclude a chat
  // session even on a tool that infers turns in terminal mode.
  const submit = (s: WorkStatusState) =>
    userReply(userReply(s, "r0", { typed: true }), "r0", { submitted: true });

  const chat = fold([sessions(1, { tool: "cursor-agent", mode: "chat" })]);
  expect(submit(chat).status).toBe("done");
});

test("a submitted prompt clears the previous turn's end before opening the new one", () => {
  // statusFor reads notifications before activeTurns, so a leftover
  // task_complete would keep the re-prompted session on "done".
  const done = fold([sessions(1, { tool: "cursor-agent" }), push("task_complete", "r0")]);
  expect(done.status).toBe("done");
  expect(userReply(done, "r0", { typed: true, submitted: true }).status).toBe("working");
});

test("a submitted prompt on an already-working session is a no-op (SAME object)", () => {
  const working = userReply(
    fold([sessions(1, { tool: "cursor-agent" })]),
    "r0",
    { typed: true, submitted: true },
  );
  expect(userReply(working, "r0", { submitted: true })).toBe(working);
  // Typing DURING an open turn is recorded (TUIs let you queue the next prompt)
  // but opens nothing — the turn already running is the one that will close.
  const queued = userReply(working, "r0", { typed: true, submitted: true });
  expect(queued.status).toBe("working");
  expect(queued.activeTurns).toEqual(working.activeTurns);
});

// ── The CLI's own commands are not prompts ───────────────────────────────────

test("a submitted slash command does NOT open a turn", () => {
  // An agent with no pre-turn hook exposes only the CR to infer from, and a
  // CLI's own commands (e.g. cursor's `/compact`-style built-ins) fire nothing
  // on their own turn-end channel, so a start inferred from one would wedge the
  // session on "working" for the rest of its life.
  const idle = fold([sessions(1, { tool: "cursor-agent" })]);
  // One keystroke per frame: the `/` that opens the line, then the rest of it.
  const slash = userReply(idle, "r0", { typed: true, command: true });
  const rest = userReply(slash, "r0", { typed: true });
  expect(userReply(rest, "r0", { submitted: true }).status).toBe("done");
});

test("a slash command pasted whole (one chunk) does NOT open a turn", () => {
  // The app's send-to-agent composer delivers "line\r" as a single frame.
  const idle = fold([sessions(1, { tool: "cursor-agent" })]);
  expect(
    userReply(idle, "r0", { typed: true, submitted: true, command: true }).status,
  ).toBe("done");
});

test("the command line is consumed by its submit, so the next prompt still opens", () => {
  // The whole failure this guards: leaving the classification latched turned one
  // slash command into a session that could never read "working" again.
  const idle = fold([sessions(1, { tool: "cursor-agent" })]);
  const afterCommand = userReply(
    userReply(idle, "r0", { typed: true, command: true }),
    "r0",
    { submitted: true },
  );
  expect(afterCommand.status).toBe("done");
  const prompt = userReply(afterCommand, "r0", { typed: true });
  expect(userReply(prompt, "r0", { submitted: true }).status).toBe("working");
});

test("only the character that OPENS the line classifies it", () => {
  // A `/` typed mid-prompt ("see /etc/hosts") is not a command, and the frames
  // after the first carry the middle of a line rather than its start.
  const idle = fold([sessions(1, { tool: "cursor-agent" })]);
  const typed = userReply(idle, "r0", { typed: true });
  const slashInside = userReply(typed, "r0", { typed: true, command: true });
  expect(userReply(slashInside, "r0", { submitted: true }).status).toBe("working");
});

test("a frame that types and submits at once leaves no line behind (SAME object)", () => {
  // The record and the clear cancel out. Rebuilding anyway would break the
  // SAME-object contract `commitWork` reads to decide there was a transition.
  const claude = fold([sessions(1, { tool: "claude-code" })]);
  expect(userReply(claude, "r0", { typed: true, submitted: true })).toBe(claude);
  expect(userReply(claude, "r0", { typed: true, submitted: true, command: true })).toBe(claude);
});

test("a command line still clears the block it was typed into", () => {
  // The other half of userReply is unconditional: a terminal-mode session has no
  // resolve frame, so any keystroke is what says the reported block is gone —
  // typing `/model` at a permission prompt must not leave it on "needs you".
  const blocked = fold([sessions(1, { tool: "cursor-agent" }), push("permission_request", "r0")]);
  expect(blocked.status).toBe("attention");
  expect(userReply(blocked, "r0", { typed: true, command: true }).status).toBe("done");
});

test("the project's agent.tool is what a session with no tool of its own inherits", () => {
  // A SessionEntry only carries `tool` when it OVERRODE the project default, so
  // reading it alone opted every default-spec session out of the inference.
  const hello = { id: "m", timestamp: 0, type: "agent:hello", tool: "cursor-agent", version: "0" } as any;
  const s = fold([hello, sessions(1)]);
  expect(s.keystrokeTurnSessions.has("r0")).toBe(true);
  expect(userReply(s, "r0", { typed: true, submitted: true }).status).toBe("working");
});

test("a session's own tool still overrides the project default", () => {
  const hello = { id: "m", timestamp: 0, type: "agent:hello", tool: "cursor-agent", version: "0" } as any;
  // claude-code has a real /turn-start hook, so it must stay out of the set even
  // though the project default would have put it in.
  const s = fold([hello, sessions(1, { tool: "claude-code" })]);
  expect(s.keystrokeTurnSessions.has("r0")).toBe(false);
});

// ── The second turn-end channel, and losing both ─────────────────────────────

const submitInto = (s: WorkStatusState, id = "r0") =>
  userReply(s, id, { typed: true, submitted: true });

test("a hook turn-end closes a turn on its own", () => {
  // codex fires its `notify` argv and its Stop hook independently, so a session
  // that reaches only one of them must still leave "working". With one closer,
  // a turn nothing but the dead channel was watching would run forever.
  const working = turnStart(fold([sessions(1, { tool: "codex" })]), "r0");
  expect(working.status).toBe("working");
  expect(hookTurnEnd(working, "r0").status).toBe("done");
});

test("a hook turn-end leaves the notifications map alone", () => {
  // It arrives AFTER the paired task_complete (measured: codex posts /notify,
  // then /handler-event ~0.4s later). Clearing it would erase the only record
  // isStaleIdleNudge reads, and every post-completion nudge would then be
  // forwarded as a live block. closeTurn — the Esc path — does
  // clear it, which is why this is not that.
  const ended = reduceWorkStatus(
    turnStart(fold([sessions(1, { tool: "codex" })]), "r0"),
    push("task_complete", "r0"),
  );
  const after = hookTurnEnd(ended, "r0");
  expect(isStaleIdleNudge(after, "r0")).toBe(true);
  expect(closeTurn(ended, "r0").notifications.has("r0")).toBe(false);
});

test("a hook turn-end with nothing open is a no-op (SAME object)", () => {
  const idle = fold([sessions(1, { tool: "codex" })]);
  expect(hookTurnEnd(idle, "r0")).toBe(idle);
});

test("a session whose hook channel died stops inferring turn starts", () => {
  // The set is recomputed from the agent's STATIC spec on every session list, so
  // without a durable mark the loss is undone by the next one. Codex has its own
  // real turn-start hook now and is no longer in this set — cursor-agent is
  // the exemplar for the keystroke-inference path this mark gates.
  const live = fold([sessions(1, { tool: "cursor-agent" })]);
  const dead = noteHookChannelLost(live, "r0");
  expect(dead.keystrokeTurnSessions.has("r0")).toBe(false);
  expect(submitInto(dead).status).toBe("done");
  // ...and the mark survives the next session list, which is where the spec
  // would otherwise put it straight back.
  const relisted = reduceWorkStatus(dead, sessions(1, { tool: "cursor-agent" }));
  expect(relisted.keystrokeTurnSessions.has("r0")).toBe(false);
});

test("losing the hook channel closes the turn that channel was going to close", () => {
  const working = submitInto(fold([sessions(1, { tool: "cursor-agent" })]));
  expect(noteHookChannelLost(working, "r0").status).toBe("done");
});

test("losing the hook channel does NOT close a turn the agent announced itself", () => {
  // Only a keystroke-inferred turn rode on the dead channel; claude's is a real
  // /turn-start, and ending it on a probe's word would be inventing an end. Codex
  // now has one too, via the same `/turn-start` hook post rather than a
  // structured frame.
  const working = fold([sessions(1, { tool: "claude-code" }), turnStartFrame("r0")]);
  expect(working.status).toBe("working");
  expect(noteHookChannelLost(working, "r0").status).toBe("working");
});

test("a hook-alive ping after the fact restores the inference", () => {
  const dead = noteHookChannelLost(fold([sessions(1, { tool: "cursor-agent" })]), "r0");
  const back = noteHookChannelRestored(dead, "r0");
  // Not reinstated here — the state keeps no per-session tool to reinstate it
  // from. The session list that follows the restore is what recomputes it.
  const relisted = reduceWorkStatus(back, sessions(1, { tool: "cursor-agent" }));
  expect(relisted.keystrokeTurnSessions.has("r0")).toBe(true);
  expect(submitInto(relisted).status).toBe("working");
});

test("hook channel marks are pure and pruned with their session", () => {
  const live = fold([sessions(1, { tool: "cursor-agent" })]);
  expect(noteHookChannelRestored(live, "r0")).toBe(live);
  const dead = noteHookChannelLost(live, "r0");
  expect(noteHookChannelLost(dead, "r0")).toBe(dead);
  // Nothing keyed by a session may outlive it.
  expect(reduceWorkStatus(dead, sessions(0)).deadHookSessions.size).toBe(0);
});

// ── Notification attribution ────────────────────────────────────────────────

test("a notification for an id that is not a running session falls back to project-wide", () => {
  // ANTGRID_TERMINAL_ID is also stamped on config-`terminals:` slots, whose ids
  // never appear in a session list. Filed under their own key the notification
  // would be invisible (only running sessions get a status) and then pruned —
  // silently losing an error the project-wide fallback would have shown.
  const s = fold([sessions(1), push("error", "service-terminal-1")]);
  expect(s.notifications.get("")).toBe("error");
  expect(s.sessionStatuses.get("r0")).toBe("error");
  expect(s.status).toBe("error");
});

test("a sibling's task_complete does not swallow a session's first awaiting_input", () => {
  // The stale-nudge check reads this session's OWN prior turn-end, not the
  // unattributed fallback: a config-`terminals:` slot finishing must not make
  // r1's genuine mid-turn block look like a post-completion nudge — the drop
  // would be permanent (nothing recorded ⇒ the dot never lights up).
  const done = fold([sessions(2), push("task_complete", "service-terminal-1")]);
  expect(done.notifications.get("")).toBe("task_complete");
  const blocked = reduceWorkStatus(done, push("awaiting_input", "r1"));
  expect(blocked.notifications.get("r1")).toBe("awaiting_input");
  expect(blocked.sessionStatuses.get("r1")).toBe("attention");
  // r0 has no signal of its own, so it still inherits the project-wide one.
  expect(blocked.sessionStatuses.get("r0")).toBe("done");
});

test("a session's own notification still wins over that fallback", () => {
  const s = fold([
    sessions(2), push("error", "service-terminal-1"), push("task_complete", "r1"),
  ]);
  expect(s.sessionStatuses.get("r0")).toBe("error");
  expect(s.sessionStatuses.get("r1")).toBe("done");
});

// ── Unread (read state) ─────────────────────────────────────────────────────
//
// The whole point of `readTracking`: nothing below turns blue until a client
// has said what it is looking at, which is why every test above still reads
// "done" after a turn ends.

test("a finished turn is plain done until a client declares its focus", () => {
  // A bare agent, an eval, a desktop driven from its own terminal: nobody has
  // told us what the user can see, so nothing may be called unseen.
  const s = fold([sessions(2), turnStartFrame("r0"), turnEndFrame("r0")]);
  expect(s.sessionStatuses.get("r0")).toBe("done");
  expect(s.readTracking).toBe(false);
});

test("a turn that ends on a session the user is not looking at is unread", () => {
  const watching = sessionFocus(fold([sessions(2)]), "r1", APP);
  const s = fold([turnStartFrame("r0"), turnEndFrame("r0")], watching);
  expect(s.sessionStatuses.get("r0")).toBe("unread");
  expect(s.status).toBe("unread");
});

test("a turn that ends on the session ON SCREEN is never unread", () => {
  const watching = sessionFocus(fold([sessions(2)]), "r0", APP);
  const s = fold([turnStartFrame("r0"), turnEndFrame("r0")], watching);
  expect(s.sessionStatuses.get("r0")).toBe("done");
  expect(s.status).toBe("done");
});

test("visiting an unread session clears it", () => {
  const watching = sessionFocus(fold([sessions(2)]), "r1", APP);
  const unread = fold([turnStartFrame("r0"), turnEndFrame("r0")], watching);
  expect(unread.sessionStatuses.get("r0")).toBe("unread");
  const read = sessionFocus(unread, "r0", APP);
  expect(read.sessionStatuses.get("r0")).toBe("done");
  expect(read.unreadSessions.has("r0")).toBe(false);
});

test("a hook-reported task_complete marks unread the same way a turn-end does", () => {
  // Terminal-mode sessions have no turn-end frame — the notification IS the
  // signal, so it has to reach the same transition.
  const watching = sessionFocus(fold([sessions(2)]), "r1", APP);
  const s = fold([turnStartFrame("r0"), push("task_complete", "r0")], watching);
  expect(s.sessionStatuses.get("r0")).toBe("unread");
});

test("unread never outranks a live state, on the session or on the rollup", () => {
  const watching = sessionFocus(fold([sessions(2)]), "r1", APP);
  const unread = fold([turnStartFrame("r0"), turnEndFrame("r0")], watching);
  // r1 blocks: the project must read "needs you", not "unread".
  const blocked = reduceWorkStatus(unread, question("r1"));
  expect(blocked.status).toBe("attention");
  expect(blocked.sessionStatuses.get("r0")).toBe("unread");
});

test("a new turn supersedes the unread mark and re-earns it on the next end", () => {
  const watching = sessionFocus(fold([sessions(2)]), "r1", APP);
  const unread = fold([turnStartFrame("r0"), turnEndFrame("r0")], watching);
  const working = reduceWorkStatus(unread, turnStartFrame("r0"));
  expect(working.sessionStatuses.get("r0")).toBe("working");
  expect(working.unreadSessions.has("r0")).toBe(false);
  const again = reduceWorkStatus(working, turnEndFrame("r0"));
  expect(again.sessionStatuses.get("r0")).toBe("unread");
});

test("an Esc interrupt on the focused session does not leave it unread", () => {
  // closeTurn reaches the same transition a real turn-end does, so the "user is
  // right here" case has to be excluded by focus rather than by the caller.
  const watching = sessionFocus(fold([sessions(1), turnStartFrame("r0")]), "r0", APP);
  expect(closeTurn(watching, "r0").sessionStatuses.get("r0")).toBe("done");
});

test("backgrounding releases the focus, so the next answer lands unread", () => {
  const watching = sessionFocus(fold([sessions(1), turnStartFrame("r0")]), "r0", APP);
  const away = clientFocusState(watching, true, APP);
  expect(away.focusedSessions.get(APP)).toBeUndefined();
  expect(reduceWorkStatus(away, turnEndFrame("r0")).sessionStatuses.get("r0")).toBe("unread");
});

test("a client that only declared its lifecycle still gets unread", () => {
  // Sitting on the sessions list names no session, but it is still a reader.
  const attached = clientFocusState(fold([sessions(1)]), false, APP);
  const s = fold([turnStartFrame("r0"), turnEndFrame("r0")], attached);
  expect(s.sessionStatuses.get("r0")).toBe("unread");
});

test("an unread mark dies with its session", () => {
  const watching = sessionFocus(fold([sessions(2)]), "r1", APP);
  const unread = fold([turnStartFrame("r0"), turnEndFrame("r0")], watching);
  expect(unread.unreadSessions.has("r0")).toBe(true);
  // r0 stops: nothing running carries a status, so nothing carries an unread.
  const gone = reduceWorkStatus(unread, sessionsOf(entry("r1")));
  expect(gone.unreadSessions.has("r0")).toBe(false);
  expect(gone.status).toBe("done");
});

test("focus is accepted before the session's first session:updated", () => {
  // Same race turnStart holds pendingTurns for: dropping the focus would let the
  // session's first answer come back blue under the user's nose.
  const early = sessionFocus(initialWorkStatus, "r0", APP);
  const s = fold([sessions(1), turnStartFrame("r0"), turnEndFrame("r0")], early);
  expect(s.sessionStatuses.get("r0")).toBe("done");
});

test("focus and blur are no-ops when nothing moves", () => {
  const watching = sessionFocus(fold([sessions(1)]), "r0", APP);
  expect(sessionFocus(watching, "r0", APP)).toBe(watching);
  const away = clientFocusState(watching, true, APP);
  expect(clientFocusState(away, true, APP)).toBe(away);
});

test("one client's focus does not take another's dot down or put one up", () => {
  // The single-slot version let the last client to speak steal the focus, so a
  // phone opening r1 put a blue dot on r0 under the desktop's cursor.
  let s = fold([sessions(2)]);
  s = sessionFocus(s, "r0", DESKTOP);
  s = sessionFocus(s, "r1", APP);
  s = fold([turnStartFrame("r0"), turnEndFrame("r0")], s);
  expect(s.sessionStatuses.get("r0")).toBe("done");
  s = fold([turnStartFrame("r1"), turnEndFrame("r1")], s);
  expect(s.sessionStatuses.get("r1")).toBe("done");
});

test("a session nobody is on is unread even with two clients connected", () => {
  let s = fold([sessions(3)]);
  s = sessionFocus(s, "r0", DESKTOP);
  s = sessionFocus(s, "r1", APP);
  s = fold([turnStartFrame("r2"), turnEndFrame("r2")], s);
  expect(s.sessionStatuses.get("r2")).toBe("unread");
});

test("one client backgrounding leaves the other's session read", () => {
  let s = fold([sessions(2)]);
  s = sessionFocus(s, "r0", DESKTOP);
  s = sessionFocus(s, "r0", APP);
  s = clientFocusState(s, true, APP);
  s = fold([turnStartFrame("r0"), turnEndFrame("r0")], s);
  expect(s.sessionStatuses.get("r0")).toBe("done");
});

test("a client that disconnects stops vouching for its session", () => {
  // Otherwise a desktop that quit would keep one session permanently exempt.
  let s = sessionFocus(fold([sessions(2)]), "r0", DESKTOP);
  s = clientGone(s, DESKTOP);
  expect(s.focusedSessions.size).toBe(0);
  s = fold([turnStartFrame("r0"), turnEndFrame("r0")], s);
  expect(s.sessionStatuses.get("r0")).toBe("unread");
});

test("a disconnect does not disarm read tracking", () => {
  // The project still HAS a reader; clearing the flag would replay everything
  // it missed as plain "done" when it reconnects.
  const s = clientGone(sessionFocus(fold([sessions(1)]), "r0", APP), APP);
  expect(s.readTracking).toBe(true);
});

test("clientGone is a no-op for a client that had nothing on screen", () => {
  const s = sessionFocus(fold([sessions(1)]), "r0", APP);
  expect(clientGone(s, DESKTOP)).toBe(s);
});

test("a question notification puts the session on attention and does not end its turn", () => {
  // A terminal-mode agent that stopped to ask is a live block, not a finish:
  // adding it to the turn-end set instead would silently mark the session done
  // at the moment it most needs you.
  const s = fold([sessions(1), turnStartFrame("r0"), push("question", "r0")]);
  expect(s.status).toBe("attention");
  expect(s.activeTurns.has("r0")).toBe(true);
});

test("a new session does NOT clear an active question on a sibling", () => {
  // The call-to-action half: a block outlives another session starting, unlike
  // the turn-end states, which a fresh session is allowed to age out.
  const blocked = fold([sessions(1), push("question")]);
  const grown = fold([sessions(2)], blocked);
  expect(grown.status).toBe("attention");
});

// The producer of `waiting-on: human` on a peer machine (spec 5.3). Read BEFORE
// the state is swapped, like becameDeliverable, or the comparison is against itself.
test("attentionEdges names only the sessions whose human-blocked state flipped", () => {
  const at = (...ids: string[]) =>
    ({ sessionStatuses: new Map(ids.map((id) => [id, "attention" as const])) });
  const mixed = {
    sessionStatuses: new Map([
      ["a", "attention" as const],
      ["b", "working" as const],
    ]),
  };

  expect(attentionEdges({ sessionStatuses: new Map() }, mixed)).toEqual([
    { sessionId: "a", blocked: true },
  ]);
  expect(attentionEdges(mixed, mixed)).toEqual([]);
  expect(attentionEdges(at("a"), { sessionStatuses: new Map([["a", "working" as const]]) })).toEqual([
    { sessionId: "a", blocked: false },
  ]);
});

test("a session that stopped is blocked on nobody", () => {
  // Only a running session carries a status. Leaving it marked blocked would
  // hold its tasks' expiry clocks stopped forever.
  expect(
    attentionEdges(
      { sessionStatuses: new Map([["a", "attention" as const]]) },
      { sessionStatuses: new Map() },
    ),
  ).toEqual([{ sessionId: "a", blocked: false }]);
});

test("an unattributed turn is open for every session, and closing it opens none", () => {
  // The gate the session-bus delivery queue shares with this reduction: an
  // agent that cannot attribute its turn-starts records them under the empty
  // key, so "no turn under my own id" is not the same as idle.
  expect(turnOpenFor(new Set([UNATTRIBUTED_TURN]), "r0")).toBe(true);
  expect(turnOpenFor(new Set(["r0"]), "r0")).toBe(true);
  expect(turnOpenFor(new Set(["r1"]), "r0")).toBe(false);
  expect(turnOpenFor(new Set(), "r0")).toBe(false);
});

test("the bus delivery gate holds on an open turn, an unanswered request and the session's own block", () => {
  const idle = fold([sessions(2)]);
  expect(busDeliverable(idle, "r0")).toBe(true);

  expect(busDeliverable(turnStart(idle, "r0"), "r0")).toBe(false);
  // The unattributed fan-out is kept for TURNS: a project mid-turn under the
  // anonymous key cannot say which session is busy, so none of them is clear.
  expect(busDeliverable(turnStart(idle), "r0")).toBe(false);

  expect(busDeliverable(fold([sessions(2), permission("r0")]), "r0")).toBe(false);
  expect(busDeliverable(fold([sessions(2), question("r0")]), "r0")).toBe(false);
  for (const n of ["permission_request", "awaiting_input", "question"]) {
    expect(busDeliverable(fold([sessions(2), push(n, "r0")]), "r0")).toBe(false);
  }

  // A sibling's block is the sibling's; only an unattributed TURN fans out.
  expect(busDeliverable(fold([sessions(2), permission("r1")]), "r0")).toBe(true);
  expect(busDeliverable(fold([sessions(2), push("permission_request", "r1")]), "r0")).toBe(true);
});

test("the bus delivery gate reads neither the unattributed notification nor error", () => {
  const anon = fold([sessions(1), push("permission_request")]);
  expect(anon.sessionStatuses.get("r0")).toBe("attention");
  expect(busDeliverable(anon, "r0")).toBe(true);

  const failed = fold([sessions(1), push("error", "r0")]);
  expect(failed.sessionStatuses.get("r0")).toBe("error");
  expect(busDeliverable(failed, "r0")).toBe(true);
});

test("the release edge names a session whose turn closed", () => {
  const working = fold([sessions(2), turnStartFrame("r0"), turnStartFrame("r1")]);
  expect(becameDeliverable(working, fold([turnEndFrame("r0")], working))).toEqual(["r0"]);
  expect(becameDeliverable(working, working)).toEqual([]);
});

test("the unattributed key survives the release diff, because it is a boundary for every session", () => {
  // An agent that cannot attribute its turn-starts records them under the empty
  // key, and a falsy filter here would drop the only edge those agents ever
  // produce. `ProjectCore.commitWork` turns it into a drainAll.
  const anon = turnStart(fold([sessions(1)]));
  expect(becameDeliverable(anon, closeTurn(anon, UNATTRIBUTED_TURN))).toEqual([UNATTRIBUTED_TURN]);
});

// ── a chat driver's own turn ────────────────────────────────────────────────

test("a Stop hook ahead of the driver's turn-end shows done but releases no line", () => {
  const working = fold([sessions(1, { mode: "chat" }), turnStartFrame("r0")]);
  const hooked = fold([push("task_complete", "r0")], working);
  expect(hooked.sessionStatuses.get("r0")).toBe("done");
  expect(busDeliverable(hooked, "r0")).toBe(false);
  expect(becameDeliverable(working, hooked)).toEqual([]);

  const ended = fold([turnEndFrame("r0")], hooked);
  expect(busDeliverable(ended, "r0")).toBe(true);
  expect(becameDeliverable(hooked, ended)).toEqual(["r0"]);
});

test("a turn the agent opened itself, which no driver frame ends, is released by its hook", () => {
  const own = turnActivity(fold([sessions(1, { mode: "chat" })]), "r0", 1);
  expect(busDeliverable(own, "r0")).toBe(false);
  expect(becameDeliverable(own, fold([push("task_complete", "r0")], own))).toEqual(["r0"]);
});

test("a driver turn that never ends is released by a reset, a stop, a switch to terminal mode or the idle limit", () => {
  const stuck = fold([sessions(1, { mode: "chat" }), turnStartFrame("r0"), push("task_complete", "r0")]);
  const reset = fold([{ id: "m", timestamp: 0, type: "agent:session-reset", sessionId: "r0" } as any], stuck);
  expect(busDeliverable(reset, "r0")).toBe(true);
  expect(busDeliverable(fold([sessions(1, { mode: "chat" })], stuck), "r0")).toBe(false);
  expect(fold([sessions(0)], stuck).driverTurns.size).toBe(0);
  expect(busDeliverable(fold([sessions(1, { mode: "terminal" })], stuck), "r0")).toBe(true);
  expect(expireTurns(stuck, DEFAULT_TURN_IDLE_MS, DEFAULT_TURN_IDLE_MS)).toBe(stuck);
  const expired = expireTurns(stuck, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS);
  expect(becameDeliverable(stuck, expired)).toEqual(["r0"]);
});

test("a turn still open for display expires with its driver turn", () => {
  const open = fold([sessions(1, { mode: "chat" }), turnStartFrame("r0")]);
  const active = turnActivity(open, "r0", DEFAULT_TURN_IDLE_MS);
  expect(expireTurns(active, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS)).toBe(active);
  expect(busDeliverable(expireTurns(open, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS), "r0")).toBe(true);
});

test("a block that lifts without a turn to close is still a release edge", () => {
  // The case a turn-close edge alone misses: a terminal session carrying a
  // permission_request with nothing in activeTurns — reachable after a restart,
  // whose turn set is in-memory only — is cleared by an Esc, which touches the
  // notification and not the turn.
  const blocked = fold([sessions(2), push("permission_request", "r0")]);
  expect(blocked.activeTurns.size).toBe(0);
  expect(busDeliverable(blocked, "r0")).toBe(false);
  expect(becameDeliverable(blocked, closeTurn(blocked, "r0"))).toEqual(["r0"]);

  const pending = fold([sessions(2), permission("r0")]);
  expect(pending.activeTurns.size).toBe(0);
  expect(becameDeliverable(pending, fold([retracted("r0", { permissionId: "p1" })], pending))).toEqual(["r0"]);
});

test("the confirmation edge names a session whose turn opened, and never the unattributed one", () => {
  const idle = fold([sessions(2)]);
  expect(openedTurns(idle, fold([turnStartFrame("r1")], idle))).toEqual(["r1"]);
  // A turn already open is not a new edge: re-reporting it would retire a line
  // submitted into a session that was busy the whole time.
  const working = fold([turnStartFrame("r1")], idle);
  expect(openedTurns(working, fold([turnStartFrame("r1")], working))).toEqual([]);

  // The asymmetry with the release edge: an anonymous CLOSE is a boundary for
  // every session and costs at most a delayed line, where an anonymous OPEN read
  // as confirmation would retire every session's unconfirmed line against a turn
  // none of them may have started.
  expect(openedTurns(idle, turnStart(idle))).toEqual([]);
});

test("a session still blocked on a second condition is not released", () => {
  const both = fold([sessions(2), permission("r0"), push("permission_request", "r0")]);
  const answered = fold([retracted("r0", { permissionId: "p1" })], both);
  expect(busDeliverable(answered, "r0")).toBe(false);
  expect(becameDeliverable(both, answered)).toEqual([]);
});

// ── expireTurns (staleness decay) ───────────────────────────────────────────

test("expireTurns closes only turns idle longer than the limit", () => {
  const now = DEFAULT_TURN_IDLE_MS + 10_000;
  const both = turnStart(turnStart(fold([sessions(2)]), "r0", undefined, 0), "r1", undefined, now - 1_000);
  const s = expireTurns(both, now, DEFAULT_TURN_IDLE_MS);
  expect(s.sessionStatuses.get("r0")).toBe("done");
  expect(s.sessionStatuses.get("r1")).toBe("working");
});

test("activity refreshes the clock, delaying expiry", () => {
  const started = turnStart(fold([sessions(1)]), "r0", undefined, 0);
  const nudged = turnActivity(started, "r0", DEFAULT_TURN_IDLE_MS - 1);
  const s = expireTurns(nudged, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS);
  expect(s.sessionStatuses.get("r0")).toBe("working");
});

test("a decayed turn reads done without going unread", () => {
  const watching = sessionFocus(fold([sessions(2)]), "r1", APP);
  const started = turnStart(watching, "r0", undefined, 0);
  const s = expireTurns(started, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS);
  expect(s.sessionStatuses.get("r0")).toBe("done");
  expect(s.unreadSessions.has("r0")).toBe(false);
});

test("expireTurns is a no-op (SAME object) when nothing has expired", () => {
  const started = turnStart(fold([sessions(1)]), "r0", undefined, 0);
  expect(expireTurns(started, DEFAULT_TURN_IDLE_MS - 1, DEFAULT_TURN_IDLE_MS)).toBe(started);
  // Never stamped: nothing to measure against, so never expired either.
  const untimed = turnStart(fold([sessions(1)]), "r0");
  expect(expireTurns(untimed, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS)).toBe(untimed);
});

test("a pending request or call-to-action is excluded from decay entirely (SAME object)", () => {
  // Both start from an OPEN, idle-since-0 turn, so expireTurns would have
  // something to close if it read the turn alone; the block must keep it out
  // of consideration rather than merely hide the effect of closing it — see
  // the next test for why "hide the effect" is not enough on its own.
  const withTurn = turnStart(fold([sessions(1)]), "r0", undefined, 0);

  const blocked = reduceWorkStatus(withTurn, permission("r0"));
  expect(blocked.activeTurns.has("r0")).toBe(true);
  expect(blocked.sessionStatuses.get("r0")).toBe("attention");
  expect(expireTurns(blocked, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS)).toBe(blocked);

  const cta = reduceWorkStatus(withTurn, push("awaiting_input", "r0"));
  expect(cta.activeTurns.has("r0")).toBe(true);
  expect(cta.sessionStatuses.get("r0")).toBe("attention");
  expect(expireTurns(cta, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS)).toBe(cta);
});

test("a request answered after a long wait resumes working, not done — decay never touched it", () => {
  // Regression: a decay that quietly dropped activeTurns underneath a pending
  // request read "attention" right up until the retraction, at which point
  // nothing had a turn left to fall back to and the session read "done" (and
  // went bus-deliverable) while the agent was actually still resuming.
  const withTurn = turnStart(fold([sessions(1)]), "r0", undefined, 0);
  const blocked = reduceWorkStatus(withTurn, permission("r0"));
  const idled = expireTurns(blocked, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS);
  const retracted_ = reduceWorkStatus(idled, retracted("r0", { permissionId: "p1" }));
  expect(retracted_.sessionStatuses.get("r0")).toBe("working");
});

test("a keystroke-inferred session (no per-tool activity hook) never decays", () => {
  // cursor-agent has no PostToolUse-equivalent to repair a false close, so a
  // decay here would never self-heal before the turn's real end — see expireTurns.
  const started = userReply(fold([sessions(1, { tool: "cursor-agent" })]), "r0", { typed: true, submitted: true }, 0);
  expect(started.sessionStatuses.get("r0")).toBe("working");
  expect(expireTurns(started, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS)).toBe(started);
});

test("a decayed UNATTRIBUTED turn marks every sibling it was carrying as decayed, not unread", () => {
  // Regression: the exclusion from deriveUnread's transition scan must reach the
  // sessions the anonymous turn was holding "working" for, keyed by their own
  // id — decayed itself only ever holds UNATTRIBUTED_TURN's own empty-string key.
  const watching = sessionFocus(fold([sessions(2)]), "r1", APP);
  const started = turnStart(watching, undefined, undefined, 0);
  expect(started.sessionStatuses.get("r0")).toBe("working");
  expect(started.sessionStatuses.get("r1")).toBe("working");
  const s = expireTurns(started, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS);
  expect(s.sessionStatuses.get("r0")).toBe("done");
  expect(s.sessionStatuses.get("r1")).toBe("done");
  expect(s.unreadSessions.has("r0")).toBe(false);
  expect(s.unreadSessions.has("r1")).toBe(false);
});

test("a turn-start held for a not-yet-listed session carries its clock reading through promotion", () => {
  // Regression: the held branch of turnStart recorded no clock reading at all,
  // so a promoted turn had nothing in lastActivityAt and could never expire —
  // the exact race pendingTurns holds for stayed unbounded forever.
  const held = turnStart(initialWorkStatus, "r0", undefined, 0);
  expect(held.pendingTurns.has("r0")).toBe(true);
  const promoted = fold([sessions(1)], held);
  expect(promoted.activeTurns.has("r0")).toBe(true);
  expect(promoted.sessionStatuses.get("r0")).toBe("working");
  const s = expireTurns(promoted, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS);
  expect(s.sessionStatuses.get("r0")).toBe("done");
});

test("a turnActivity held for a not-yet-listed session also carries its clock reading through promotion", () => {
  const held = turnActivity(initialWorkStatus, "r0", 0);
  expect(held.pendingTurns.has("r0")).toBe(true);
  const promoted = fold([sessions(1)], held);
  expect(promoted.activeTurns.has("r0")).toBe(true);
  const s = expireTurns(promoted, DEFAULT_TURN_IDLE_MS + 1, DEFAULT_TURN_IDLE_MS);
  expect(s.sessionStatuses.get("r0")).toBe("done");
});

const agentError = (sessionId?: string) => ({ ...push("error", sessionId), origin: "agent" }) as AbMessage;
// Someone is watching r1, so a real turn end on r0 would raise an unread mark.
const watchingR1 = () => sessionFocus(fold([sessions(2, { tool: "claude-code" })]), "r1", APP);

test("an error on a watched session reads error", () => {
  const working = turnStart(watchingR1(), "r0", undefined, 1_000);
  expect(reduceWorkStatus(working, agentError("r0")).sessionStatuses.get("r0")).toBe("error");
});
