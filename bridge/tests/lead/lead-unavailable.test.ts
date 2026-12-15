import { afterEach, describe, expect, test } from "bun:test";
import type { LeadService } from "../../src/lead/service";
import { LOCAL, makeRig, openLeadRow, restartedService, until, working, type Rig } from "./support";

let rig: Rig;
let extras: LeadService[] = [];
afterEach(async () => {
  // A restarted service sweeps with git in the background; the repo cannot be removed under it on Windows.
  for (const s of extras) {
    await s.sweeping;
    s.dispose();
  }
  extras = [];
  rig?.cleanup();
});

type Ctx = {
  mutate<T>(fn: (d: any) => T): Promise<T>;
  leadHeld: boolean;
  outbox: { queue(l: { id: string; sessionId: string; kind: string; text: string }): unknown; lines: { id: string; sessionId: string; attempts?: number }[] };
};
const ctxOf = (r: Rig): Ctx => (r.svc as unknown as { ctx: Ctx }).ctx;
const card = (r: Rig) => r.svc.state().needsYou.find((n) => n.kind === "lead_unavailable" && n.resolvedAt === undefined);
const rateLimited = { category: "rate_limited", message: "limit reached", retryable: false, retryAfterMs: 3_600_000 } as never;
const serverError = { category: "server_error", message: "boom", retryable: true } as never;

/** A line stays queued until the session opens a turn for it, as with an agent that announces its turns. */
function confirmingRig(): Rig {
  const r: Rig = makeRig({ inject: (line) => (r.injected.push(line), "awaiting-turn" as never) });
  return r;
}

function endTurn(r: Rig, leadId: string, error?: unknown): void {
  r.svc.onLeadTurnEnding(leadId, { stopReason: error ? "error" : "end_turn", ...(error ? { error } : {}), at: Date.now() } as never);
}

