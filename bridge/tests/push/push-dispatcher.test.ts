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
  d.onOutbound(createMessage("notification:push", {
    notificationType: "question", message: "Which env?", sessionId: "s1", projectId: "p1",
  }));
  expect(delivered).toHaveLength(1);
  expect(delivered[0].t).toBe("tok");
  const payload = JSON.parse(sealed[0]);
  expect(payload).toEqual({
    title: "Agent asks", body: "\u2753 Which env?", kind: "agent",
    projectId: "p1", machineUuid: "machine-uuid-1", terminalId: "s1", sourceMessageId: expect.any(String),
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

test("a composed agent push carries no collapse suffix", () => {
  const { d, delivered } = harness();
  d.onOutbound(createMessage("notification:push", {
    notificationType: "question", message: "Which env?", sessionId: "sess-1", projectId: "p1",
  }));
  expect(delivered[0].collapseKey).toBe(pushCollapseKey("pk", "machine-uuid-1", "p1", "sess-1"));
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
