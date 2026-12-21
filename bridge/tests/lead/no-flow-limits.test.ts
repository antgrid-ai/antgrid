import { afterEach, describe, expect, test } from "bun:test";
import { assignSlots } from "../../src/lead/commands/tasks";
import { LEAD_WORKER_TOOLS } from "../../src/lead/contracts";
import type { LeadCtx } from "../../src/lead/service";
import { LOCAL, makeRig, openLeadRow, provenTask, until, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = (r: Rig) => (r.svc as unknown as { ctx: LeadCtx }).ctx;
const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error!.code);
const say = async (text: string) => String((await rig.svc.request({ kind: "say", text } as never, LOCAL)).messageId);

describe("a Lead that is out of usage comes back by itself when the reset time is known", () => {
  const rateLimited = { category: "rate_limited", message: "limit reached", retryable: false, retryAfterMs: 3_600_000 } as never;
  const endTurn = (leadId: string, error?: unknown) =>
    rig.svc.onLeadTurnEnding(leadId, { stopReason: error ? "error" : "end_turn", ...(error ? { error } : {}), at: Date.now() } as never);
  const unavailable = () => rig.svc.state().lead!.unavailable;

  test("at resetsAt the Lead is available again and hears it, with no card answered", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(id, rateLimited);
    await until(() => unavailable() !== undefined, "the orchestrator to go down");
    const card = rig.svc.state().needsYou.find((n) => n.kind === "lead_unavailable")!;
    expect(unavailable()!.resetsAt).toBeGreaterThan(Date.now());
    await ctxOf(rig).mutate((d) => { d.lead!.unavailable!.resetsAt = Date.now() - 1; });
    await until(() => unavailable()?.wokenAt !== undefined, "the orchestrator to come back");
    expect(ctxOf(rig).leadHeld).toBe(false);
    await until(() => rig.injected.some((l) => l.text.includes("usage limit has reset")), "the back line");
    const after = rig.svc.state().needsYou.find((n) => n.id === card.id)!;
    expect(after.resolvedAt).toBeUndefined();
    // The card shows the Lead as waking, so its Wake button is not offered only to be refused.
    expect(after.detail?.wokenAt).toBeDefined();
  });

  test("a reset time that is already past is not retried at once", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(id, { ...(rateLimited as object), retryAfterMs: 0 });
    await until(() => unavailable() !== undefined, "the orchestrator to go down");
    expect(unavailable()!.resetsAt).toBeGreaterThanOrEqual(Date.now() + 50_000);
    await (rig.svc as unknown as { comeBackAfterLimit(): Promise<void> }).comeBackAfterLimit();
    expect(unavailable()!.wokenAt).toBeUndefined();
  });

  test("a reset time still ahead keeps it down, and so does a sign-in failure or a missing reset time", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    endTurn(id, rateLimited);
    await until(() => unavailable() !== undefined, "the orchestrator to go down");
    await (rig.svc as unknown as { comeBackAfterLimit(): Promise<void> }).comeBackAfterLimit();
    expect(unavailable()!.wokenAt).toBeUndefined();
    await ctxOf(rig).mutate((d) => {
      delete d.lead!.unavailable!.resetsAt;
    });
    await (rig.svc as unknown as { comeBackAfterLimit(): Promise<void> }).comeBackAfterLimit();
    expect(unavailable()!.wokenAt).toBeUndefined();
    await ctxOf(rig).mutate((d) => {
      d.lead!.unavailable!.reason = "sign_in";
      d.lead!.unavailable!.resetsAt = Date.now() - 1;
    });
    await (rig.svc as unknown as { comeBackAfterLimit(): Promise<void> }).comeBackAfterLimit();
    expect(unavailable()!.wokenAt).toBeUndefined();
  });
});

describe("a restarted agent may be a different kind", () => {
  const other = LEAD_WORKER_TOOLS.find((t) => t !== "claude-code")!;

  test("fresh: true with a tool starts that kind in the same copy; no tool keeps the old kind", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    await rig.call(t.id, "stop_worker", { workerId: t.workerId });
    const swapped = await rig.call(t.id, "restart_worker", { workerId: t.workerId, fresh: true, tool: other });
    expect(swapped.ok).toBe(true);
    const rows = rig.svc.state().workers;
    expect(rows[1]).toMatchObject({ tool: other, branch: t.branch });
    expect(rig.rows.get(rows[1]!.sessionId)!.tool).toBe(other);
    await rig.call(t.id, "stop_worker", { workerId: rows[1]!.sessionId });
    await rig.call(t.id, "restart_worker", { workerId: rows[1]!.sessionId, fresh: true });
    expect(rig.svc.state().workers[2]!.tool).toBe(other);
  });

  test("a hand-over the Lead chose is not reported back to it as the user's", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    await rig.call(t.id, "stop_worker", { workerId: t.workerId });
    expect((await rig.call(t.id, "restart_worker", { workerId: t.workerId, fresh: true })).ok).toBe(true);
    expect(rig.injected.some((l) => l.text.includes("handed the work to a fresh agent"))).toBe(false);
  });

  test("a tool that is not an installed worker kind, or a tool on a plain restart, is refused", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    await rig.call(t.id, "stop_worker", { workerId: t.workerId });
    expect(code(await rig.call(t.id, "restart_worker", { workerId: t.workerId, fresh: true, tool: "notepad" } as never))).toBe("INVALID_ARGUMENT");
    expect(code(await rig.call(t.id, "restart_worker", { workerId: t.workerId, tool: other }))).toBe("INVALID_ARGUMENT");
    expect(rig.svc.state().workers).toHaveLength(1);
  });
});

