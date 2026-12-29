import { afterEach, describe, expect, test } from "bun:test";
import type { LeadCtx } from "../../src/lead/service";
import { LEAD_EVENT } from "../../src/lead/templates";
import { LOCAL, makeRig, openLeadRow, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = (r: Rig) => (r.svc as unknown as { ctx: LeadCtx }).ctx;
const fresh = () => rig.svc.request({ kind: "start_fresh" } as never, LOCAL);
const compact = () => rig.svc.request({ kind: "compact_lead" } as never, LOCAL);
const lead = () => rig.svc.state().lead!;
const turnEnd = (id: string, stopReason = "end_turn") => rig.svc.onLeadTurnEnding(id, { stopReason, at: Date.now() } as never);

describe("start_fresh", () => {
  test("is refused with no open Lead and takes no arguments", async () => {
    rig = makeRig();
    await expect(fresh()).rejects.toMatchObject({ code: "LEAD_NOT_OPEN" });
    await openLeadRow(rig);
    await expect(rig.svc.request({ kind: "start_fresh", tool: "codex" } as never, LOCAL)).resolves.toBeDefined();
  });

  test("checks the tool still leads, as a switch does", async () => {
    let status: "ok" | "unknown" | "not_capable" = "ok";
    rig = makeRig({ leadToolStatus: () => status });
    await openLeadRow(rig);
    const rows = rig.rows.size;
    status = "unknown";
    await expect(fresh()).rejects.toMatchObject({ code: "LEAD_VENDOR_UNKNOWN" });
    status = "not_capable";
    await expect(fresh()).rejects.toMatchObject({ code: "LEAD_NOT_CAPABLE" });
    expect(rig.rows.size).toBe(rows);
  });

  test("opens a new row of the same tool with no handover, stops the old one, and keeps the project's work", async () => {
    rig = makeRig();
    const { id, taskId, workerId } = await working(rig);
    const forks: string[] = [];
    const real = rig.sessions.forkLead.bind(rig.sessions);
    rig.sessions.forkLead = (a, b) => { forks.push(a); return real(a, b); };
    const before = lead();

    const newId = String((await fresh()).sessionId);

    expect(newId).not.toBe(id);
    expect(forks).toEqual([]);
    expect(rig.rows.get(newId)).toMatchObject({ role: "lead", tool: "claude-code" });
    expect(rig.rows.get(newId)!.forkedFrom).toBeUndefined();
    expect(lead()).toMatchObject({ sessionId: newId, tool: before.tool, status: "running", concurrency: before.concurrency, workerMode: before.workerMode });
    expect(rig.svc.state().pastLeadSessionIds).toContain(id);
    expect(rig.stopped).toEqual([id]);
    expect(rig.started.at(-1)).toBe(newId);
    expect(ctxOf(rig).bridgeStopped.has(id)).toBe(true);
    expect(rig.svc.state().tasks.find((t) => t.id === taskId)!.state).toBe("working");
    expect(rig.svc.state().workers.find((w) => w.sessionId === workerId)!.wantRunning).toBe(true);
    expect(rig.svc.wire().lead).toMatchObject({ sessionId: newId, freshFrom: id });
  });

  test("a later switch or a new open drops the fresh-start mark", async () => {
    rig = makeRig({ leadToolStatus: () => "ok" });
    await openLeadRow(rig);
    await fresh();
    expect(lead().freshFrom).toBeDefined();
    await rig.svc.request({ kind: "switch_tool", tool: "codex" } as never, LOCAL);
    expect(lead().freshFrom).toBeUndefined();
    expect(rig.svc.wire().lead).not.toHaveProperty("freshFrom");
  });

  test("sends when the conversation was started fresh, and a switch keeps that time", async () => {
    rig = makeRig({ leadToolStatus: () => "ok" });
    await openLeadRow(rig);
    expect(rig.svc.wire().lead).not.toHaveProperty("freshAt");
    await rig.svc.request({ kind: "switch_tool", tool: "codex" } as never, LOCAL);
    expect(lead()).not.toHaveProperty("freshAt");
    expect(rig.svc.wire().lead).not.toHaveProperty("freshAt");

    await fresh();
    expect(lead().freshAt).toBe(lead().openedAt);
    expect(rig.svc.wire().lead).toMatchObject({ freshAt: lead().openedAt });

    await ctxOf(rig).mutate((d) => { d.lead!.freshAt = 1_000; d.lead!.openedAt = 1_000; });
    await rig.svc.request({ kind: "switch_tool", tool: "claude-code" } as never, LOCAL);
    expect(lead().openedAt).toBeGreaterThan(1_000);
    expect(rig.svc.wire().lead).toMatchObject({ freshAt: 1_000 });
  });

  test("a store with only the fresh-start mark sends the time the row opened, through a switch too", async () => {
    rig = makeRig({ leadToolStatus: () => "ok" });
    await openLeadRow(rig);
    await ctxOf(rig).mutate((d) => { d.lead!.freshFrom = "older"; d.lead!.openedAt = 2_000; delete d.lead!.freshAt; });
    expect(rig.svc.wire().lead).toMatchObject({ freshAt: 2_000 });
    await rig.svc.request({ kind: "switch_tool", tool: "codex" } as never, LOCAL);
    expect(rig.svc.wire().lead).toMatchObject({ freshAt: 2_000 });
  });

  test("a new open after a close forgets the fresh start", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    await fresh();
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    await openLeadRow(rig);
    expect(lead()).not.toHaveProperty("freshAt");
    expect(rig.svc.wire().lead).not.toHaveProperty("freshAt");
  });

  test("works mid-turn: the cut turn's line moves to the new Lead when that turn changed nothing", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    rig.deliverable = new Set();
    const ctx = ctxOf(rig);
    ctx.leadTurn = { line: { id: "reading", sessionId: id, kind: "lead-report", text: "a report", queuedAt: 1 } as never, changes: 0 };
    const newId = String((await fresh()).sessionId);
    expect(ctx.leadTurn).toBeUndefined();
    expect(ctx.outbox.lines.filter((l) => l.sessionId === newId).map((l) => l.id)[0]).toBe("reading");
  });

  test("states the fact to the new Lead and gives no instruction", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    const newId = String((await fresh()).sessionId);
    const line = rig.injected.find((l) => l.sessionId === newId && l.kind === "lead-event");
    expect(line?.text).toContain(LEAD_EVENT.lead_started_fresh({}));
    expect(LEAD_EVENT.lead_started_fresh({})).toContain("started this project's orchestrator fresh");
    expect(LEAD_EVENT.lead_started_fresh({})).not.toMatch(/\b(call|should|must)\b/i);
  });

  test("clears an unavailable Lead's repeated failures but keeps a usage limit, which belongs to the tool", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    await ctxOf(rig).mutate((d) => { d.lead!.unavailable = { reason: "error", since: 1 }; });
    await fresh();
    expect(lead().unavailable).toBeUndefined();
    await ctxOf(rig).mutate((d) => { d.lead!.unavailable = { reason: "usage_limit", since: 1 }; });
    await fresh();
    expect(lead().unavailable?.reason).toBe("usage_limit");
  });

  test("a paused Lead stays paused with the new row unstarted", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await rig.svc.request({ kind: "pause_lead" } as never, LOCAL);
    const newId = String((await fresh()).sessionId);
    expect(lead()).toMatchObject({ sessionId: newId, status: "paused" });
    expect(rig.started).not.toContain(newId);
    expect(rig.stopped).toEqual([id]);
  });

  test("the old run's permission cards are withdrawn", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    rig.svc.onLeadPermissionRequest(id, { permissionId: "p1", title: "Run it", command: "git log", options: [{ optionId: "once", label: "Once", kind: "allow_once" }, { optionId: "no", label: "No", kind: "reject" }] });
    await new Promise((r) => setTimeout(r, 30));
    await fresh();
    expect(rig.svc.state().approvals.map((a) => a.state)).toEqual(["withdrawn"]);
  });
});

