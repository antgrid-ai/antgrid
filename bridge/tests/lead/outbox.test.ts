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
import { LEAD_LINE_TASK_IDS_MAX, OUTBOX_LEAD_CAP, OUTBOX_WORKER_CAP } from "../../src/lead/contracts";
import {
  LeadQueuedLineSchema,
  createLeadOutbox,
  leadLineNeedsYouIds,
  leadLineTaskIds,
  outboxPath,
  type LeadQueuedLine,
} from "../../src/lead/outbox";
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

function harness(abDir: string, opts: { deliverable?: boolean; outcome?: BusInjectOutcome; stopNote?: string } = {}) {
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
      stopNote: () => opts.stopNote,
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

describe("lead outbox lines carrying tasks and decisions", () => {
  const withIds = (
    l: Omit<QueuedLine, "queuedAt">,
    ids: Pick<LeadQueuedLine, "taskIds" | "needsYouIds">,
  ): Omit<LeadQueuedLine, "queuedAt"> => ({ ...l, ...ids });
  const evtFor = (n: number, taskIds: string[]) => withIds(evt(n), { taskIds });
  const dec = (n: number, sessionId = WORKER) => ({ id: `decisions:${sessionId}:${n}`, sessionId, kind: "lead-instruction", text: `decisions ${n}` });

  test("a second unsent decisions line for the same worker replaces the first in place", () => {
    const h = harness(tempDir());
    h.q.queue(instr(1));
    h.q.queue(dec(1));
    h.q.queue(instr(2));
    h.q.queue(dec(1, "worker-2"));
    h.q.queue(dec(2));
    expect(h.q.lines.map((l) => l.id)).toEqual(["i-1", "decisions:worker-1:2", "i-2", "decisions:worker-2:1"]);
    expect(h.q.lines[1]!.text).toBe("decisions 2");
    expect(h.q.lines[3]!.sessionId).toBe("worker-2");
  });

  test("a sent decisions line is never replaced", () => {
    const h = harness(tempDir(), { deliverable: true });
    h.q.queue(dec(1));
    expect(h.q.lines[0]!.sentAt).toBeDefined();
    h.q.queue(dec(2));
    expect(h.q.lines.map((l) => l.id)).toEqual(["decisions:worker-1:1", "decisions:worker-1:2"]);
  });

  describe("everything waiting for a worker goes in as one message", () => {
    const line = (id: string, text: string, sessionId = WORKER) => ({ id, sessionId, kind: "lead-instruction", text });
    const NOTE = "The stop still holds.";

    test("in order, held apart until it is handed over, and gone once its turn opens", () => {
      const h = harness(tempDir());
      h.q.queue(line("decisions:1", "use tabs"));
      h.q.queue(instr(1));
      h.q.queue(instr(2, "worker-2"));
      h.q.queue(instr(3));
      expect(h.q.lines.map((l) => l.id)).toEqual(["decisions:1", "i-1", "i-2", "i-3"]);
      h.state.deliverable = true;
      h.q.drain(WORKER);
      expect(h.injected.map((l) => [l.id, l.text])).toEqual([["i-1", "use tabs\n\ndo 1\n\ndo 3"]]);
      expect(h.q.confirm(WORKER)?.id).toBe("i-1");
      expect(h.q.lines.map((l) => l.id)).toEqual(["i-2"]);
    });

    test("a refused hand-over leaves the lines apart, so one can still be taken back", () => {
      const h = harness(tempDir(), { deliverable: true, outcome: "refused" });
      h.q.queue(instr(1));
      h.q.queue(instr(2));
      expect(h.injected.at(-1)!.text).toBe("do 1\n\ndo 2");
      expect(h.q.take((l) => l.id === "i-1")).toHaveLength(1);
      expect(h.q.lines.map((l) => l.text)).toEqual(["do 2"]);
    });

    test("what does not fit waits for the next turn", () => {
      const h = harness(tempDir());
      const long = "x".repeat(9_000);
      h.q.queue(line("a", long));
      h.q.queue(line("b", long));
      h.state.deliverable = true;
      h.q.drain(WORKER);
      expect(h.injected.map((l) => l.id)).toEqual(["a"]);
      h.q.confirm(WORKER);
      h.q.drain(WORKER);
      expect(h.injected.map((l) => l.id)).toEqual(["a", "b"]);
    });

    test("a line already tried goes again alone, so its attempts never drop one that was not", () => {
      const h = harness(tempDir(), { deliverable: true });
      h.q.queue(instr(1));
      h.q.queue(instr(2));
      h.advance(CONFIRM_TIMEOUT_MS + 1);
      h.q.drain(WORKER);
      expect(h.injected.map((l) => l.text)).toEqual(["do 1", "do 1"]);
      h.advance(CONFIRM_TIMEOUT_MS + 1);
      h.q.drain(WORKER);
      expect(h.workerDrops.map((l) => l.id)).toEqual(["i-1"]);
      expect(h.injected.at(-1)!.text).toBe("do 2");
    });

    test("a decision says a stop still holds, unless the go-ahead comes with it", () => {
      const sent = (lines: ReturnType<typeof line>[]) => {
        const h = harness(tempDir(), { stopNote: NOTE });
        for (const l of lines) h.q.queue(l);
        h.state.deliverable = true;
        h.q.drain(WORKER);
        return h.injected[0]!;
      };
      expect(sent([line("decisions:1", "use tabs")])).toMatchObject({ id: "decisions:1", text: `use tabs\n${NOTE}` });
      expect(sent([line("decisions:1", "use tabs"), instr(1)]).text).toEndWith(`do 1\n${NOTE}`);
      expect(sent([line("decisions:1", "use tabs"), line("stop-passed:g:1", "go on")]).text).toBe("use tabs\n\ngo on");
      expect(sent([instr(1)]).text).toBe("do 1");
    });
  });

  test("merging events unions taskIds in first-seen order and keeps today's text", () => {
    const h = harness(tempDir());
    h.q.queue(evtFor(1, ["a", "b"]));
    h.q.queue(evtFor(2, ["b", "c"]));
    expect(h.q.lines).toHaveLength(1);
    expect(leadLineTaskIds(h.q.lines[0]!)).toEqual(["a", "b", "c"]);
    expect(eventLinesOf(h.q.lines[0]!.text)).toEqual(["event 1", "event 2"]);
  });

  test("a report merged with an event unions taskIds too", () => {
    const h = harness(tempDir());
    h.q.queue(withIds(rep(1), { taskIds: ["t1"] }));
    h.q.queue(evtFor(1, ["t2", "t1"]));
    expect(h.q.lines).toHaveLength(1);
    expect(h.q.lines[0]!.kind).toBe("lead-report");
    expect(leadLineTaskIds(h.q.lines[0]!)).toEqual(["t1", "t2"]);
  });

  test("the union is capped, keeping the oldest", () => {
    const h = harness(tempDir());
    const ids = (from: number) => Array.from({ length: LEAD_LINE_TASK_IDS_MAX }, (_, i) => `t${from + i}`);
    h.q.queue(evtFor(1, ids(0)));
    h.q.queue(evtFor(2, ids(8)));
    expect(leadLineTaskIds(h.q.lines[0]!)).toEqual(Array.from({ length: LEAD_LINE_TASK_IDS_MAX }, (_, i) => `t${i}`));
  });

  test("taskIds survive save and reload", () => {
    const dir = tempDir();
    const h = harness(dir);
    h.q.queue(evtFor(1, ["a", "b"]));
    expect(leadLineTaskIds(h.make().lines[0]!)).toEqual(["a", "b"]);
  });

  test("a persisted line with malformed taskIds loads without them and the file is kept", () => {
    const dir = tempDir();
    const path = outboxPath(dir, "p1");
    mkdirSync(join(dir, "agents", "p1"), { recursive: true });
    const good = { id: "u-1", sessionId: LEAD, kind: "lead-user", text: "words", queuedAt: 1 };
    const bad = { id: "e-1", sessionId: LEAD, kind: "lead-event", text: renderLeadEvent(["x"]), queuedAt: 2, taskIds: "nope" };
    writeFileSync(path, JSON.stringify({ lines: [good, bad] }));
    expect(LeadQueuedLineSchema.parse(bad).taskIds).toBeUndefined();
    const h = harness(dir);
    expect(h.q.lines.map((l) => l.id)).toEqual(["u-1", "e-1"]);
    expect(leadLineTaskIds(h.q.lines[1]!)).toEqual([]);
    expect(readdirSync(join(dir, "agents", "p1")).filter((f) => f.includes(".bad-"))).toEqual([]);
  });

  test("a requeued event at the head keeps its place and nothing merges across a user line", () => {
    const h = harness(tempDir(), { deliverable: true, outcome: "awaiting-turn" });
    h.q.queue(evt(1));
    const sent = h.q.confirm(LEAD)!;
    expect(sent.id).toBe("e-1");
    h.state.deliverable = false;
    h.q.requeueFront(LEAD, sent);
    h.q.queue(user(1));
    h.q.queue(evt(2));
    h.q.queue(evt(3));
    expect(h.q.lines.map((l) => l.id)).toEqual(["e-1", "u-1", "e-2"]);
    expect(eventLinesOf(h.q.lines[0]!.text)).toEqual(["event 1"]);
    expect(eventLinesOf(h.q.lines[2]!.text)).toEqual(["event 2", "event 3"]);
  });

  test("ids are deduped and capped on the way in, so a reload keeps them", () => {
    const dir = tempDir();
    const h = harness(dir);
    const many = Array.from({ length: LEAD_LINE_TASK_IDS_MAX + 4 }, (_, i) => `t${i}`);
    h.q.queue(withIds(evt(1), { taskIds: ["t0", ...many], needsYouIds: ["q1", "q1"] }));
    const reloaded = h.make().lines[0]!;
    expect(leadLineTaskIds(reloaded)).toEqual(many.slice(0, LEAD_LINE_TASK_IDS_MAX));
    expect(leadLineNeedsYouIds(reloaded)).toEqual(["q1"]);
  });

  test("merging unions the questions a line carries", () => {
    const h = harness(tempDir());
    h.q.queue(withIds(rep(1), { taskIds: ["t1"], needsYouIds: ["q1"] }));
    h.q.queue(withIds(rep(2), { taskIds: ["t2"], needsYouIds: ["q2"] }));
    h.q.queue(evtFor(3, ["t1"]));
    expect(h.q.lines).toHaveLength(1);
    expect(leadLineNeedsYouIds(h.q.lines[0]!)).toEqual(["q1", "q2"]);
    expect(leadLineTaskIds(h.q.lines[0]!)).toEqual(["t1", "t2"]);
  });

  test("a merge that would cut a question id starts a new line instead", () => {
    const h = harness(tempDir());
    const qs = (from: number, n: number) => Array.from({ length: n }, (_, i) => `q${from + i}`);
    h.q.queue(withIds(evt(1), { needsYouIds: qs(0, 10) }));
    h.q.queue(withIds(evt(2), { needsYouIds: qs(10, 10) }));
    expect(h.q.lines).toHaveLength(2);
    expect(leadLineNeedsYouIds(h.q.lines[0]!)).toEqual(qs(0, 10));
    expect(leadLineNeedsYouIds(h.q.lines[1]!)).toEqual(qs(10, 10));
  });

  test("over the Lead cap a line carrying a question is never the one dropped", () => {
    const h = harness(tempDir());
    h.q.queue(withIds(rep(0), { needsYouIds: ["q1"] }));
    h.q.queue(user(0));
    h.q.queue(rep(1));
    let n = 1;
    while (h.q.lines.filter((l) => l.sessionId === LEAD).length < OUTBOX_LEAD_CAP) h.q.queue(user(n++));
    h.q.queue(user(n++));
    const ids = h.q.lines.map((l) => l.id);
    expect(ids).toContain("r-0");
    expect(ids).not.toContain("r-1");
    // With nothing left to drop, another question is still admitted past the cap.
    expect(h.q.queue(withIds(rep(2), { needsYouIds: ["q2"] }))).toEqual({ ok: true });
    expect(h.q.lines.map((l) => l.id)).toContain("r-2");
    h.q.queue(user(n++));
    expect(h.q.queue(rep(3))).toEqual({ ok: false, code: "QUEUE_FULL" });
  });

  test("a line carrying a question is parked at the attempt cap, not dropped", () => {
    const h = harness(tempDir(), { deliverable: true });
    h.q.queue(withIds(rep(1), { needsYouIds: ["q1"] }));
    for (let i = 0; i < 4; i++) {
      h.advance(CONFIRM_TIMEOUT_MS + 1);
      h.q.drain(LEAD);
    }
    expect(h.q.lines.map((l) => l.id)).toEqual(["r-1"]);
    expect(h.q.lines[0]!.sentAt).toBeUndefined();
    h.q.dispose();
  });

  test("confirm hands back the line with the questions it carried", () => {
    const h = harness(tempDir(), { deliverable: true });
    h.q.queue(withIds(rep(1), { taskIds: ["t1"], needsYouIds: ["q1"] }));
    const delivered = h.q.confirm(LEAD)!;
    expect(leadLineNeedsYouIds(delivered)).toEqual(["q1"]);
    expect(leadLineTaskIds(delivered)).toEqual(["t1"]);
    h.q.dispose();
  });
});
