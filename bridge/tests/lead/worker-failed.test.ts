import { afterEach, expect, test } from "bun:test";
import { LOCAL, makeRig, until, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const leadReports = (r: Rig) => r.injected.filter((l) => l.kind === "lead-report").map((l) => l.text).join("\n");
const leadEvents = (r: Rig) => r.injected.filter((l) => l.kind === "lead-event").map((l) => l.text).join("\n");
// Events reach the Lead one per boundary, so a line may still wait in the outbox.
const queuedForLead = () =>
  [...rig.injected.map((l) => l.text), ...(rig.svc as unknown as { ctx: { outbox: { lines: { text: string }[] } } }).ctx.outbox.lines.map((l) => l.text)].join("\n");
const state = () => rig.svc.state();
const open = (kind: string) => state().needsYou.filter((n) => n.kind === kind && n.resolvedAt === undefined);

const AUTH = { category: "auth", message: "OAuth token has expired" };

function fail(workerId: string, error: unknown = AUTH, reportTail = "old text"): void {
  rig.svc.onWorkerTurnEnd(workerId, { stopReason: "error", error, reportTail, at: Date.now() });
}
async function failTimes(workerId: string, n: number, error: unknown = AUTH): Promise<void> {
  for (let i = 1; i <= n; i += 1) {
    fail(workerId, error);
    await until(() => (state().workers[0]!.failedTurns?.count ?? 0) >= i || error !== AUTH, `failure ${i}`);
    await new Promise((r) => setTimeout(r, 20));
  }
}

test("an error turn end is reported as a failure with its message and the stale tail left out", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  const stallBefore = state().tasks[0]!.stall;
  fail(workerId);
  await until(() => leadReports(rig).includes("failed: sign-in"), "failure report");
  const text = leadReports(rig);
  expect(text).toContain("OAuth token has expired");
  expect(text).not.toContain("old text");
  expect(state().tasks[0]!.stall).toEqual(stallBefore);
  expect(state().workers[0]!.lastReportAt).toBeUndefined();
  expect(open("worker_failed")).toHaveLength(0);
});

test("a second sign-in failure raises one card, and a third raises no second", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  await failTimes(workerId, 2);
  const items = open("worker_failed");
  expect(items).toHaveLength(1);
  expect(items[0]!.detail).toEqual({ agent: "Claude Code", reason: "sign_in", message: "OAuth token has expired" });
  expect(state().tasks[0]!.history.some((h) => h.kind === "worker_failed")).toBe(true);
  expect(leadEvents(rig)).toContain("failed twice to sign in");
  await failTimes(workerId, 1);
  await until(() => (state().workers[0]!.failedTurns?.count ?? 0) >= 3, "third failure");
  expect(open("worker_failed")).toHaveLength(1);
});

test("the lead cannot message an agent whose card is open, and a retry delivers what waited", async () => {
  rig = makeRig();
  const { id, workerId } = await working(rig);
  rig.deliverable = new Set();
  const sent = await rig.call(id, "send_to_worker", { workerId, text: "queued before the failure" });
  expect(sent.ok).toBe(true);
  await failTimes(workerId, 2);
  const refused = await rig.call(id, "send_to_worker", { workerId, text: "after" });
  expect(refused.ok === false && refused.error.code).toBe("WORKER_FAILED");

  rig.deliverable = "all";
  rig.svc.deliveryEdges([workerId], []);
  const toWorker = () => rig.injected.filter((l) => l.sessionId === workerId).map((l) => l.text).join("\n");
  expect(toWorker()).not.toContain("queued before the failure");

  await rig.svc.request({ kind: "answer_needs_you", needsYouId: open("worker_failed")[0]!.id, choice: "retry" } as never, LOCAL);
  expect(open("worker_failed")).toHaveLength(0);
  expect(state().workers[0]!.failedTurns).toBeUndefined();
  expect(queuedForLead()).toContain("try again");
  await until(() => toWorker().includes("queued before the failure"), "held line delivered");
  const again = await rig.call(id, "send_to_worker", { workerId, text: "next" });
  expect(again.ok).toBe(true);
});

test("a finished turn resolves the card on its own", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  await failTimes(workerId, 2);
  expect(open("worker_failed")).toHaveLength(1);
  rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "done", at: Date.now() });
  await until(() => open("worker_failed").length === 0, "card resolved");
  expect(state().workers[0]!.failedTurns).toBeUndefined();
});

