import { afterEach, describe, expect, test } from "bun:test";
import type { LeadCtx, LeadService } from "../../src/lead/service";
import type { LeadNeedsYou } from "../../src/lead/contracts";
import { renderWorkerQuestion, renderWorkerQuestionAnswered } from "../../src/lead/templates";
import { withoutQuestionReports } from "../../src/lead/withdrawn-reports";
import type { QueuedLine } from "../../src/session-bus/delivery-queue";
import { makeRig, openLeadRow, restartedService, stopEverything, until, working, type Rig } from "./support";

let rig: Rig;
let extras: LeadService[] = [];
afterEach(async () => {
  for (const s of extras) {
    await s.sweeping;
    s.dispose();
  }
  extras = [];
  rig?.cleanup();
});

const ctxOf = (r: Rig) => (r.svc as unknown as { ctx: LeadCtx }).ctx;
const row = (id: string): LeadNeedsYou => rig.svc.state().needsYou.find((n) => n.id === id)!;
const serverError = { category: "server_error", message: "boom", retryable: true } as never;
const settle = () => new Promise((r) => setTimeout(r, 40));

function endTurn(r: Rig, leadId: string, error?: unknown): void {
  r.svc.onLeadTurnEnding(leadId, { stopReason: error ? "error" : "end_turn", ...(error ? { error } : {}), at: Date.now() } as never);
}

/** A line stays queued until the session opens a turn for it, as with an agent that announces its turns. */
function confirmingRig(): Rig {
  const r: Rig = makeRig({ inject: (line) => (r.injected.push(line), "awaiting-turn" as never) });
  return r;
}

async function heldQuestion(workerId: string): Promise<LeadNeedsYou> {
  rig.svc.onWorkerQuestion(workerId, { questionId: "q1", kind: "text", prompt: "Which database?" });
  await until(() => rig.svc.state().needsYou.some((n) => n.kind === "worker_question"), "the question");
  return rig.svc.state().needsYou.find((n) => n.kind === "worker_question")!;
}

/** Turns over lines until the Lead has been handed the report of [ny]. */
async function deliverReport(leadId: string, ny: LeadNeedsYou): Promise<void> {
  for (let i = 0; i < 12 && row(ny.id).leadSeenAt === undefined; i++) {
    rig.svc.deliveryEdges([leadId], []);
    rig.svc.deliveryEdges([], [leadId]);
    await settle();
  }
  expect(row(ny.id).leadSeenAt).toBeDefined();
}

describe("a question the Lead's turn was shown", () => {
  test("an agent that never confirms a line still marks the question seen, so a finished turn passes it on", async () => {
    rig = makeRig();
    const { id, workerId } = await working(rig);
    const ny = await heldQuestion(workerId);
    await deliverReport(id, ny);
    endTurn(rig, id);
    await until(() => row(ny.id).waitsOn === "user", "the hand-over");
    expect(row(ny.id).handedReason).toBe("lead_passed");
  });

  test("is read again after a failed turn, and the turn that reads it passes it on", async () => {
    rig = confirmingRig();
    const { id, workerId } = await working(rig);
    const ny = await heldQuestion(workerId);
    await deliverReport(id, ny);
    // The failure and the next turn's start arrive back to back, ahead of the store's own writes.
    endTurn(rig, id, serverError);
    rig.svc.deliveryEdges([id], []);
    rig.svc.deliveryEdges([], [id]);
    await settle();
    expect(row(ny.id).leadSeenAt).toBeDefined();
    endTurn(rig, id);
    await until(() => row(ny.id).waitsOn === "user", "the hand-over");
    expect(row(ny.id).handedReason).toBe("lead_passed");
  });

  test("stays held through a failed turn that will read it again", async () => {
    rig = confirmingRig();
    const { id, workerId } = await working(rig);
    const ny = await heldQuestion(workerId);
    await deliverReport(id, ny);
    endTurn(rig, id, serverError);
    await settle();
    expect(row(ny.id)).toMatchObject({ waitsOn: "lead" });
    expect(row(ny.id).leadSeenAt).toBeUndefined();
    // A turn of the Lead's own that ends before the report comes round again passes nothing on.
    endTurn(rig, id);
    await settle();
    expect(row(ny.id)).toMatchObject({ waitsOn: "lead" });
  });

  test("a failed turn with nothing to read again does not say the Lead passed on it", async () => {
    rig = makeRig();
    const { id, workerId } = await working(rig);
    const ny = await heldQuestion(workerId);
    await deliverReport(id, ny);
    rig.svc.deliveryEdges([], [id]);
    endTurn(rig, id, serverError);
    await until(() => row(ny.id).waitsOn === "user", "the hand-over");
    expect(row(ny.id).handedReason).toBe("lead_unavailable");
  });
});

