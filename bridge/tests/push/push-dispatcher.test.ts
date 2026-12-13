import { test, expect } from "bun:test";
import { createMessage } from "../../src/protocol";
import { composePush } from "../../src/push/compose";
import { createPushDispatcher, pushCollapseKey, type PushTarget } from "../../src/push/push-dispatcher";

const target: PushTarget = { pushToken: "tok", provider: "fcm", pushPubkey: "pk" };

function harness(overrides: Partial<Parameters<typeof createPushDispatcher>[0]> = {}) {
  const delivered: any[] = [];
  const sealed: string[] = [];
  const sealKeys: string[] = [];
  const d = createPushDispatcher({
    projectId: "p1",
    shouldFallback: () => true,
    resolveTargets: () => [target],
    machineUuid: () => "machine-uuid-1",
    seal: (json, pubkey) => { sealed.push(json); sealKeys.push(pubkey); return { epk: "E", box: "B" }; },
    deliver: (t, prov, blob, collapseKey) => delivered.push({ t, prov, blob, collapseKey }),
    ...overrides,
  });
  return { d, delivered, sealed, sealKeys };
}

test("composePush mirrors the app strings", () => {
  // The agent path's sourceMessageId is pinned to msg.id, not just to "a
  // string": the app dedups the live toast against the FCM one on that exact
  // equality (`_markNotified(msg.id)` vs `pushDedupKey`), so any other id here
  // surfaces one notification twice and leaves the push tap undeduped.
  const agent = createMessage("notification:push", { notificationType: "task_complete", message: "built", projectId: "p1" });
  expect(composePush(agent))
    .toEqual({ title: "Task complete", body: "✅ built", kind: "agent", sourceMessageId: agent.id });
  expect(composePush(createMessage("handler:escalation", {
    projectId: "p1", escalationId: "e1", terminalId: "t", question: "Deploy?", reasoning: "", draftReply: "", urgency: "high", at: 1,
  }))).toEqual({ title: "Handler — urgent", body: "Deploy?", kind: "handler", sourceMessageId: "e1", terminalId: "t" });
});

// The three titles are hand-mirrored in `handlerEscalationTitle`
// (app/lib/screens/workspace_shell.dart) and pinned from the Dart side by
// app/test/screens/handler_escalation_title_test.dart, which reads these very
// literals back out of compose.ts. Changing a string here without changing it
// there gives the user two accounts of one event, depending only on whether the
// device was awake.
const escalation = (over: Record<string, unknown> = {}) => createMessage("handler:escalation", {
  projectId: "p1", escalationId: "e1", terminalId: "t", question: "Which schema?",
  reasoning: "", draftReply: "", urgency: "normal", at: 1, ...over,
});

test("composePush: an ask is titled as a question, not as a stop", () => {
  // Everything but the title is unchanged on purpose: `sourceMessageId` is what
  // dedups the pushed copy against the live one, so an ask must keep spending
  // the same id as any other escalation.
  expect(composePush(escalation({ nonBlocking: true })))
    .toEqual({ title: "Handler has a question", body: "Which schema?", kind: "handler", sourceMessageId: "e1", terminalId: "t" });
});

test("composePush: an escalation with no nonBlocking flag still stops the user", () => {
  // The absent case is what every row predating the ask feature looks like, and
  // every row an older bridge stripped the flag from and re-persisted.
  expect(composePush(escalation())!.title).toBe("Handler needs you");
  expect(composePush(escalation({ nonBlocking: false }))!.title).toBe("Handler needs you");
});

test("composePush: urgent outranks the ask wording", () => {
  // Unreachable through raiseAsk, which mints `normal` for every ask — asserted
  // so the precedence is a decision rather than an artifact of which branch
  // happened to be written first.
  expect(composePush(escalation({ urgency: "high", nonBlocking: true }))!.title).toBe("Handler — urgent");
});

test("composePush: sessionTitle becomes the title, the symbol and message the body", () => {
  expect(composePush(createMessage("notification:push", {
    notificationType: "task_complete", message: "Added a regression test", sessionTitle: "Fix auth bug", projectId: "p1",
  }))).toEqual({ title: "Fix auth bug", body: "✅ Added a regression test", kind: "agent", sourceMessageId: expect.any(String) });
});

