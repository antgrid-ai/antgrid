import { afterAll, describe, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import {
  CONFIRM_TIMEOUT_MS,
  DeliveryKindSchema,
  MAX_SUBMIT_ATTEMPTS,
  SessionBusDeliveryQueue,
  type BusInjectOutcome,
  type QueuedLine,
} from "../../src/session-bus/delivery-queue";
import { OUTBOX_LEAD_CAP, OUTBOX_WORKER_CAP } from "../../src/lead/contracts";
import { createLeadOutbox, outboxPath } from "../../src/lead/outbox";
import { LeadDeliveryKindSchema, eventLinesOf, renderLeadEvent, renderLeadReport } from "../../src/lead/templates";

const dirs: string[] = [];
function tempDir(): string {
  const d = realpathSync(mkdtempSync(join(tmpdir(), "lead-outbox-")));
  dirs.push(d);
  return d;
}
afterAll(() => {
  for (const d of dirs) rmSync(d, { recursive: true, force: true });
});

const LEAD = "lead-1";
const WORKER = "worker-1";

function harness(abDir: string, opts: { deliverable?: boolean; outcome?: BusInjectOutcome } = {}) {
  let clock = 1_000;
  const injected: QueuedLine[] = [];
  const workerDrops: QueuedLine[] = [];
  const state = { deliverable: opts.deliverable ?? false, outcome: opts.outcome ?? "awaiting-turn" };
  const make = () =>
    createLeadOutbox({
      abDir,
      projectId: "p1",
      canDeliver: () => state.deliverable,
      inject: (l) => {
        injected.push(l);
        return state.outcome;
      },
      leadSessionId: () => LEAD,
      onWorkerDrop: (l) => workerDrops.push(l),
      now: () => clock,
    });
  return { q: make(), make, injected, workerDrops, state, advance: (ms: number) => (clock += ms) };
}

const instr = (n: number, sessionId = WORKER) => ({ id: `i-${n}`, sessionId, kind: "lead-instruction", text: `do ${n}` });
const evt = (n: number) => ({ id: `e-${n}`, sessionId: LEAD, kind: "lead-event", text: renderLeadEvent([`event ${n}`]) });
const rep = (n: number) => ({
  id: `r-${n}`,
  sessionId: LEAD,
  kind: "lead-report",
  text: renderLeadReport({
    taskTitle: "t", goalTitles: [], workerName: "w", tool: "x", branch: "b", shortSha: "s", ahead: 0, behind: 0,
    baseBranch: "d", dirtyCount: 0, reportTail: `report ${n}`, outcome: "finished",
  }),
});
const user = (n: number) => ({ id: `u-${n}`, sessionId: LEAD, kind: "lead-user", text: `[Antgrid · message ${n}]\nhi` });

describe("lead outbox", () => {
  test("default deps equal today's bus values", () => {
    expect(DeliveryKindSchema.options).toEqual(["notify", "reply"]);
    expect(MAX_SUBMIT_ATTEMPTS).toBe(2);
    expect(CONFIRM_TIMEOUT_MS).toBeGreaterThan(0);
    expect(LeadDeliveryKindSchema.options).toEqual(["lead-instruction", "lead-report", "lead-event", "lead-user"]);
  });

  test("a lead kind is refused by the bus instance and a bus kind by the lead instance", () => {
    const dir = tempDir();
    const h = harness(dir);
    expect(h.q.queue({ id: "n", sessionId: WORKER, kind: "notify", text: "x" })).toEqual({ ok: false, code: "BAD_KIND" });
    const bus = new SessionBusDeliveryQueue({ abDir: dir, projectId: "bus-p", canDeliver: () => false, inject: () => "refused" });
    expect(bus.queue(instr(1))).toEqual({ ok: false, code: "BAD_KIND" });
  });

  test("the ninth line for one worker is QUEUE_FULL", () => {
    const h = harness(tempDir());
    for (let i = 0; i < OUTBOX_WORKER_CAP; i++) expect(h.q.queue(instr(i))).toEqual({ ok: true });
    expect(h.q.queue(instr(99))).toEqual({ ok: false, code: "QUEUE_FULL" });
    expect(h.q.queue(instr(100, "worker-2"))).toEqual({ ok: true });
  });

  test("over the Lead cap the oldest report goes first, then the oldest event, never a user line", () => {
    const h = harness(tempDir());
    // A user line between each pair keeps the merge from collapsing the fill.
    h.q.queue(rep(0));
    h.q.queue(user(0));
    h.q.queue(evt(0));
    h.q.queue(user(1));
    h.q.queue(rep(1));
    h.q.queue(user(2));
    let n = 3;
    while (h.q.lines.filter((l) => l.sessionId === LEAD).length < OUTBOX_LEAD_CAP) h.q.queue(user(n++));
    h.q.queue(evt(1));
    const ids = h.q.lines.map((l) => l.id);
    expect(ids).not.toContain("r-0");
    expect(ids).toContain("e-0");
    expect(ids).toContain("r-1");
    h.q.queue(user(n++));
    h.q.queue(user(n++));
    const after = h.q.lines.map((l) => l.id);
    expect(after).not.toContain("r-1");
    expect(after).not.toContain("e-0");
    expect(after.filter((i) => i.startsWith("u-")).length).toBe(n);
  });

  test("two events for the Lead coalesce into one line", () => {
    const h = harness(tempDir());
    h.q.queue(evt(1));
    h.q.queue(evt(2));
    expect(h.q.lines).toHaveLength(1);
    expect(eventLinesOf(h.q.lines[0]!.text)).toEqual(["event 1", "event 2"]);
    // A user line queued between keeps its order: the next event starts a new line.
    h.q.queue(user(1));
    h.q.queue(evt(3));
    expect(h.q.lines.map((l) => l.kind)).toEqual(["lead-event", "lead-user", "lead-event"]);
    // A submitted line is never merged into.
    const h2 = harness(tempDir(), { deliverable: true });
    h2.q.queue(evt(1));
    h2.q.queue(evt(2));
    expect(h2.q.lines).toHaveLength(2);
  });

  test("a line never confirmed is retried once, then dropped and the Lead told", () => {
    const h = harness(tempDir(), { deliverable: true });
    h.q.queue(instr(1));
    expect(h.injected).toHaveLength(1);
    h.advance(CONFIRM_TIMEOUT_MS + 1);
    h.q.drain(WORKER);
    expect(h.injected).toHaveLength(2);
    h.advance(CONFIRM_TIMEOUT_MS + 1);
    h.q.drain(WORKER);
    expect(h.injected).toHaveLength(2);
    expect(h.q.lines).toHaveLength(0);
    expect(h.workerDrops.map((l) => l.id)).toEqual(["i-1"]);
    h.q.dispose();
  });

  test("a lead-user line is never dropped and is not re-injected on a timer", () => {
    const h = harness(tempDir(), { deliverable: true });
    h.q.queue(user(1));
    for (let i = 0; i < 6; i++) {
      h.advance(CONFIRM_TIMEOUT_MS + 1);
      h.q.drain(LEAD);
    }
    const afterTimers = h.injected.length;
    expect(h.q.lines.map((l) => l.id)).toEqual(["u-1"]);
    expect(h.q.lines[0]!.sentAt).toBeUndefined();
    h.advance(CONFIRM_TIMEOUT_MS * 5);
    expect(h.injected.length).toBe(afterTimers);
    h.q.dispose();
  });

  test("a parked lead-user line does not hold back what the Lead is told after it is delivered", () => {
    const h = harness(tempDir(), { deliverable: true });
    h.q.queue(user(1));
    for (let i = 0; i < 4; i++) {
      h.advance(CONFIRM_TIMEOUT_MS + 1);
      h.q.drain(LEAD);
    }
    h.q.confirm(LEAD);
    expect(h.q.lines.map((l) => l.id)).toEqual(["u-1"]);
    h.q.drain(LEAD);
    h.q.confirm(LEAD);
    expect(h.q.lines).toHaveLength(0);
    h.q.dispose();
  });

  test("a dropped Lead-target line is not reported as a worker drop", () => {
    const h = harness(tempDir(), { deliverable: true });
    h.q.queue(rep(1));
    h.advance(CONFIRM_TIMEOUT_MS + 1);
    h.q.drain(LEAD);
    h.advance(CONFIRM_TIMEOUT_MS + 1);
    h.q.drain(LEAD);
    expect(h.q.lines).toHaveLength(0);
    expect(h.workerDrops).toEqual([]);
    h.q.dispose();
  });

  test("restart clears sentAt and keeps attempts", () => {
    const dir = tempDir();
    const h = harness(dir, { deliverable: true });
    h.q.queue(instr(1));
    expect(h.q.lines[0]!.sentAt).toBeDefined();
    h.q.dispose();
    const again = h.make();
    expect(again.lines).toHaveLength(1);
    expect(again.lines[0]!.sentAt).toBeUndefined();
    expect(again.lines[0]!.attempts).toBe(1);
  });

  test("an unreadable lead-outbox.json loads empty and keeps the bad file", () => {
    const dir = tempDir();
    const path = outboxPath(dir, "p1");
    mkdirSync(join(dir, "agents", "p1"), { recursive: true });
    writeFileSync(path, "{ not json");
    const h = harness(dir);
    expect(h.q.lines).toEqual([]);
    expect(existsSync(path)).toBe(false);
    const kept = readdirSync(join(dir, "agents", "p1")).filter((f) => f.startsWith("lead-outbox.json.bad-"));
    expect(kept).toEqual(["lead-outbox.json.bad-1000"]);
  });

  test("lines survive a reload from the file", () => {
    const dir = tempDir();
    const h = harness(dir);
    h.q.queue(instr(1));
    h.q.queue(user(1));
    expect(h.make().lines.map((l) => l.id)).toEqual(["i-1", "u-1"]);
  });
});