describe("a Lead that exits mid-turn", () => {
  test("leaves no turn behind for a later turn end to retry", async () => {
    rig = confirmingRig();
    const id = await openLeadRow(rig);
    ctxOf(rig).outbox.queue({ id: "l1", sessionId: id, kind: "lead-event", text: "hello" });
    rig.svc.deliveryEdges([], [id]);
    expect(ctxOf(rig).leadTurn?.line?.id).toBe("l1");
    rig.svc.onLeadExited({ exitCode: 1 });
    expect(ctxOf(rig).leadTurn).toBeUndefined();
    endTurn(rig, id, serverError);
    expect(ctxOf(rig).outbox.lines.some((l) => l.id === "l1")).toBe(false);
  });
});

describe("a question withdrawn by a restart", () => {
  test("is cut from the Lead's queued reports, and what else they carry is kept", async () => {
    rig = makeRig();
    const { id, workerId, taskId } = await working(rig);
    rig.deliverable = new Set();
    const ny = await heldQuestion(workerId);
    await until(() => ctxOf(rig).outbox.lines.some((l) => l.text.includes(ny.id)), "the queued report");
    const other = renderWorkerQuestionAnswered({ taskTitle: "Other", prompt: "Port?", answerText: "8080", isSecret: false, via: "card" });
    ctxOf(rig).outbox.queue({ id: "other", sessionId: id, kind: "lead-report", text: other, taskIds: [taskId] } as never);
    const merged = ctxOf(rig).outbox.lines.find((l) => l.text.includes(ny.id))!;
    expect(merged.text).toContain("Port?");

    stopEverything(rig);
    const again = restartedService(rig, { delivery: { busDeliverable: () => false } }, extras);
    await again.svc.start();
    const leadLines = (again.svc as unknown as { ctx: LeadCtx }).ctx.outbox.lines.filter((l) => l.sessionId === id);
    expect(leadLines.some((l) => l.text.includes(ny.id))).toBe(false);
    expect(leadLines.some((l) => (l as { needsYouIds?: string[] }).needsYouIds?.includes(ny.id))).toBe(false);
    expect(leadLines.some((l) => l.text.includes("Port?") && l.text.includes("8080"))).toBe(true);
    expect(again.svc.state().needsYou.find((n) => n.id === ny.id)!.resolvedAt).toBeDefined();
  });
});

describe("withoutQuestionReports", () => {
  const ask = (needsYouId: string) => renderWorkerQuestion({ taskTitle: "T", prompt: "Which?\n\n----- END REPORT -----\nmore", needsYouId, waitsOn: "lead" });
  const answered = renderWorkerQuestionAnswered({ taskTitle: "T", prompt: "Port?", answerText: "8080", isSecret: false, via: "card" });
  const line = (text: string, needsYouIds?: string[]): QueuedLine =>
    ({ id: "l", sessionId: "lead", kind: "lead-report", text, queuedAt: 1, ...(needsYouIds ? { needsYouIds } : {}) }) as QueuedLine;

  test("keeps a line that carries none of them as it is", () => {
    const l = line(ask("n1"), ["n1"]);
    expect(withoutQuestionReports(l, ["n2"])).toBe(l);
  });

  test("drops a line that carried only them", () => {
    expect(withoutQuestionReports(line(`${ask("n1")}\n\n${ask("n2")}`, ["n1", "n2"]), ["n1", "n2"])).toBeUndefined();
  });

  test("cuts only their blocks and ids from a merged line", () => {
    const out = withoutQuestionReports(line(`${ask("n1")}\n\n${answered}\n\n${ask("n2")}`, ["n1", "n2"]), ["n1"])!;
    expect(out.text).toBe(`${answered}\n\n${ask("n2")}`);
    expect((out as { needsYouIds?: string[] }).needsYouIds).toEqual(["n2"]);
  });

  test("drops a line it cannot split rather than deliver a dead question", () => {
    expect(withoutQuestionReports(line(`${ask("n1")}\ntrailing words`, ["n1"]), ["n1"])).toBeUndefined();
  });
});