test("composePush: sessionTitle without a message leaves the symbol and label as the body", () => {
  expect(composePush(createMessage("notification:push", {
    notificationType: "task_complete", sessionTitle: "Fix auth bug", projectId: "p1",
  }))).toEqual({ title: "Fix auth bug", body: "✅ Task complete", kind: "agent", sourceMessageId: expect.any(String) });
});

test("composePush: neither field titles it by the label", () => {
  expect(composePush(createMessage("notification:push", {
    notificationType: "task_complete", projectId: "p1",
  }))).toEqual({ title: "Task complete", body: "✅ Task complete", kind: "agent", sourceMessageId: expect.any(String) });
});

test("composePush: body never falls back to sessionTitle", () => {
  const composed = composePush(createMessage("notification:push", {
    notificationType: "idle", sessionTitle: "Fix auth bug", projectId: "p1",
  }));
  expect(composed!.body).toBe("\u23F8\uFE0F Waiting for you");
  expect(composed!.body).not.toBe("Fix auth bug");
});

test("composePush: empty strings are treated as absent", () => {
  expect(composePush(createMessage("notification:push", {
    notificationType: "error", message: "", sessionTitle: "", projectId: "p1",
  }))).toEqual({ title: "Agent error", body: "\u26A0\uFE0F Agent error", kind: "agent", sourceMessageId: expect.any(String) });
});

test("composePush: a blank sessionTitle falls back to the label", () => {
  expect(composePush(createMessage("notification:push", {
    notificationType: "task_complete", sessionTitle: "   ", projectId: "p1",
  }))!.title).toBe("Task complete");
});

test("composePush: sessionTitle titles a permission request too", () => {
  expect(composePush(createMessage("notification:push", {
    notificationType: "permission_request", message: "Run rm -rf build?", sessionTitle: "Fix auth bug", projectId: "p1",
  }))).toEqual({ title: "Fix auth bug", body: "🔐 Run rm -rf build?", kind: "agent", sourceMessageId: expect.any(String) });
});

test("suppressed peer → seals payload and delivers", () => {
  const { d, delivered, sealed } = harness();
  d.onOutbound(createMessage("handler:escalation", {
    projectId: "p1", escalationId: "e1", terminalId: "t", question: "Deploy?", reasoning: "", draftReply: "", urgency: "normal", at: 1,
  }));
  expect(delivered).toHaveLength(1);
  expect(delivered[0].t).toBe("tok");
  const payload = JSON.parse(sealed[0]);
  expect(payload).toEqual({
    title: "Handler needs you", body: "Deploy?", kind: "handler",
    projectId: "p1", machineUuid: "machine-uuid-1", terminalId: "t", sourceMessageId: "e1",
    sentAt: expect.any(Number),
  });
});

test("the sealed payload carries an integer epoch-ms sentAt", () => {
  // The phone drops a push older than its max age by this field, so it must be
  // an integer the Dart side can hand to DateTime.fromMillisecondsSinceEpoch.
  const { d, sealed } = harness();
  const before = Date.now();
  d.onOutbound(createMessage("notification:push", { notificationType: "idle", projectId: "p1" }));
  const { sentAt } = JSON.parse(sealed[0]);
  expect(Number.isInteger(sentAt)).toBe(true);
  expect(sentAt).toBeGreaterThanOrEqual(before);
  expect(sentAt).toBeLessThanOrEqual(Date.now());
});

const WIRE_COLLAPSE_KEY = /^[A-Za-z0-9_-]{1,64}$/;

test("each delivery carries a wire-valid collapse key derived from its target", () => {
  const { d, delivered } = harness();
  d.onOutbound(createMessage("notification:push", {
    notificationType: "task_complete", sessionId: "sess-1", projectId: "p1",
  }));
  expect(delivered[0].collapseKey).toMatch(WIRE_COLLAPSE_KEY);
  expect(delivered[0].collapseKey).toBe(pushCollapseKey("pk", "machine-uuid-1", "p1", "sess-1"));
});