describe("an unavailable Lead", () => {
  test("a usage limit raises one card, holds delivery at once and requeues the line at the head", async () => {
    rig = confirmingRig();
    const id = await openLeadRow(rig);
    ctxOf(rig).outbox.queue({ id: "l1", sessionId: id, kind: "lead-event", text: "hello" });
    expect(rig.injected.filter((l) => l.id === "l1")).toHaveLength(1);
    rig.svc.deliveryEdges([], [id]);
    endTurn(rig, id, rateLimited);
    expect((rig.svc as unknown as { canDeliver(id: string): boolean }).canDeliver(id)).toBe(false);
    const head = ctxOf(rig).outbox.lines.find((l) => l.sessionId === id)!;
    expect(head).toMatchObject({ id: "l1", attempts: 0 });
    expect((head as { sentAt?: number }).sentAt).toBeUndefined();
    // The turn end is forwarded next, and that release must not hand the line straight back.
    rig.svc.deliveryEdges([id], []);
    expect(rig.injected.filter((l) => l.id === "l1")).toHaveLength(1);
    await until(() => card(rig) !== undefined, "the card");
    expect(card(rig)!.detail).toMatchObject({ reason: "usage_limit", tool: expect.any(String) });
    expect(typeof card(rig)!.detail!.resetsAt).toBe("number");
    expect(rig.svc.state().lead!.unavailable?.reason).toBe("usage_limit");
  });

  test("a failed turn that changed nothing is retried; one that wrote is not", async () => {
    rig = confirmingRig();
    const id = await openLeadRow(rig);
    const lineOf = (messageId: string) => rig.injected.find((l) => l.kind === "lead-user" && l.text.includes(messageId))!;

    const read = String((await rig.svc.request({ kind: "say", text: "look at the tests" } as never, LOCAL)).messageId);
    rig.svc.deliveryEdges([], [id]);
    await rig.call(id, "get_state", {});
    endTurn(rig, id, serverError);
    expect(ctxOf(rig).outbox.lines.some((l) => l.id === lineOf(read).id)).toBe(true);
    rig.svc.deliveryEdges([id], []);
    expect(rig.injected.filter((l) => l.id === lineOf(read).id)).toHaveLength(2);
    rig.svc.deliveryEdges([], [id]);
    endTurn(rig, id);

    const wrote = String((await rig.svc.request({ kind: "say", text: "fix the login bug" } as never, LOCAL)).messageId);
    rig.svc.deliveryEdges([id], [id]);
    const made = await rig.call(id, "create_task", {
      title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [wrote],
      goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: wrote, proof: { kind: "report" } }],
      allowedCommands: [],
    });
    expect(made.ok).toBe(true);
    endTurn(rig, id, serverError);
    expect(ctxOf(rig).outbox.lines.some((l) => l.id === lineOf(wrote).id)).toBe(false);
  });

  test("a sign-in failure makes the Lead unavailable at once", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(rig, id, { category: "auth", message: "please log in", retryable: false });
    expect((rig.svc as unknown as { canDeliver(id: string): boolean }).canDeliver(id)).toBe(false);
    await until(() => card(rig) !== undefined, "the card");
    expect(rig.svc.state().lead!.unavailable?.reason).toBe("sign_in");
  });

  test("waking the Lead from its card lets lines through, and a second wake is refused", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(rig, id, rateLimited);
    await until(() => card(rig) !== undefined, "the card");
    const needsYouId = card(rig)!.id;
    await rig.svc.request({ kind: "answer_needs_you", needsYouId, choice: "wake_lead" } as never, LOCAL);
    expect((rig.svc as unknown as { canDeliver(id: string): boolean }).canDeliver(id)).toBe(true);
    await expect(
      rig.svc.request({ kind: "answer_needs_you", needsYouId, choice: "wake_lead" } as never, LOCAL),
    ).rejects.toMatchObject({ code: "ALREADY_ANSWERED" });
    endTurn(rig, id);
    await until(() => card(rig) === undefined, "the card to resolve");
    expect(rig.svc.state().lead!.unavailable).toBeUndefined();
  });

  test("waking the Lead hands it the line its failed turn did not finish", async () => {
    rig = confirmingRig();
    const id = await openLeadRow(rig);
    ctxOf(rig).outbox.queue({ id: "l1", sessionId: id, kind: "lead-event", text: "hello" });
    rig.svc.deliveryEdges([], [id]);
    endTurn(rig, id, rateLimited);
    rig.svc.deliveryEdges([id], []);
    await until(() => card(rig) !== undefined, "the card");
    expect(rig.injected.filter((l) => l.id === "l1")).toHaveLength(1);
    await rig.svc.request({ kind: "answer_needs_you", needsYouId: card(rig)!.id, choice: "wake_lead" } as never, LOCAL);
    expect(rig.injected.filter((l) => l.id === "l1")).toHaveLength(2);
    expect(rig.svc.state().lead!.unavailable?.wokenAt).toBeDefined();
    expect(rig.injected.filter((l) => l.id === "l1")[1]!.text).toContain("hello");
  });

  test("a message the user types wakes the Lead", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(rig, id, rateLimited);
    await until(() => rig.svc.state().lead!.unavailable !== undefined, "the unavailable state");
    await rig.svc.request({ kind: "say", text: "try again now" } as never, LOCAL);
    expect(rig.svc.state().lead!.unavailable?.wokenAt).toBeDefined();
    expect((rig.svc as unknown as { canDeliver(id: string): boolean }).canDeliver(id)).toBe(true);
  });

  test("closing the Lead resolves the card", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(rig, id, rateLimited);
    await until(() => card(rig) !== undefined, "the card");
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    expect(card(rig)).toBeUndefined();
  });

  test("the held state survives a bridge restart", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(rig, id, rateLimited);
    await until(() => card(rig) !== undefined, "the card");
    const again = restartedService(rig, {}, extras);
    await again.svc.start();
    expect((again.svc as unknown as { canDeliver(id: string): boolean }).canDeliver(id)).toBe(false);
    expect(again.svc.state().needsYou.some((n) => n.kind === "lead_unavailable" && n.resolvedAt === undefined)).toBe(true);
  });

  test("an ordinary failure is tolerated once and makes the Lead unavailable on the second", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(rig, id, serverError);
    await new Promise((r) => setTimeout(r, 30));
    expect(card(rig)).toBeUndefined();
    endTurn(rig, id, serverError);
    await until(() => card(rig) !== undefined, "the card");
    expect(rig.svc.state().lead!.unavailable?.reason).toBe("error");
  });

  test("a turn that finished clears the failure count and the unavailable state", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(rig, id, serverError);
    endTurn(rig, id);
    endTurn(rig, id, serverError);
    await new Promise((r) => setTimeout(r, 30));
    expect(card(rig)).toBeUndefined();
  });

  test("a cancelled turn is ignored", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    rig.svc.onLeadTurnEnding(id, { stopReason: "cancelled", at: Date.now() } as never);
    await new Promise((r) => setTimeout(r, 30));
    expect(card(rig)).toBeUndefined();
    expect((rig.svc as unknown as { canDeliver(id: string): boolean }).canDeliver(id)).toBe(true);
  });

  test("a second failure updates the same card", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(rig, id, rateLimited);
    await until(() => card(rig) !== undefined, "the card");
    const first = card(rig)!.id;
    endTurn(rig, id, rateLimited);
    await new Promise((r) => setTimeout(r, 30));
    expect(rig.svc.state().needsYou.filter((n) => n.kind === "lead_unavailable").length).toBe(1);
    expect(card(rig)!.id).toBe(first);
  });

  test("a turn end for another session is ignored", async () => {
    rig = makeRig();
    const { workerId } = await working(rig);
    endTurn(rig, workerId, rateLimited);
    await new Promise((r) => setTimeout(r, 30));
    expect(card(rig)).toBeUndefined();
  });
});