describe("pause works from queued, and resume puts the task back where it can run", () => {
  test("a queued task is paused, keeps no slot, and queues again on resume", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say("fix the login bug");
    const made = await rig.call(id, "create_task", {
      title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msg],
      goals: [{ title: "Fix", quote: "fix the login bug", userMessageId: msg, proof: { kind: "report" }, expects: "the commit" }],
    });
    const taskId = String((made as any).result.taskId);
    await ctxOf(rig).mutate((d) => {
      d.lead!.concurrency = 1;
      const t = d.tasks.find((x) => x.id === taskId)!;
      t.state = "queued";
      t.afterTaskIds = ["not-done"];
    });
    await rig.svc.request({ kind: "pause_task", taskId } as never, LOCAL);
    expect(rig.svc.state().tasks.find((t) => t.id === taskId)!.state).toBe("paused");
    await ctxOf(rig).mutate((d) => { d.tasks.find((x) => x.id === taskId)!.afterTaskIds = []; });
    await rig.svc.request({ kind: "resume_task", taskId } as never, LOCAL);
    await until(() => rig.svc.state().tasks.find((t) => t.id === taskId)!.state === "working", "the task to take its slot");
  });
});

describe("a done task still takes a decision and a replaced goal", () => {
  test("record_decision and replace_goal work on a done task; a closed one is refused", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const msg = await say("Use postgres for storage. Fix the signup bug instead.");
    const first = rig.svc.state().tasks[0]!.goals[0]!;
    // As a real finish leaves it: every goal done.
    await ctxOf(rig).mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId)!;
      t.state = "done";
      for (const g of t.goals) g.state = "done";
    });
    const dec = await rig.call(id, "record_decision", { taskId, text: "Storage is postgres", quote: "Use postgres for storage", userMessageId: msg });
    expect(code(dec)).toBe("ok");
    const replaced = await rig.call(id, "replace_goal", {
      goalId: first.id, title: "Signup", quote: "Fix the signup bug", userMessageId: msg, proof: { kind: "report" }, expects: "the signup fix",
    });
    expect(code(replaced)).toBe("ok");
    const after = rig.svc.state().tasks.find((t) => t.id === taskId)!;
    expect(after.state).toBe("working");
    expect(after.goals.find((g) => g.id === first.id)!.state).toBe("dropped");
    expect(after.goals.some((g) => g.state === "open" && g.replaces === first.id)).toBe(true);
    await ctxOf(rig).mutate((d) => { d.tasks.find((t) => t.id === taskId)!.closedAt = Date.now(); });
    expect(code(await rig.call(id, "record_decision", { taskId, text: "Storage is postgres", quote: "Use postgres for storage", userMessageId: msg }))).not.toBe("ok");
  });
});

describe("an agent's branch may be a base whether or not its agent is still writing", () => {
  test("a task can start from a branch while its agent works, told what that means, and after it finishes", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    const msg = await say(`then build the rest on top of ${t.branch}`);
    const stack = () =>
      rig.call(t.id, "create_task", {
        title: "Rest", short: "Rest", areas: ["rest"], userMessageIds: [msg],
        goals: [{ title: "Rest", quote: "build the rest", userMessageId: msg, proof: { kind: "report" }, expects: "the report" }],
        base: { branch: t.branch, quote: `on top of ${t.branch}`, userMessageId: msg },
      });
    const live = await stack();
    expect(code(live)).toBe("ok");
    expect(String((live as any).result.note)).toContain("committed there now");
    await rig.svc.request({ kind: "cancel_task", taskId: t.taskId, confirmed: true } as never, LOCAL);
    const settled = await stack();
    expect(code(settled)).toBe("ok");
    expect((settled as any).result.note).toBeUndefined();
  });
});

describe("a paused Lead holds the queue", () => {
  async function queuedTask() {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say("fix the login bug");
    const made = await rig.call(id, "create_task", {
      title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msg],
      goals: [{ title: "Fix", quote: "fix the login bug", userMessageId: msg, proof: { kind: "report" }, expects: "the commit" }],
    });
    const taskId = String((made as any).result.taskId);
    // Blocked on a dependency, so it stays queued until the test lets it go.
    await ctxOf(rig).mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId)!;
      t.state = "queued";
      t.afterTaskIds = ["not-done"];
    });
    const task = () => rig.svc.state().tasks.find((t) => t.id === taskId)!;
    const unblock = () => ctxOf(rig).mutate((d) => { d.tasks.find((x) => x.id === taskId)!.afterTaskIds = []; });
    return { taskId, task, unblock };
  }

  test("pausing the Lead keeps a queued task from starting, and resuming starts it", async () => {
    const { task, unblock } = await queuedTask();
    await rig.svc.request({ kind: "pause_lead" } as never, LOCAL);
    await unblock();
    // Any slot pass while paused must leave it queued.
    await assignSlots(ctxOf(rig));
    expect(task().state).toBe("queued");
    expect(task().now?.text).toBe("Queued · Starts when the orchestrator resumes");
    await rig.svc.request({ kind: "resume_lead" } as never, LOCAL);
    await until(() => task().state === "working", "the queued task to start on resume");
  });

  test("stopping all work pauses queued tasks too, so nothing new starts", async () => {
    const { task, unblock } = await queuedTask();
    await rig.svc.request({ kind: "stop_all" } as never, LOCAL);
    expect(task().state).toBe("paused");
    expect(task().history.some((h) => h.kind === "task_paused")).toBe(true);
    await unblock();
    await rig.svc.request({ kind: "resume_lead" } as never, LOCAL);
    await assignSlots(ctxOf(rig));
    // Stop paused it; only the user's resume of the task brings it back.
    expect(task().state).toBe("paused");
  });
});