test("one session collapses onto one key across pushes", () => {
  const { d, delivered } = harness();
  for (const notificationType of ["task_complete", "error"] as const) {
    d.onOutbound(createMessage("notification:push", { notificationType, sessionId: "sess-1", projectId: "p1" }));
  }
  expect(delivered).toHaveLength(2);
  expect(delivered[0].collapseKey).toBe(delivered[1].collapseKey);
});

test("collapse keys separate sessions, projects, machines and phones", () => {
  const base = pushCollapseKey("pk", "m1", "p1", "s1");
  expect(pushCollapseKey("pk", "m1", "p1", "s1")).toBe(base);
  expect(pushCollapseKey("pk", "m1", "p1", "s2")).not.toBe(base);
  expect(pushCollapseKey("pk", "m1", "p2", "s1")).not.toBe(base);
  expect(pushCollapseKey("pk", "m2", "p1", "s1")).not.toBe(base);
  expect(pushCollapseKey("pk2", "m1", "p1", "s1")).not.toBe(base);
  // The newline separator keeps field boundaries from sliding into each other.
  expect(pushCollapseKey("pk", "m1", "p1s", "1")).not.toBe(base);
});

test("a push naming no session collapses per project", () => {
  const { d, delivered } = harness();
  d.onOutbound(createMessage("notification:push", { notificationType: "idle", projectId: "p1" }));
  d.onOutbound(createMessage("notification:push", { notificationType: "error", projectId: "p1" }));
  d.onOutbound(createMessage("notification:push", { notificationType: "idle", sessionId: "sess-1", projectId: "p1" }));
  expect(delivered[0].collapseKey).toBe(pushCollapseKey("pk", "machine-uuid-1", "p1", undefined));
  expect(delivered[1].collapseKey).toBe(delivered[0].collapseKey);
  expect(delivered[2].collapseKey).not.toBe(delivered[0].collapseKey);
});

test("an escalation never shares a collapse key with its session's later pushes", () => {
  // APNs replaces on a shared key, and the session keeps pushing after it
  // escalates; the escalation is the push that must survive.
  const { d, delivered } = harness();
  d.onOutbound(escalation({ escalationId: "e1", terminalId: "sess-1" }));
  d.onOutbound(createMessage("notification:push", { notificationType: "idle", sessionId: "sess-1", projectId: "p1" }));
  d.onOutbound(escalation({ escalationId: "e2", terminalId: "sess-1" }));
  expect(delivered).toHaveLength(3);
  expect(delivered[0].collapseKey).toMatch(WIRE_COLLAPSE_KEY);
  expect(delivered[0].collapseKey).toBe(pushCollapseKey("pk", "machine-uuid-1", "p1", "sess-1", "e1"));
  expect(delivered[1].collapseKey).toBe(pushCollapseKey("pk", "machine-uuid-1", "p1", "sess-1"));
  expect(new Set(delivered.map((x) => x.collapseKey)).size).toBe(3);
});

test("the collapse key reveals no identifier to the relay", () => {
  // The relay forwards the key in the clear; it must learn nothing but "same
  // thread as before".
  const projectId = "a3f9c2e1b7d04e6a9c8b5f2e1d0c7b6a";
  const machineUuid = "8f14e45f-ceea-467a-9575-1e2b3c4d5e6f";
  const terminalId = "sess-7f3a9c";
  const key = pushCollapseKey("pk", machineUuid, projectId, terminalId);
  expect(key).toMatch(WIRE_COLLAPSE_KEY);
  for (const id of [projectId, machineUuid, terminalId]) {
    for (let i = 0; i + 6 <= id.length; i++) expect(key).not.toContain(id.slice(i, i + 6));
  }
});

test("a notification that names no session seals no terminalId key at all", () => {
  // An empty string would read to the phone as a session it should resolve and
  // fail to find; the hook path's sessionId is legitimately optional.
  const { d, sealed } = harness();
  d.onOutbound(createMessage("notification:push", { notificationType: "idle", projectId: "p1" }));
  expect(Object.keys(JSON.parse(sealed[0]))).not.toContain("terminalId");
});