describe("a question the Lead was handed", () => {
  async function holdQuestion() {
    const w = await working((rig = makeRig()));
    const ctx = ctxOf(rig);
    const rowId = await ctx.mutate((d) => {
      const row = { id: "q1", since: Date.now(), taskId: w.taskId, workerId: w.workerId, kind: "worker_question", waitsOn: "lead", detail: { question: "which?" } };
      d.needsYou.push(row);
      return row.id;
    });
    return { ...w, rowId };
  }
  const row = (id: string) => rig.svc.state().needsYou.find((n) => n.id === id)!;

  test("goes to the user when the Lead's turn ends without an answer", async () => {
    const { id, rowId } = await holdQuestion();
    await ctxOf(rig).mutate((d) => { d.needsYou.find((n: any) => n.id === rowId).leadSeenAt = Date.now(); });
    endTurn(rig, id);
    await until(() => row(rowId).waitsOn !== "lead", "the hand-over");
    expect(row(rowId).handedReason).toBe("lead_passed");
  });

  test("whose report the Lead has not received yet stays held through an earlier turn end", async () => {
    const { id, rowId } = await holdQuestion();
    endTurn(rig, id);
    await new Promise((r) => setTimeout(r, 50));
    expect(row(rowId).waitsOn).toBe("lead");
  });

  test("goes to the user when the owner stops the Lead's turn", async () => {
    const { id, rowId } = await holdQuestion();
    await ctxOf(rig).mutate((d) => { d.needsYou.find((n: any) => n.id === rowId).leadSeenAt = Date.now(); });
    rig.svc.onLeadTurnEnding(id, { stopReason: "cancelled", at: Date.now() } as never);
    await until(() => row(rowId).waitsOn !== "lead", "the hand-over");
    expect(row(rowId).handedReason).toBe("lead_passed");
    expect(card(rig)).toBeUndefined();
  });

  test("goes straight to the user when the Lead becomes unavailable", async () => {
    const { id, rowId } = await holdQuestion();
    endTurn(rig, id, rateLimited);
    await until(() => row(rowId).waitsOn !== "lead", "the hand-over");
    expect(row(rowId).handedReason).toBe("lead_unavailable");
  });
});

describe("restarting the Lead", () => {
  test("clears the held state", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(rig, id, rateLimited);
    await until(() => card(rig) !== undefined, "the card");
    rig.svc.onLeadExited({ exitCode: 1 });
    await until(() => rig.svc.state().lead!.status === "stopped", "the lead to stop");
    await rig.svc.request({ kind: "restart_lead" } as never, LOCAL);
    expect(rig.svc.state().lead!.unavailable).toBeUndefined();
    expect(card(rig)).toBeUndefined();
    expect((rig.svc as unknown as { canDeliver(id: string): boolean }).canDeliver(id)).toBe(true);
  });
});