describe("compact_lead", () => {
  test("is refused when not open, not running, mid-turn, or the tool cannot compact", async () => {
    rig = makeRig();
    await expect(compact()).rejects.toMatchObject({ code: "LEAD_NOT_OPEN" });
    const id = await openLeadRow(rig);
    await expect(compact()).rejects.toMatchObject({ code: "LEAD_CANNOT_COMPACT" });

    rig.rows.get(id)!.running = false;
    await expect(compact()).rejects.toMatchObject({ code: "LEAD_NOT_OPEN" });
    rig.rows.get(id)!.running = true;

    ctxOf(rig).leadTurn = { changes: 0 };
    await expect(compact()).rejects.toMatchObject({ code: "LEAD_TURN_OPEN" });
    ctxOf(rig).leadTurn = undefined;
    rig.deliverable = new Set();
    await expect(compact()).rejects.toMatchObject({ code: "LEAD_TURN_OPEN" });
  });

  test("calls the driver's compaction for the Lead row and holds its lines until the turn ends", async () => {
    const calls: string[] = [];
    rig = makeRig({ compactLead: async (id) => { calls.push(id); return {}; } });
    const id = await openLeadRow(rig);
    expect(await compact()).toEqual({});
    expect(calls).toEqual([id]);
    expect(rig.svc.wire().lead).toMatchObject({ compacting: true });

    ctxOf(rig).outbox.queue({ id: "u1", sessionId: id, kind: "lead-user", text: "words" });
    rig.svc.drainOutbox();
    expect(rig.injected.filter((l) => l.id === "u1")).toEqual([]);
    await expect(compact()).rejects.toMatchObject({ code: "LEAD_TURN_OPEN" });

    turnEnd(id);
    rig.svc.drainOutbox();
    expect(rig.injected.filter((l) => l.id === "u1")).toHaveLength(1);
    expect(rig.svc.wire().lead).not.toHaveProperty("compacting");
    expect(ctxOf(rig).leadFailures).toBe(0);
    expect(rig.svc.state().lead!.status).toBe("running");
  });

  test("a compaction that ran as its own turn and failed is not counted against the Lead", async () => {
    rig = makeRig({ compactLead: async () => ({}) });
    const id = await openLeadRow(rig);
    await compact();
    rig.svc.onLeadTurnEnding(id, { stopReason: "error", error: { category: "server_error", message: "boom", retryable: true }, at: Date.now() } as never);
    expect(ctxOf(rig).leadCompacting()).toBe(false);
    expect(ctxOf(rig).leadFailures).toBe(0);
    expect(lead().unavailable).toBeUndefined();
  });

  test("a failing compaction releases the hold and is refused as unable", async () => {
    rig = makeRig({ compactLead: async () => { throw new Error("rpc dead"); } });
    const id = await openLeadRow(rig);
    await expect(compact()).rejects.toMatchObject({ code: "LEAD_CANNOT_COMPACT" });
    ctxOf(rig).outbox.queue({ id: "u1", sessionId: id, kind: "lead-user", text: "words" });
    rig.svc.drainOutbox();
    expect(rig.injected.filter((l) => l.id === "u1")).toHaveLength(1);
  });

  test("an exit releases the hold", async () => {
    rig = makeRig({ compactLead: async () => ({}) });
    await openLeadRow(rig);
    await compact();
    expect(ctxOf(rig).leadCompacting()).toBe(true);
    rig.svc.onLeadExited({ exitCode: 1 });
    expect(ctxOf(rig).leadCompacting()).toBe(false);
  });

  test("a driver that reports its end holds until it finishes", async () => {
    let finish!: () => void;
    rig = makeRig({ compactLead: async () => ({ finished: new Promise<void>((r) => { finish = r; }) }) });
    const id = await openLeadRow(rig);
    await compact();
    ctxOf(rig).outbox.queue({ id: "u1", sessionId: id, kind: "lead-user", text: "words" });
    rig.svc.drainOutbox();
    expect(rig.injected.filter((l) => l.id === "u1")).toEqual([]);
    finish();
    await Promise.resolve();
    await Promise.resolve();
    expect(ctxOf(rig).leadCompacting()).toBe(false);
    expect(rig.injected.filter((l) => l.id === "u1")).toHaveLength(1);
  });

  test("a compaction the driver reports failed releases the hold and delivers the waiting line", async () => {
    let fail!: (e: Error) => void;
    rig = makeRig({ compactLead: async () => ({ finished: new Promise<void>((_, r) => { fail = r; }) }) });
    const id = await openLeadRow(rig);
    await compact();
    ctxOf(rig).outbox.queue({ id: "u1", sessionId: id, kind: "lead-user", text: "words" });
    fail(new Error("too little to compact"));
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
    expect(ctxOf(rig).leadCompacting()).toBe(false);
    expect(rig.injected.filter((l) => l.id === "u1")).toHaveLength(1);
  });

  test("the deadline releases a hold nothing ended and delivers the waiting line", async () => {
    rig = makeRig({ compactLead: async () => ({}), compactionMaxMs: 20 });
    const id = await openLeadRow(rig);
    await compact();
    ctxOf(rig).outbox.queue({ id: "u1", sessionId: id, kind: "lead-user", text: "words" });
    rig.svc.drainOutbox();
    expect(rig.injected.filter((l) => l.id === "u1")).toEqual([]);
    await new Promise((r) => setTimeout(r, 60));
    expect(ctxOf(rig).leadCompacting()).toBe(false);
    expect(rig.injected.filter((l) => l.id === "u1")).toHaveLength(1);
  });

  test("dispose clears the hold", async () => {
    rig = makeRig({ compactLead: async () => ({}) });
    await openLeadRow(rig);
    await compact();
    rig.svc.dispose();
    expect(ctxOf(rig).leadCompacting()).toBe(false);
  });

  test("a worker question raised during compaction still waits for the Lead", async () => {
    rig = makeRig({ compactLead: async () => ({}) });
    const { workerId } = await working(rig);
    await compact();
    rig.svc.onWorkerQuestion(workerId, { questionId: "q1", kind: "text", prompt: "Which database?" });
    await new Promise((r) => setTimeout(r, 30));
    const row = rig.svc.state().needsYou.find((n) => n.kind === "worker_question");
    expect(row).toBeDefined();
    expect(row).toMatchObject({ waitsOn: "lead" });
    expect((row as { handedReason?: string }).handedReason).toBeUndefined();
  });

  test("starting fresh during a compaction releases the hold for the new Lead", async () => {
    rig = makeRig({ compactLead: async () => ({}) });
    await openLeadRow(rig);
    await compact();
    const newId = String((await fresh()).sessionId);
    expect(ctxOf(rig).leadCompacting()).toBe(false);
    ctxOf(rig).outbox.queue({ id: "u1", sessionId: newId, kind: "lead-user", text: "words" });
    rig.svc.drainOutbox();
    expect(rig.injected.filter((l) => l.id === "u1")).toHaveLength(1);
  });
});

describe("Stop on the Lead", () => {
  test("a cancelled turn is delivered: its line is not sent again, and the next line goes through", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const ctx = ctxOf(rig);
    ctx.leadTurn = { line: { id: "reading", sessionId: id, kind: "lead-user", text: "words", queuedAt: 1 } as never, changes: 0 };
    turnEnd(id, "cancelled");
    expect(ctx.outbox.lines.some((l) => l.id === "reading")).toBe(false);
    expect(ctx.leadFailures).toBe(0);
    expect(lead().unavailable).toBeUndefined();

    ctx.outbox.queue({ id: "next", sessionId: id, kind: "lead-report", text: "an update" });
    rig.svc.drainOutbox();
    expect(rig.injected.filter((l) => l.id === "next")).toHaveLength(1);
    expect(rig.injected.filter((l) => l.id === "reading")).toEqual([]);
  });
});