test("a notification that names a session seals it as the terminalId", () => {
  // The hook path is the primary producer, and the phone resolves this id back
  // to a cached session uuid to pick the terminal to open — a neighbouring
  // field (msg.id, the checkoutId) type-checks here and lands on nothing.
  const { d, sealed } = harness();
  d.onOutbound(createMessage("notification:push", {
    notificationType: "task_complete", sessionId: "sess-1", projectId: "p1",
  }));
  expect(JSON.parse(sealed[0]).terminalId).toBe("sess-1");
});

test("an unbounded session title is capped before sealing", () => {
  // The relay rejects an oversized box outright and answers no push:result, so
  // an uncapped title loses the whole notification rather than truncating it.
  const { d, sealed } = harness();
  d.onOutbound(createMessage("notification:push", {
    notificationType: "task_complete", sessionTitle: "x".repeat(300), projectId: "p1",
  }));
  expect(JSON.parse(sealed[0]).title.length).toBe(120);
});

test("not suppressed (in-band available) → no delivery", () => {
  const { d, delivered } = harness({ shouldFallback: () => false });
  d.onOutbound(createMessage("notification:push", { notificationType: "idle", projectId: "p1" }));
  expect(delivered).toHaveLength(0);
});

test("no target → no delivery", () => {
  const { d, delivered } = harness({ resolveTargets: () => [] });
  d.onOutbound(createMessage("notification:push", { notificationType: "error", projectId: "p1" }));
  expect(delivered).toHaveLength(0);
});

test("multiple targets → one sealed delivery each, keyed to that phone's push key", () => {
  const second: PushTarget = { pushToken: "tok2", provider: "apns", pushPubkey: "pk2" };
  const { d, delivered, sealed, sealKeys } = harness({ resolveTargets: () => [target, second] });
  d.onOutbound(createMessage("notification:push", { notificationType: "task_complete", message: "built", projectId: "p1" }));
  expect(delivered.map((x) => x.t)).toEqual(["tok", "tok2"]);
  expect(delivered.map((x) => x.prov)).toEqual(["fcm", "apns"]);
  // Same plaintext, but sealed to each recipient's own key — never a shared ciphertext.
  expect(sealKeys).toEqual(["pk", "pk2"]);
  expect(JSON.parse(sealed[0])).toEqual(JSON.parse(sealed[1]));
  // ...and collapsed under each phone's own key, so the relay can't correlate
  // one user's devices by thread.
  expect(delivered[0].collapseKey).not.toBe(delivered[1].collapseKey);
});

test("non-user-facing message → ignored", () => {
  const { d, delivered } = harness();
  d.onOutbound(createMessage("terminal:input", { terminalId: "t", data: "x" }));
  expect(delivered).toHaveLength(0);
});
test("an armed slot's question is pushed once, by the escalation that can answer it", () => {
  // One hook invocation produces both: the agent's own question notification and
  // the forced escalation the Handler raises from the same event. They carry the
  // same sentence, so forwarding both buzzes the phone twice within milliseconds
  // — and the escalation is the half that must survive, since it is the one
  // carrying the escalationId the tap routes to.
  const { d, delivered } = harness({ isHandlerArmed: () => true });
  d.onOutbound(createMessage("notification:push", {
    notificationType: "question", message: "Which env?", sessionId: "t1", projectId: "p1",
  }));
  expect(delivered).toHaveLength(0);
  d.onOutbound(escalation({ terminalId: "t1", question: "Agent asks: Which env?", urgency: "high" }));
  expect(delivered).toHaveLength(1);
});

test("an unarmed slot keeps its question notification", () => {
  // Nothing else on that session ever says WHAT was asked: with no armed
  // Handler there is no escalation, and the CLI's own permission notification
  // reaches the phone as the same "Permission needed" every tool call gets.
  const { d, delivered } = harness();
  d.onOutbound(createMessage("notification:push", {
    notificationType: "question", message: "Which env?", sessionId: "t1", projectId: "p1",
  }));
  expect(delivered).toHaveLength(1);
});