test("usage-limit failures never raise the card or move the stall counter", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  const stallBefore = state().tasks[0]!.stall;
  for (let i = 0; i < 3; i += 1) {
    fail(workerId, { category: "rate_limited", message: "usage limit reached", retryAfterMs: 60_000 });
    await new Promise((r) => setTimeout(r, 30));
  }
  expect(open("worker_failed")).toHaveLength(0);
  expect(state().workers[0]!.failedTurns).toBeUndefined();
  expect(state().tasks[0]!.stall).toEqual(stallBefore);
});

test("a failure while the user is in control does not count", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  await rig.svc.request({ kind: "step_in", sessionId: workerId } as never, LOCAL);
  fail(workerId);
  fail(workerId);
  await until(() => leadReports(rig).includes("failed: sign-in"), "failure report");
  await new Promise((r) => setTimeout(r, 30));
  expect(state().workers[0]!.failedTurns).toBeUndefined();
  expect(open("worker_failed")).toHaveLength(0);
});

test("stopping the task from the card pauses it and clears the count", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  await failTimes(workerId, 2);
  await rig.svc.request({ kind: "answer_needs_you", needsYouId: open("worker_failed")[0]!.id, choice: "stop_task" } as never, LOCAL);
  expect(state().tasks[0]!.state).toBe("paused");
  expect(state().workers[0]!.failedTurns).toBeUndefined();
  expect(open("worker_failed")).toHaveLength(0);
});

test("an agent that exits leaves only the exit card", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  await failTimes(workerId, 2);
  rig.svc.onWorkerExited(workerId, { exitCode: 1 });
  await until(() => open("worker_exited").length === 1, "exit card");
  expect(open("worker_failed")).toHaveLength(0);
});

test("the lead stopping a failed agent keeps the card, and it cannot restart or message it until the user retries", async () => {
  rig = makeRig();
  const { id, workerId } = await working(rig);
  await failTimes(workerId, 2);
  const stopped = await rig.call(id, "stop_worker", { workerId });
  expect(stopped.ok).toBe(true);
  expect(open("worker_failed")).toHaveLength(1);
  expect(state().workers[0]!.failedTurns?.count).toBe(2);

  const restarted = await rig.call(id, "restart_worker", { workerId });
  expect(restarted.ok === false && restarted.error.code).toBe("WORKER_FAILED");
  expect(rig.rows.get(workerId)!.running).toBe(false);
  const sent = await rig.call(id, "send_to_worker", { workerId, text: "try again" });
  expect(sent.ok === false && sent.error.code).toBe("WORKER_FAILED");

  await rig.svc.request({ kind: "answer_needs_you", needsYouId: open("worker_failed")[0]!.id, choice: "retry" } as never, LOCAL);
  const again = await rig.call(id, "restart_worker", { workerId });
  expect(again.ok).toBe(true);
  expect(rig.rows.get(workerId)!.running).toBe(true);
});

const toWorker = (workerId: string) => rig.injected.filter((l) => l.sessionId === workerId).map((l) => l.text).join("\n");

/** The core's order: the turn end is noted, then forwarded as work status, which
 *  releases the outbox at once; the card is decided later, after git. */
function endTurnAsTheCoreDoes(workerId: string, info: { stopReason: "error"; error: unknown; at: number }): void {
  rig.svc.onWorkerTurnEnding(workerId, info);
  rig.deliverable = "all";
  rig.svc.deliveryEdges([workerId], []);
  rig.svc.onWorkerTurnEnd(workerId, { ...info, reportTail: "" });
}

test("a line queued while the second failing turn runs waits for the user's retry", async () => {
  rig = makeRig();
  const { id, workerId } = await working(rig);
  await failTimes(workerId, 1);
  rig.deliverable = new Set();
  const sent = await rig.call(id, "send_to_worker", { workerId, text: "queued during the doomed turn" });
  expect(sent.ok).toBe(true);

  endTurnAsTheCoreDoes(workerId, { stopReason: "error", error: AUTH, at: Date.now() });
  expect(toWorker(workerId)).not.toContain("queued during the doomed turn");
  await until(() => open("worker_failed").length === 1, "the failed card");
  await new Promise((r) => setTimeout(r, 30));
  expect(toWorker(workerId)).not.toContain("queued during the doomed turn");

  await rig.svc.request({ kind: "answer_needs_you", needsYouId: open("worker_failed")[0]!.id, choice: "retry" } as never, LOCAL);
  await until(() => toWorker(workerId).includes("queued during the doomed turn"), "held line delivered after the retry");
});