test("arming one slot never silences another", () => {
  const armed: string[] = [];
  const { d, delivered } = harness({ isHandlerArmed: (id) => { armed.push(id); return id === "t1"; } });
  d.onOutbound(createMessage("notification:push", {
    notificationType: "question", message: "Which env?", sessionId: "t2", projectId: "p1",
  }));
  // Not `origin: "agent"`, so this one is the bridge speaking — "Workspace is
  // ready" has exactly this shape and an armed slot must not swallow it.
  d.onOutbound(createMessage("notification:push", {
    notificationType: "task_complete", message: "done", sessionId: "t1", projectId: "p1",
  }));
  expect(armed).toEqual(["t2"]);
  expect(delivered).toHaveLength(2);
});

// ── An armed session's turn ends belong to the Handler ──
// The agent's task_complete fires on EVERY turn of a supervised run; the
// Handler's wrap-up, escalation and park notice cover every way one can end.

const turnEnd = (over: Record<string, unknown> = {}) => createMessage("notification:push", {
  notificationType: "task_complete", message: "built", sessionId: "t1", projectId: "p1",
  origin: "agent", ...over,
});

test("an armed slot's turn end is not pushed — the wrap-up is the 'done'", () => {
  const { d, delivered } = harness({ handlerOwnsCompletion: () => true });
  d.onOutbound(turnEnd());
  expect(delivered).toHaveLength(0);
});

test("an unarmed slot keeps its turn end", () => {
  // Nothing else speaks for that session: with no Handler there is no wrap-up,
  // and this notification is the only thing that ever says the work finished.
  const { d, delivered } = harness();
  d.onOutbound(turnEnd());
  expect(delivered).toHaveLength(1);
});

test("an armed slot with an empty backlog keeps its turn end", () => {
  // The 1-tap arm before a goal is stated: `allTerminal` is false for an empty
  // backlog, so no wrap-up is coming and dropping this would silence it for good.
  const { d, delivered } = harness({ isHandlerArmed: () => true, handlerOwnsCompletion: () => false });
  d.onOutbound(turnEnd());
  expect(delivered).toHaveLength(1);
});

test("the Handler's own pushes survive on the slot they are armed on", () => {
  // Both ride `notification:push` as `task_complete` on the armed terminalId, so
  // `origin` is the only thing keeping a type-keyed drop off the wrap-up itself.
  const { d, delivered } = harness({ handlerOwnsCompletion: () => true });
  d.onOutbound(createMessage("notification:push", {
    notificationType: "task_complete", message: "Every item resolved.", sessionId: "t1", projectId: "p1",
  }));
  d.onOutbound(createMessage("notification:push", {
    notificationType: "task_complete", message: "Handler: paused until 4pm", sessionId: "t1", projectId: "p1",
  }));
  expect(delivered).toHaveLength(2);
});

test("suppression is per slot and leaves the other kinds alone", () => {
  const asked: string[] = [];
  const { d, delivered } = harness({
    handlerOwnsCompletion: (id) => { asked.push(id); return id === "t1"; },
  });
  d.onOutbound(turnEnd({ sessionId: "t2" }));
  // Blocks are NOT suppressed: api-server drops some from the /handler-event
  // channel while still pushing them, so the Handler may never have been told.
  d.onOutbound(turnEnd({ notificationType: "awaiting_input", message: "Approve?" }));
  expect(asked).toEqual(["t2"]);
  expect(delivered).toHaveLength(2);
});

test("a turn end naming no session is never suppressed", () => {
  // A service PTY names no slot, so there is no armed session to hand it to.
  const { d, delivered } = harness({ handlerOwnsCompletion: () => true });
  d.onOutbound(createMessage("notification:push", {
    notificationType: "task_complete", message: "built", projectId: "p1", origin: "agent",
  }));
  expect(delivered).toHaveLength(1);
});

// ── An armed session's StopFailure error belongs to the Handler too ──
// The hook posts /notify error for every StopFailure class, so the same
// double-alert the turn-end suppression exists for applies here — keyed on
// `isHandlerArmed` rather than `handlerOwnsCompletion`, because the Handler's
// own park notice and escalations fire for any armed slot, backlog or not.

const stopFailure = (over: Record<string, unknown> = {}) => createMessage("notification:push", {
  notificationType: "error", message: "rate limited", sessionId: "t1", projectId: "p1",
  origin: "agent", ...over,
});

test("an armed slot's StopFailure error is not pushed — the Handler owns the outcome", () => {
  const { d, delivered } = harness({ isHandlerArmed: () => true });
  d.onOutbound(stopFailure());
  expect(delivered).toHaveLength(0);
});

test("an armed slot with an empty backlog also drops its StopFailure error", () => {
  // The 1-tap arm before a goal is stated still gets the Handler's own park
  // notice on a limit_hit — unlike the turn-end case, there is no wrap-up to
  // wait for here, so this one must stay suppressed regardless of backlog.
  const { d, delivered } = harness({ isHandlerArmed: () => true, handlerOwnsCompletion: () => false });
  d.onOutbound(stopFailure());
  expect(delivered).toHaveLength(0);
});

test("an unarmed slot keeps its StopFailure error", () => {
  // Nothing else speaks for that session: with no Handler there is no park
  // notice or wrap-up, and this notification is the only thing that ever says
  // the agent stopped.
  const { d, delivered } = harness();
  d.onOutbound(stopFailure());
  expect(delivered).toHaveLength(1);
});

test("suppression of a StopFailure error is per slot and keyed on agent origin", () => {
  const asked: string[] = [];
  const { d, delivered } = harness({
    isHandlerArmed: (id) => { asked.push(id); return id === "t1"; },
  });
  // A different, un-owned session keeps its push.
  d.onOutbound(stopFailure({ sessionId: "t2" }));
  // Not `origin: "agent"`, so this is the bridge speaking and must survive
  // even on a slot the Handler owns.
  d.onOutbound(createMessage("notification:push", {
    notificationType: "error", message: "internal", sessionId: "t1", projectId: "p1",
  }));
  expect(asked).toEqual(["t2"]);
  expect(delivered).toHaveLength(2);
});

test("sendComposed seals per target with the lead collapse suffix", () => {
  const targets: PushTarget[] = [
    { pushToken: "t1", provider: "fcm", pushPubkey: "pk1" },
    { pushToken: "t2", provider: "apns", pushPubkey: "pk2" },
  ];
  const { d, delivered, sealed } = harness({ resolveTargets: () => targets });
  d.sendComposed(
    { title: "t", body: "b", kind: "lead", sourceMessageId: "m", terminalId: "L", taskId: "T1", leadEvent: "done" },
    "lead:T1",
  );
  expect(sealed).toHaveLength(2);
  for (const json of sealed) {
    expect(JSON.parse(json)).toMatchObject({ kind: "lead", taskId: "T1", leadEvent: "done", terminalId: "L" });
  }
  targets.forEach((tg, i) => {
    expect(delivered[i].collapseKey).toBe(pushCollapseKey(tg.pushPubkey, "machine-uuid-1", "p1", "L", "lead:T1"));
  });
  expect(delivered[0].collapseKey).not.toBe(delivered[1].collapseKey);
});

test("sendComposed respects shouldFallback", () => {
  const { d, sealed } = harness({ shouldFallback: () => false });
  d.sendComposed({ title: "t", body: "b", kind: "lead", sourceMessageId: "m" }, "lead:lead");
  expect(sealed).toHaveLength(0);
});

test("a lead-owned worker's notification is suppressed, another session's is not", () => {
  const { d, delivered } = harness({ suppressAgentPush: (id) => id === "w1" });
  d.onOutbound(createMessage("notification:push", { notificationType: "question", message: "q", sessionId: "w1", projectId: "p1" }));
  expect(delivered).toHaveLength(0);
  d.onOutbound(createMessage("notification:push", { notificationType: "question", message: "q", sessionId: "s1", projectId: "p1" }));
  expect(delivered).toHaveLength(1);
});

test("handler pushes still compose while the Handler exists", () => {
  const { d, delivered, sealed } = harness();
  d.onOutbound(createMessage("handler:escalation", {
    projectId: "p1", escalationId: "e1", terminalId: "t", question: "Deploy?", reasoning: "", draftReply: "", urgency: "high", at: 1,
  }));
  expect(delivered).toHaveLength(1);
  expect(JSON.parse(sealed[0]!).kind).toBe("handler");
  expect(delivered[0].collapseKey).toBe(pushCollapseKey("pk", "machine-uuid-1", "p1", "t", "e1"));
});