test("a line queued during a first failing turn still reaches the agent", async () => {
  rig = makeRig();
  const { id, workerId } = await working(rig);
  rig.deliverable = new Set();
  const sent = await rig.call(id, "send_to_worker", { workerId, text: "after the first failure" });
  expect(sent.ok).toBe(true);

  endTurnAsTheCoreDoes(workerId, { stopReason: "error", error: AUTH, at: Date.now() });
  expect(toWorker(workerId)).toContain("after the first failure");
  await until(() => state().workers[0]!.failedTurns?.count === 1, "the first failure");
  expect((rig.svc as unknown as { ctx: { failingTurnEnds: Map<string, number[]> } }).ctx.failingTurnEnds.size).toBe(0);
  expect(open("worker_failed")).toHaveLength(0);
});

test("a second retry on a card already answered is refused and the lead hears one retry", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  await failTimes(workerId, 2);
  const needsYouId = open("worker_failed")[0]!.id;
  const retry = () => rig.svc.request({ kind: "answer_needs_you", needsYouId, choice: "retry" } as never, LOCAL);
  const [first, second] = await Promise.allSettled([retry(), retry()]);
  expect(first.status).toBe("fulfilled");
  expect(second.status === "rejected" && (second.reason as { code?: string }).code).toBe("ALREADY_ANSWERED");
  expect(queuedForLead().split("to try again").length - 1).toBe(1);
  expect(state().tasks[0]!.history.filter((h) => h.kind === "worker_retried")).toHaveLength(1);
});

const ERROR = { message: "socket hang up" };

async function failWithError(workerId: string, n: number): Promise<void> {
  for (let i = 1; i <= n; i += 1) {
    const before = state().workers.find((w) => w.sessionId === workerId)?.failedTurns?.count ?? 0;
    fail(workerId, ERROR);
    await until(() => (state().workers.find((w) => w.sessionId === workerId)?.failedTurns?.count ?? 0) > before, `error ${i}`);
  }
}

test("two errors raise the card but hold nothing: the lead may message, restart or hand the task on", async () => {
  rig = makeRig();
  const { id, workerId } = await working(rig);
  await failWithError(workerId, 2);
  const card = open("worker_failed");
  expect(card).toHaveLength(1);
  expect(card[0]!.detail?.reason).toBe("unknown");
  await until(() => queuedForLead().includes("failed twice in a row with an error"), "error event");
  expect(queuedForLead()).toContain("Nothing is held");

  const sent = await rig.call(id, "send_to_worker", { workerId, text: "try a smaller step" });
  expect(sent.ok).toBe(true);
  await until(() => toWorker(workerId).includes("try a smaller step"), "line delivered with the card open");

  const stopped = await rig.call(id, "stop_worker", { workerId });
  expect(stopped.ok).toBe(true);
  const restarted = await rig.call(id, "restart_worker", { workerId });
  expect(restarted.ok).toBe(true);
  expect(open("worker_failed")).toHaveLength(1);

  await rig.call(id, "stop_worker", { workerId });
  const fresh = await rig.call(id, "restart_worker", { workerId, fresh: true });
  expect(fresh.ok).toBe(true);
  // The card named the agent that was replaced.
  expect(open("worker_failed")).toHaveLength(0);
});

test("a line queued while a second error turn runs is not held", async () => {
  rig = makeRig();
  const { id, workerId } = await working(rig);
  await failWithError(workerId, 1);
  rig.deliverable = new Set();
  const sent = await rig.call(id, "send_to_worker", { workerId, text: "queued during the error turn" });
  expect(sent.ok).toBe(true);
  endTurnAsTheCoreDoes(workerId, { stopReason: "error", error: ERROR, at: Date.now() });
  expect(toWorker(workerId)).toContain("queued during the error turn");
  await until(() => open("worker_failed").length === 1, "the error card");
});

test("an error card turns into a held sign-in card when the next failure is sign-in", async () => {
  rig = makeRig();
  const { id, workerId } = await working(rig);
  await failWithError(workerId, 2);
  expect(open("worker_failed")[0]!.detail?.reason).toBe("unknown");
  await failWithError(workerId, 1);
  fail(workerId, AUTH);
  await until(() => open("worker_failed")[0]?.detail?.reason === "sign_in", "card now asks for a sign-in");
  expect(open("worker_failed")).toHaveLength(1);
  await until(() => queuedForLead().includes("failed twice to sign in"), "sign-in event");
  const refused = await rig.call(id, "send_to_worker", { workerId, text: "after" });
  expect(refused.ok === false && refused.error.code).toBe("WORKER_FAILED");
});
