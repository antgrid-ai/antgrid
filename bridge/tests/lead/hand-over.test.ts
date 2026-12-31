import { afterEach, describe, expect, setDefaultTimeout, spyOn, test } from "bun:test";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { LeadRefusal, type LeadStoreState, type LeadTask } from "../../src/lead/contracts";
import { assignSlots } from "../../src/lead/commands/tasks";
import type { LeadService } from "../../src/lead/service";
import { LEAD_USER_PREFIX_RE } from "../../src/lead/templates";
import {
  LOCAL, ctxOf, draftTask, git, handedOver, makeRig, openLeadRow, restartedService, stopEverything, until, userSession, working,
  type Rig, type SessionPlace, type UserSession,
} from "./support";

// Nearly all the time here is git starting up, which a loaded machine can stretch past the default 5 s limit.
setDefaultTimeout(60_000);

const PLACES: SessionPlace[] = ["folder", "copy"];
const ASK = "finish the login fix and commit it";

let rig: Rig;
let extras: LeadService[] = [];
afterEach(() => {
  for (const x of extras) x.dispose();
  extras = [];
  rig?.cleanup();
});

const request = (body: object, svc = rig.svc): Promise<any> => svc.request(body as never, LOCAL) as Promise<any>;
const mutate = (fn: (d: LeadStoreState) => void) => ctxOf(rig.svc).mutate(fn);
const taskOf = (id: string, svc = rig.svc): LeadTask => svc.state().tasks.find((t) => t.id === id)!;
const step = (id: string, svc = rig.svc) => taskOf(id, svc).handOver?.step;
const workerRows = (s: UserSession, svc = rig.svc) => svc.state().workers.filter((w) => w.sessionId === s.id);
const callsOf = (s: UserSession, kind: string): number => rig.calls.filter((c) => c === `${kind}:${s.id}`).length;
const sentTo = (id: string, lines: readonly { sessionId: string; text: string }[] = rig.injected): string[] =>
  lines.filter((l) => l.sessionId === id).map((l) => l.text);
const refusedWith = (code: string) => ({ ok: false, error: { code } });

const attach = async (s: UserSession, text = ASK): Promise<string> =>
  (await request({ kind: "say", text, handOverSessionId: s.id })).messageId;

const plan = (lead: string, s: UserSession, messageId: string, over: object = {}) => rig.call(lead, "create_task", {
  title: "Login fix", short: "Login", areas: ["auth"], userMessageIds: [messageId], sessionId: s.id,
  goals: [{ title: "Fix it", quote: "finish the login fix", userMessageId: messageId, proof: { kind: "report" }, expects: "the commit that fixes it" }],
  ...over,
});
const idOf = (made: any): string => {
  if (!made.ok) throw new Error(JSON.stringify(made));
  return made.result.taskId;
};
const start = (lead: string, taskId: string, instruction = "Finish the login fix.") =>
  rig.call(lead, "start_worker", { taskId, tool: "codex", name: "Ignored", instruction });

/** A started task that continues the session, before the Lead asks for it. */
async function planned(where: SessionPlace | UserSession, over: Parameters<typeof makeRig>[0] = {}) {
  if (typeof where === "string") {
    rig = makeRig(over);
    // Nothing is taken before the start-up has settled what a crash left.
    await rig.svc.start();
  }
  const s = typeof where === "string" ? userSession(rig, { place: where }) : where;
  const lead = rig.svc.state().lead?.sessionId ?? (await openLeadRow(rig));
  const messageId = await attach(s);
  const taskId = idOf(await plan(lead, s, messageId));
  await request({ kind: "start_task", taskId });
  rig.calls.length = 0;
  rig.injected.length = 0;
  return { lead, s, messageId, taskId };
}

/** The same, asked for while the session still answers the user. */
async function waiting(where: SessionPlace, over: Parameters<typeof makeRig>[0] = {}) {
  const p = await planned(where, over);
  rig.deliverable = new Set([p.lead]);
  expect(await start(p.lead, p.taskId)).toMatchObject({ ok: true, result: { status: "waiting", reason: "replying" } });
  return p;
}
const endReply = (s: UserSession): void => {
  (rig.deliverable as Set<string>).add(s.id);
  rig.svc.deliveryEdges([s.id], []);
};
const settled = (): Promise<unknown> => mutate(() => {});
const taken = (taskId: string, svc = rig.svc): Promise<void> => until(() => step(taskId, svc) === "running", "the session to be taken over");

/** The session is still waited for, once everything the change could have begun has been written. */
async function stillWaiting(s: UserSession, taskId: string): Promise<void> {
  for (let i = 0; i < 3; i++) await settled();
  expect(step(taskId)).toBe("waiting");
  untouched(s);
}

/** The session was not stopped, started or marked. */
function untouched(s: UserSession): void {
  expect(rig.calls.filter((c) => c.endsWith(`:${s.id}`))).toEqual([]);
  expect(rig.rows.get(s.id)).toMatchObject({ running: true, mode: "terminal" });
  expect(rig.rows.get(s.id)!.leadTaskId).toBeUndefined();
}
/** The user's again after an attempt: unmarked, with its conversation, and no agent in the store. */
function givenUp(s: UserSession): void {
  expect(rig.rows.get(s.id)!.leadTaskId).toBeUndefined();
  expect(rig.rows.get(s.id)!.leadHandedOver).toBeUndefined();
  expect(workerRows(s).filter((w) => !w.gone)).toEqual([]);
  expect(ctxOf(rig.svc).outbox.lines.filter((l) => l.sessionId === s.id)).toEqual([]);
}

/** Holds the hand over at `point` until the returned function is called. */
function parkAt(point: string): { reached: () => Promise<void>; go: (err?: Error) => void } {
  let at = false;
  let go!: (err?: Error) => void;
  const held = new Promise<void>((resolve, reject) => { go = (err) => (err ? reject(err) : resolve()); });
  rig.handOver.at = (p) => {
    if (p !== point || at) return;
    at = true;
    return held;
  };
  return { reached: () => until(() => at, `the hand over to reach "${point}"`), go };
}

describe("putting a session on a message", () => {
  test("is refused on a message for a task, and with the reason it cannot be continued", async () => {
    rig = makeRig({ workerToolAvailable: (t) => t !== "codex" });
    const lead = await openLeadRow(rig);
    const s = userSession(rig, { place: "folder" });
    const { taskId } = await draftTask(rig, lead);
    const say = (over: object) => request({ kind: "say", text: ASK, ...over });
    await expect(say({ handOverSessionId: s.id, targetTaskId: taskId })).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    await expect(say({ handOverSessionId: "nope" })).rejects.toMatchObject({ code: "HAND_OVER_NO_SESSION" });
    rig.handOver.refusals.set(s.id, new LeadRefusal("HAND_OVER_NO_CONVERSATION", "no conversation"));
    await expect(say({ handOverSessionId: s.id })).rejects.toMatchObject({ code: "HAND_OVER_NO_CONVERSATION" });
    await expect(say({ handOverSessionId: userSession(rig, { place: "folder", tool: "codex" }).id })).rejects.toMatchObject({ code: "TOOL_NOT_WORKER_CAPABLE" });
    rig.rows.get(lead)!.checkoutId = "main";
    await expect(say({ handOverSessionId: lead })).rejects.toMatchObject({ code: "HAND_OVER_TAKEN" });
    expect(rig.svc.state().userMessages.filter((m) => m.handOver)).toEqual([]);
  });

  test("is refused while a task already has it", async () => {
    const { s } = await planned("folder");
    await expect(attach(s)).rejects.toMatchObject({ code: "HAND_OVER_TAKEN" });
  });

  test("tells the Lead what the session is and what it holds", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    const s = userSession(rig, { place: "copy" });
    rig.rows.get(s.id)!.name = 'Fix ] the\n"login"';
    const messageId = await attach(s);
    expect(rig.svc.state().userMessages.find((m) => m.id === messageId)!.handOver).toMatchObject({ sessionId: s.id });
    const line = sentTo(lead).at(-1)!;
    const prefix = LEAD_USER_PREFIX_RE.exec(line)!;
    expect(prefix[1]).toBe(messageId);
    expect(line.slice(prefix[0].length)).toBe(ASK);
    for (const part of [s.id, s.branch, "1 uncommitted", "claude-code", "idle"]) expect(prefix[0]).toContain(part);
  });
});

describe("planning a task that continues a session", () => {
  test("needs a message the user put it on", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    const s = userSession(rig, { place: "folder" });
    const other = userSession(rig, { place: "folder" });
    const plain = (await request({ kind: "say", text: ASK })).messageId;
    expect(await plan(lead, s, plain)).toMatchObject(refusedWith("INVALID_ARGUMENT"));
    expect(await plan(lead, other, await attach(s))).toMatchObject(refusedWith("INVALID_ARGUMENT"));
  });

  test("takes no branch of its own, and stores no base", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    const s = userSession(rig, { place: "folder" });
    const text = `${ASK}, from main`;
    const id = await attach(s, text);
    for (const over of [{ noBranch: true }, { base: { branch: "main", quote: text, userMessageId: id } }, { newBranch: { name: "fix/login" } }]) {
      expect(await plan(lead, s, id, over)).toMatchObject(refusedWith("INVALID_ARGUMENT"));
    }
    const taskId = idOf(await plan(lead, s, id));
    expect(taskOf(taskId).base).toBeUndefined();
    expect(taskOf(taskId).handOver).toMatchObject({ sessionId: s.id, name: s.name, tool: s.tool, step: "planned" });
    await expect(request({ kind: "edit_draft", taskId, base: "main" })).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    const before = rig.injected.length;
    await request({ kind: "start_task", taskId });
    expect(taskOf(taskId).state).toBe("working");
    // The Lead must not expect work on a branch made for the task.
    const line = sentTo(lead, rig.injected.slice(before)).find((t) => t.includes("started"))!;
    expect(line).toContain(s.name);
    expect(line).not.toContain("branch");
  });

  test("the to-do list cannot take it", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    const s = userSession(rig, { place: "folder" });
    const messageId = await attach(s);
    const taskId = idOf(await plan(lead, s, messageId));
    const before = structuredClone(taskOf(taskId));
    const merge = { title: "Merge it", quote: ASK, userMessageId: messageId, proof: { kind: "merge", into: "main" }, expects: "the merge commit" };
    expect(await rig.call(lead, "update_todos", { changes: [{ op: "change_scope", taskId, goals: [merge], why: "w" }] })).toMatchObject(refusedWith("INVALID_ARGUMENT"));
    await expect(request({ kind: "todo_ok", taskId })).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    expect(taskOf(taskId)).toEqual(before);
  });

  test("may end in a merge, and one session is on one live task", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    const s = userSession(rig, { place: "copy" });
    const text = `${ASK}, then merge it into main`;
    const id = await attach(s, text);
    const again = await attach(s);
    const goals = [{ title: "Merge it", quote: text, userMessageId: id, proof: { kind: "merge", into: "main" }, expects: "the merge commit" }];
    const taskId = idOf(await plan(lead, s, id, { goals }));
    expect(await plan(lead, s, again)).toMatchObject(refusedWith("HAND_OVER_TAKEN"));
    // The draft it replaces does not stand in its own way.
    expect(await plan(lead, s, id, { goals, replaceDraftId: taskId })).toMatchObject({ ok: true });
  });

  test("a base the user picked on the draft is not dropped for it", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    const s = userSession(rig, { place: "folder" });
    const id = await attach(s);
    const taskId = idOf(await plan(lead, s, id, { sessionId: undefined }));
    await request({ kind: "edit_draft", taskId, base: s.branch });
    expect(await plan(lead, s, id, { replaceDraftId: taskId })).toMatchObject(refusedWith("INVALID_ARGUMENT"));
    expect(taskOf(taskId).base).toMatchObject({ branch: s.branch, by: "user" });
  });

  test("words that are only in the session's own history back no goal", async () => {
    const said = "merge it into main when you are done";
    rig = makeRig({ transcript: async () => ({ liveTurn: null, frames: [historyFrame(said)] }) as never });
    const lead = await openLeadRow(rig);
    const s = userSession(rig, { place: "folder" });
    const id = await attach(s);
    const read = await rig.call(lead, "read_agent_history", { workerId: s.id });
    expect((read as unknown as { result: { text: string } }).result.text).toContain(said);
    const goals = [{ title: "Merge it", quote: said, userMessageId: id, proof: { kind: "merge", into: "main" }, expects: "the merge commit" }];
    expect(await plan(lead, s, id, { goals })).toMatchObject(refusedWith("QUOTE_NOT_FOUND"));
  });
});

const historyFrame = (text: string) => ({ type: "agent:item-added", turnId: "t1", itemId: "i1", item: { kind: "message", role: "user", text } });

describe("taking a session that is free", () => {
  for (const place of PLACES) {
    test(`${place}: it restarts as the task's agent, in chat, with one message that holds the goals as they are then`, async () => {
      const { lead, s, taskId } = await planned(place);
      const extra = (await request({ kind: "say", text: "also update the changelog", targetTaskId: taskId })).messageId;
      expect(await rig.call(lead, "add_goal", {
        taskId, title: "Update the changelog", quote: "update the changelog", userMessageId: extra, proof: { kind: "report" }, expects: "the changelog line",
      })).toMatchObject({ ok: true });
      expect(await start(lead, taskId)).toMatchObject({
        ok: true, result: { status: "waiting", workerId: s.id, tool: s.tool, name: s.name, reason: "ready" },
      });
      await taken(taskId);
      await until(() => sentTo(s.id).length > 0, "the first message");
      expect(rig.rows.get(s.id)).toMatchObject({ running: true, mode: "chat", leadTaskId: taskId, leadHandedOver: true });
      expect(callsOf(s, "stop")).toBe(1);
      expect(callsOf(s, "start")).toBe(1);
      expect(sentTo(s.id)).toHaveLength(1);
      for (const part of ["Finish the login fix.", "Fix it", "Update the changelog", s.branch]) expect(sentTo(s.id)[0]).toContain(part);
      expect(taskOf(taskId).busy).toBeUndefined();
      expect(taskOf(taskId).handOver!.instruction).toBeUndefined();
      expect(git(s.folder, "rev-parse", "HEAD")).toBe(s.commit);
      await until(() => sentTo(lead).some((t) => t.includes(`(${s.id})`) && t.includes(s.branch)), "the Lead to be told");
    });

    test(`${place}: it leaves the state the other hand over tests start from`, async () => {
      const shape = (id: string, s: UserSession) => {
        const { since: _s, ...handOver } = taskOf(id).handOver!;
        const { startedAt: _a, taskId: _t, decisionIdsSent: _d, decisionIdsSeen: _e, ...worker } = workerRows(s)[0]!;
        const row = rig.rows.get(s.id)!;
        return {
          handOver, worker: { ...worker, profile: Object.keys(worker.profile).sort() }, base: taskOf(id).base, goals: taskOf(id).goals.map((g) => g.state),
          row: { mode: row.mode, running: row.running, marked: row.leadHandedOver, own: row.leadTaskId === id },
        };
      };
      const { lead, s, taskId } = await planned(place);
      await start(lead, taskId);
      await taken(taskId);
      const real = shape(taskId, s);
      rig.cleanup();
      rig = makeRig();
      const h = await handedOver(rig, place);
      expect(shape(h.taskId, h.s)).toEqual(real);
    });
  }

  test("a stopped session is taken too, and a second start is refused", async () => {
    const { lead, s, taskId } = await planned("copy");
    rig.rows.get(s.id)!.running = false;
    rig.deliverable = new Set([lead]);
    await start(lead, taskId);
    await taken(taskId);
    expect(await start(lead, taskId)).toMatchObject(refusedWith("WORKER_LIMIT"));
  });

  test("a session that can no longer be continued is refused at once, and the task stays as it was", async () => {
    const { lead, s, taskId } = await planned("folder");
    rig.handOver.refusals.set(s.id, new LeadRefusal("HAND_OVER_NO_CONVERSATION", "no conversation"));
    expect(await start(lead, taskId)).toMatchObject(refusedWith("HAND_OVER_NO_CONVERSATION"));
    expect(taskOf(taskId).handOver).toMatchObject({ step: "planned" });
    expect(taskOf(taskId).handOver!.failed).toBeUndefined();
    const { taskId: other } = await draftTask(rig, lead);
    expect(await rig.call(lead, "start_worker", { taskId, tool: "codex", name: "x", instruction: "x", earlierTaskIds: [other] })).toMatchObject(refusedWith("INVALID_ARGUMENT"));
    untouched(s);
  });
});

describe("a session that is still replying", () => {
  for (const edge of ["its own", "unattributed"] as const) {
    test(`is left alone, and taken when the reply ends (${edge} edge)`, async () => {
      const { lead, s, taskId } = await waiting("folder");
      await stillWaiting(s, taskId);
      expect(taskOf(taskId).busy).toBeUndefined();
      expect((await rig.call(lead, "get_state", { taskIds: [taskId] }) as any).result.tasks[0].handOver).toEqual({ sessionId: s.id, step: "waiting", waitingFor: "replying" });
      (rig.deliverable as Set<string>).add(s.id);
      rig.svc.deliveryEdges([edge === "its own" ? s.id : ""], []);
      await taken(taskId);
    });
  }

  test("asking again only replaces the instruction", async () => {
    const { lead, s, taskId } = await waiting("folder");
    const { since } = taskOf(taskId).handOver!;
    await start(lead, taskId, "Do the second thing.");
    expect(taskOf(taskId).handOver!.since).toBe(since);
    endReply(s);
    await until(() => sentTo(s.id).length > 0, "the first message");
    expect(sentTo(s.id)[0]).toContain("Do the second thing.");
    expect(sentTo(s.id)[0]).not.toContain("Finish the login fix.");
  });

  test("a question to the user is waited for as well", async () => {
    const { lead, s, taskId } = await planned("folder");
    rig.deliverable = new Set([lead]);
    rig.rows.get(s.id)!.workStatus = "attention";
    expect(await start(lead, taskId)).toMatchObject({ ok: true, result: { reason: "waiting_for_user" } });
  });

  test("take it now does not wait for the reply", async () => {
    const { taskId } = await waiting("folder");
    await request({ kind: "hand_over_now", taskId });
    await taken(taskId);
    await expect(request({ kind: "hand_over_now", taskId })).rejects.toMatchObject({ code: "HAND_OVER_NOT_WAITING" });
  });

  test("two edges at once take it once", async () => {
    const { s, taskId } = await waiting("folder");
    (rig.deliverable as Set<string>).add(s.id);
    rig.svc.deliveryEdges([s.id], []);
    rig.svc.deliveryEdges([""], []);
    rig.svc.drainOutbox();
    await taken(taskId);
    await settled();
    expect(callsOf(s, "handOver")).toBe(1);
    expect(sentTo(s.id)).toHaveLength(1);
  });

  test("a reply that opens after the claim puts it back to waiting, without a stop", async () => {
    let claimed = false;
    const { lead, s, taskId } = await planned("folder", { delivery: { busDeliverable: (id) => !claimed || id !== s.id } });
    // The claim is the write that sets it; the look after it is what must see the new reply.
    rig.svc.onChange(() => { if (step(taskId) === "restarting") claimed = true; });
    await start(lead, taskId);
    await until(() => claimed && step(taskId) === "waiting", "it to wait again");
    untouched(s);
    expect(taskOf(taskId).busy).toBeUndefined();
    claimed = false;
    rig.svc.deliveryEdges([s.id], []);
    await until(() => step(taskId) === "waiting" && claimed, "the next attempt");
  });

  test("a reply that opens while the folder is read puts it back to waiting too, and it is taken when that ends", async () => {
    const { lead, s, taskId } = await planned("copy");
    rig.deliverable = new Set([lead, s.id]);
    const ctx = ctxOf(rig.svc);
    const run = ctx.git;
    let read = false;
    const spy = spyOn(ctx, "git").mockImplementation((cwd, args) => {
      if (cwd === s.folder && step(taskId) === "restarting") {
        read = true;
        (rig.deliverable as Set<string>).delete(s.id);
      }
      return run(cwd, args);
    });
    await start(lead, taskId);
    await until(() => read && step(taskId) !== "restarting", "the attempt to end");
    await stillWaiting(s, taskId);
    expect(taskOf(taskId).busy).toBeUndefined();
    expect(taskOf(taskId).handOver!.failed).toBeUndefined();
    spy.mockRestore();
    endReply(s);
    await taken(taskId);
  });

  test("cancelling pauses the task and leaves the session alone; once the user resumes it, it can ask again", async () => {
    const { lead, s, taskId } = await waiting("folder");
    const before = rig.injected.length;
    await request({ kind: "cancel_hand_over", taskId });
    expect(taskOf(taskId)).toMatchObject({ state: "paused", handOver: { step: "planned" } });
    await until(() => sentTo(lead, rig.injected.slice(before)).some((t) => t.includes(s.name)), "the Lead to be told");
    expect(await rig.call(lead, "change_task", { taskId, op: "resume" })).toMatchObject(refusedWith("NOT_THE_LEAD"));
    expect(taskOf(taskId).state).toBe("paused");
    endReply(s);
    await settled();
    untouched(s);
    await request({ kind: "resume_task", taskId });
    await settled();
    expect(step(taskId)).toBe("planned");
    expect(await start(lead, taskId)).toMatchObject({ ok: true });
    await taken(taskId);
    await expect(request({ kind: "cancel_hand_over", taskId })).rejects.toMatchObject({ code: "HAND_OVER_NOT_WAITING" });
  });

  test("a cancelled one is not queued by the end of what its task was waiting for, and the Lead may resume it again after the user did", async () => {
    const { lead, taskId } = await planned("folder");
    const { taskId: other } = await draftTask(rig, lead);
    await request({ kind: "start_task", taskId: other });
    expect(await rig.call(lead, "change_task", { taskId, op: "pause", waitingOn: "the bug fix", waitingOnTaskId: other })).toMatchObject({ ok: true });
    await request({ kind: "cancel_hand_over", taskId });
    await mutate((d) => { Object.assign(d.tasks.find((t) => t.id === other)!, { state: "done", finishedAt: 1 }); });
    await assignSlots(ctxOf(rig.svc));
    expect(taskOf(taskId).state).toBe("paused");
    await request({ kind: "resume_task", taskId });
    await request({ kind: "pause_task", taskId });
    expect(await rig.call(lead, "change_task", { taskId, op: "resume" })).toMatchObject({ ok: true });
  });

  for (const [what, change, code] of [
    ["a paused task", (d, t) => { t.state = "paused"; }, "TASK_NOT_ACTIVE"],
    ["an Orchestrator that is not running", (d) => { d.lead!.status = "paused"; }, "LEAD_NOT_OPEN"],
    ["a session already being taken", (d, t) => { t.busy = { op: "start_worker", attemptId: "a", since: 1 }; }, "TASK_BUSY"],
  ] as [string, (d: LeadStoreState, t: LeadTask) => void, string][]) {
    test(`trying again is refused for ${what}`, async () => {
      const { s, taskId } = await planned("folder");
      await mutate((d) => {
        const t = d.tasks.find((x) => x.id === taskId)!;
        Object.assign(t.handOver!, { instruction: "Finish the login fix.", failed: { code: "HAND_OVER_FAILED", message: "It did not start." } });
        change(d, t);
      });
      const before = structuredClone(taskOf(taskId));
      await expect(request({ kind: "hand_over_now", taskId })).rejects.toMatchObject({ code });
      if (code === "TASK_BUSY") await expect(request({ kind: "cancel_hand_over", taskId })).rejects.toMatchObject({ code });
      await settled();
      expect(taskOf(taskId)).toEqual(before);
      untouched(s);
    });
  }

  test("a draft has nothing to cancel", async () => {
    rig = makeRig();
    const lead = await openLeadRow(rig);
    const s = userSession(rig, { place: "folder" });
    const taskId = idOf(await plan(lead, s, await attach(s)));
    await expect(request({ kind: "cancel_hand_over", taskId })).rejects.toMatchObject({ code: "HAND_OVER_NOT_WAITING" });
  });

  for (const [what, body] of [["pausing the task", { kind: "pause_task" }], ["stop all", { kind: "stop_all" }], ["closing the Orchestrator", { kind: "close" }]] as const) {
    test(`${what} ends the wait and keeps the instruction`, async () => {
      const { s, taskId } = await waiting("folder");
      await request(body.kind === "pause_task" ? { ...body, taskId } : body);
      await until(() => step(taskId) === "planned", "the wait to end");
      endReply(s);
      await settled();
      untouched(s);
      expect(taskOf(taskId)).toMatchObject({ state: "paused", handOver: { instruction: "Finish the login fix." } });
    });
  }

  test("a paused Orchestrator takes nothing, and takes it once resumed", async () => {
    const { lead, s, taskId } = await waiting("folder");
    await request({ kind: "pause_lead" });
    endReply(s);
    await stillWaiting(s, taskId);
    expect((await rig.call(lead, "get_state", { taskIds: [taskId] }) as any).result.tasks[0].handOver.waitingFor).toBe("lead_paused");
    await request({ kind: "resume_lead" });
    await taken(taskId);
  });

  test("a held task takes nothing until the hold ends", async () => {
    const { s, taskId } = await waiting("folder");
    await mutate((d) => { d.tasks.find((t) => t.id === taskId)!.hold = { kind: "lead_stopped", since: 1 } as never; });
    endReply(s);
    await stillWaiting(s, taskId);
    await mutate((d) => { delete d.tasks.find((t) => t.id === taskId)!.hold; });
    await taken(taskId);
  });

  for (const now of [false, true]) {
    test(`a session switching modes is not taken${now ? ", even when the user asked for it now" : ""}, and is afterwards`, async () => {
      const { s, taskId } = await waiting("folder");
      rig.handOver.flipping.add(s.id);
      if (now) await request({ kind: "hand_over_now", taskId });
      else endReply(s);
      await stillWaiting(s, taskId);
      rig.handOver.flipping.delete(s.id);
      rig.svc.drainOutbox();
      await taken(taskId);
    });
  }

  for (const gone of ["deleted", "archived"] as const) {
    test(`one ${gone} meanwhile fails the hand over`, async () => {
      const { lead, s, taskId } = await waiting("folder");
      if (gone === "deleted") rig.rows.delete(s.id);
      else Object.assign(rig.rows.get(s.id)!, { archived: true, running: false });
      rig.svc.drainOutbox();
      await until(() => taskOf(taskId).handOver!.failed !== undefined, "the failure");
      expect(taskOf(taskId)).toMatchObject({ state: "working", handOver: { step: "planned", failed: { code: "HAND_OVER_NO_SESSION" } } });
      expect(taskOf(taskId).busy).toBeUndefined();
      await until(() => sentTo(lead).some((t) => t.includes("HAND_OVER_NO_SESSION")), "the Lead to be told");
    });
  }
});

describe("the user stops it during the restart", () => {
  for (const point of ["stopping", "marked", "started"] as const) {
    test(`stop all while it is ${point}: the session is the user's, nothing failed, and it can be asked for again`, async () => {
      const { lead, s, taskId } = await planned("copy");
      const park = parkAt(point);
      await start(lead, taskId);
      await park.reached();
      const stopped = request({ kind: "stop_all" });
      await until(() => taskOf(taskId).state === "paused", "the task to be paused");
      park.go();
      await stopped;
      await until(() => taskOf(taskId).busy === undefined, "the attempt to end");
      givenUp(s);
      expect(taskOf(taskId).handOver).toMatchObject({ step: "planned", instruction: "Finish the login fix." });
      expect(taskOf(taskId).handOver!.failed).toBeUndefined();
      expect(sentTo(s.id)).toEqual([]);
      await request({ kind: "resume_lead" });
      await request({ kind: "resume_task", taskId });
      expect(await start(lead, taskId)).toMatchObject({ ok: true });
      await taken(taskId);
    });

    test(`closing the Orchestrator while it is ${point}: the session is the user's`, async () => {
      const { lead, s, taskId } = await planned("folder");
      const park = parkAt(point);
      await start(lead, taskId);
      await park.reached();
      const recorded = workerRows(s).length > 0;
      const closed = request({ kind: "close" });
      await until(() => rig.svc.state().lead?.status === "closed" || taskOf(taskId).state === "paused", "the close to begin");
      park.go();
      await closed;
      await until(() => taskOf(taskId).busy === undefined, "the attempt to end");
      givenUp(s);
      expect(step(taskId)).toBe(recorded ? "released" : "planned");
      expect(taskOf(taskId).handOver!.failed).toBeUndefined();
      expect(sentTo(s.id)).toEqual([]);
    });
  }
});

describe("a hand over that fails", () => {
  test("leaves the session with the user, and Try again takes it", async () => {
    const { lead, s, taskId } = await planned("copy");
    const park = parkAt("marked");
    await start(lead, taskId);
    await park.reached();
    park.go(new Error("spawn C:/secret/agent ENOENT"));
    await until(() => taskOf(taskId).handOver!.failed !== undefined, "the failure");
    givenUp(s);
    expect(taskOf(taskId)).toMatchObject({ state: "working", handOver: { step: "planned", failed: { code: "HAND_OVER_FAILED" } } });
    await settled();
    expect(callsOf(s, "handOver")).toBe(1);
    await request({ kind: "hand_over_now", taskId });
    await taken(taskId);
    expect(taskOf(taskId).handOver!.failed).toBeUndefined();
    expect(workerRows(s)).toHaveLength(1);
  });

  test("an error that is no refusal is not shown to the user", async () => {
    const { lead, taskId } = await planned("folder");
    ctxOf(rig.svc).deps.sessions.handOverToLead = async () => { throw new Error("spawn C:/secret/agent ENOENT"); };
    await start(lead, taskId);
    await until(() => taskOf(taskId).handOver!.failed !== undefined, "the failure");
    expect(taskOf(taskId).handOver!.failed!.code).toBe("HAND_OVER_FAILED");
    expect(taskOf(taskId).handOver!.failed!.message).not.toContain("secret");
    expect(rig.errors.map(String).join()).toContain("secret");
  });

  test("a first message the gate refuses gives it back; one held for approval is the user's to answer", async () => {
    const { lead, s, taskId } = await planned("folder");
    const { outbox } = ctxOf(rig.svc);
    const queue = outbox.queue.bind(outbox);
    outbox.queue = (l) => (l.sessionId === s.id ? { ok: false, code: "QUEUE_FULL" } : queue(l));
    await start(lead, taskId);
    await until(() => taskOf(taskId).handOver!.failed !== undefined, "the failure");
    givenUp(s);
    expect(taskOf(taskId).handOver).toMatchObject({ step: "planned", failed: { code: "QUEUE_FULL" } });
    outbox.queue = queue;

    await start(lead, taskId, "run mkfs.ext4 /dev/sda1 now");
    await taken(taskId);
    expect(rig.svc.state().approvals.filter((a) => a.state === "open" && a.workerId === s.id)).toHaveLength(1);
    expect(sentTo(s.id)).toEqual([]);
  });
});

describe("the bridge restarts", () => {
  const restart = async () => {
    rig.svc.dispose();
    stopEverything(rig);
    const again = restartedService(rig, {}, extras);
    await again.svc.start();
    return again;
  };

  test("a planned one stays planned", async () => {
    const { s, taskId } = await planned("folder");
    const again = await restart();
    expect(step(taskId, again.svc)).toBe("planned");
    expect(callsOf(s, "handOver")).toBe(0);
  });

  test("a waiting one is taken, for its reply is over", async () => {
    const { s, taskId } = await waiting("folder");
    const again = await restart();
    await taken(taskId, again.svc);
    await until(() => sentTo(s.id, again.injected).length > 0, "the first message");
    expect(sentTo(s.id, again.injected)[0]).toContain("Finish the login fix.");
  });

  test("one cut short in the middle is done again, with one first message", async () => {
    const { lead, s, taskId } = await planned("copy");
    const park = parkAt("started");
    await start(lead, taskId);
    await park.reached();
    const again = await restart();
    await taken(taskId, again.svc);
    await until(() => sentTo(s.id, again.injected).length > 0, "the first message");
    expect(sentTo(s.id, again.injected)).toHaveLength(1);
    expect(workerRows(s, again.svc)).toHaveLength(1);
    expect(rig.rows.get(s.id)).toMatchObject({ leadHandedOver: true, leadTaskId: taskId, running: true });
  });

  test("a running one keeps its session", async () => {
    const { lead, s, taskId } = await planned("folder");
    await start(lead, taskId);
    await taken(taskId);
    const again = await restart();
    expect(step(taskId, again.svc)).toBe("running");
    expect(again.started).toContain(s.id);
    expect(rig.rows.get(s.id)).toMatchObject({ leadHandedOver: true });
  });

  test("a shutdown in the middle is no failure: nothing is written, and the next start takes it", async () => {
    const { lead, taskId } = await planned("folder");
    const park = parkAt("started");
    await start(lead, taskId);
    await park.reached();
    const before = JSON.stringify(taskOf(taskId));
    rig.calls.length = 0;
    rig.svc.beginShutdown();
    park.go(new Error("the runtimes are gone"));
    await new Promise((r) => setTimeout(r, 50));
    expect(JSON.stringify(taskOf(taskId))).toBe(before);
    expect(rig.calls.filter((c) => c.startsWith("release:"))).toEqual([]);
    delete rig.handOver.at;
    const again = await restart();
    await taken(taskId, again.svc);
  });
});

describe("the same session again", () => {
  test("nothing it reported for the earlier task proves the new one, and it is one agent", async () => {
    const { lead, s, taskId } = await planned("folder");
    await start(lead, taskId);
    await taken(taskId);
    const report = "I committed the login fix as abc1234 and every test passes.";
    rig.svc.onWorkerTurnEnd(s.id, { at: Date.now(), reportTail: report, stopReason: "end_turn" } as never);
    await until(() => (ctxOf(rig.svc).reports.get(s.id)?.length ?? 0) > 0, "the report");
    // As a restart would: the user's session is given back while its old report is still in memory.
    const kept = ctxOf(rig.svc).fullReports.get(s.id)!;
    await request({ kind: "take_back", sessionId: s.id });
    const second = await planned(s);
    ctxOf(rig.svc).fullReports.set(s.id, kept);
    ctxOf(rig.svc).reports.set(s.id, [report]);
    await start(lead, second.taskId);
    await taken(second.taskId);
    const prove = () => rig.call(lead, "mark_goal_done", { goalId: taskOf(second.taskId).goals[0]!.id, summary: "Fixed", citation: report });
    expect(await prove()).toMatchObject(refusedWith("CITATION_NOT_FOUND"));
    rig.svc.onWorkerTurnEnd(s.id, { at: Date.now(), reportTail: report, stopReason: "end_turn" } as never);
    await until(() => (ctxOf(rig.svc).reports.get(s.id)?.length ?? 0) > 0, "the new report");
    expect(await prove()).toMatchObject({ ok: true });
    expect(workerRows(s).map((w) => [w.taskId, w.gone])).toEqual([[second.taskId, undefined]]);
  });

  const reading = (lead: string, s: UserSession) => rig.call(lead, "read_agent_history", { workerId: s.id });
  const withHistory = { transcript: async () => ({ liveTurn: null, frames: [historyFrame("hello")] }) as never };

  test("the Lead reads its history while a message offers it, and no other session of the user's", async () => {
    const { lead, s, taskId } = await planned("folder", withHistory);
    expect(await reading(lead, s)).toMatchObject({ ok: true });
    expect(await reading(lead, userSession(rig, { place: "folder" }))).toMatchObject(refusedWith("UNKNOWN_WORKER"));
    await start(lead, taskId);
    await taken(taskId);
    expect(await reading(lead, s)).toMatchObject({ ok: true });
  });

  for (const [what, end] of [
    ["taken back", (_t: string, s: UserSession) => request({ kind: "take_back", sessionId: s.id })],
    ["cancelled", (taskId: string) => request({ kind: "cancel_task", taskId, confirmed: true })],
    ["marked Done", async (taskId: string) => {
      await mutate((d) => { Object.assign(d.tasks.find((t) => t.id === taskId)!, { state: "done", finishedAt: 1 }); });
      await request({ kind: "close_task", taskId });
    }],
  ] as const) {
    test(`once ${what}, the old message neither plans nor reads it; a new one does`, async () => {
      const { lead, s, taskId, messageId } = await planned("folder", withHistory);
      await start(lead, taskId);
      await taken(taskId);
      await end(taskId, s);
      expect(await plan(lead, s, messageId)).toMatchObject(refusedWith("INVALID_ARGUMENT"));
      expect(await reading(lead, s)).toMatchObject(refusedWith("UNKNOWN_WORKER"));
      const fresh = await attach(s);
      expect(await reading(lead, s)).toMatchObject({ ok: true });
      expect(await plan(lead, s, fresh)).toMatchObject({ ok: true });
    });
  }

  test("a task that never had it lets go of it when cancelled, not when the hand over fails or is cancelled", async () => {
    const { lead, s, taskId, messageId } = await waiting("folder", withHistory);
    await request({ kind: "cancel_hand_over", taskId });
    expect(await reading(lead, s)).toMatchObject({ ok: true });
    await request({ kind: "resume_task", taskId });
    await start(lead, taskId);
    rig.handOver.stopTimesOut.add(s.id);
    endReply(s);
    await until(() => taskOf(taskId).handOver!.failed !== undefined, "the failure");
    expect(await reading(lead, s)).toMatchObject({ ok: true });
    await request({ kind: "cancel_task", taskId, confirmed: true });
    expect(await reading(lead, s)).toMatchObject(refusedWith("UNKNOWN_WORKER"));
    expect(await plan(lead, s, messageId)).toMatchObject(refusedWith("INVALID_ARGUMENT"));
  });

  test("a discarded draft lets go of it", async () => {
    rig = makeRig(withHistory);
    const lead = await openLeadRow(rig);
    const s = userSession(rig, { place: "folder" });
    const messageId = await attach(s);
    const taskId = idOf(await plan(lead, s, messageId));
    await request({ kind: "discard_draft", taskId });
    expect(await reading(lead, s)).toMatchObject(refusedWith("UNKNOWN_WORKER"));
    expect(await plan(lead, s, messageId)).toMatchObject(refusedWith("INVALID_ARGUMENT"));
  });

  for (const point of ["unmarked", "released"] as const) {
    test(`its history is the user's from the moment it is ${point}, before that is recorded`, async () => {
      const { lead, s, taskId } = await planned("folder", withHistory);
      await start(lead, taskId);
      await taken(taskId);
      const park = parkAt(point);
      const back = request({ kind: "take_back", sessionId: s.id });
      await park.reached();
      expect(await reading(lead, s)).toMatchObject(refusedWith("UNKNOWN_WORKER"));
      park.go();
      await back;
    });
  }

  test("a finished task that never took it is not reopened while another task has it", async () => {
    const { lead, s, taskId } = await planned("folder");
    await mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId)!;
      Object.assign(t, { state: "done", finishedAt: 1 });
      t.goals[0]!.state = "done";
    });
    const messageId = await attach(s);
    const second = idOf(await plan(lead, s, messageId));
    const reopen = () => request({ kind: "reopen_goal", goalId: taskOf(taskId).goals[0]!.id });
    await expect(reopen()).rejects.toMatchObject({ code: "HAND_OVER_TAKEN" });
    expect(taskOf(taskId)).toMatchObject({ state: "done", goals: [{ state: "done" }] });
    await request({ kind: "discard_draft", taskId: second });
    await reopen();
    expect(taskOf(taskId).state).not.toBe("done");
  });

  test("a task whose session was given back cannot ask for it again", async () => {
    const { lead, s, taskId } = await planned("folder");
    await start(lead, taskId);
    await taken(taskId);
    await request({ kind: "close" });
    await request({ kind: "open", tool: "claude-code", concurrency: 2 });
    rig.svc.mintToolSecret(rig.svc.state().lead!.sessionId, "run2");
    expect(step(taskId)).toBe("released");
    expect(await start(rig.svc.state().lead!.sessionId, taskId)).toMatchObject(refusedWith("INVALID_ARGUMENT"));
    await expect(request({ kind: "hand_over_now", taskId })).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    expect(rig.rows.get(s.id)!.leadHandedOver).toBeUndefined();
  });

  test("taking back a finished task's session leaves it done", async () => {
    const { lead, s, taskId } = await planned("copy");
    await start(lead, taskId);
    await taken(taskId);
    await mutate((d) => { Object.assign(d.tasks.find((t) => t.id === taskId)!, { state: "done", finishedAt: 1 }); });
    await request({ kind: "take_back", sessionId: s.id });
    expect(rig.rows.get(s.id)!.running).toBe(true);
    expect(taskOf(taskId)).toMatchObject({ state: "done", handOver: { step: "released", takenBack: true } });
  });
});

describe("a turn of a handed-over session", () => {
  for (const place of PLACES) {
    test(`${place}: the report names the branch it is on now, and its own files are not listed as the task's`, async () => {
      const { lead, s, taskId } = await planned(place);
      await start(lead, taskId);
      await taken(taskId);
      git(s.folder, "switch", "-q", "-c", `moved/${place}`);
      writeFileSync(join(s.folder, "more.txt"), "more\n");
      const head = git(s.folder, "rev-parse", "HEAD");
      rig.svc.onWorkerTurnEnd(s.id, { at: Date.now(), reportTail: "Moved.", stopReason: "end_turn" } as never);
      await until(() => sentTo(lead).some((t) => t.includes("Moved.")), "the report");
      const line = sentTo(lead).find((t) => t.includes("Moved."))!;
      for (const part of [`moved/${place}`, head.slice(0, 8), "uncommitted files: 2"]) expect(line).toContain(part);
      expect(workerRows(s)[0]).toMatchObject({ branch: `moved/${place}`, lastHeadSha: head });
      expect(taskOf(taskId).changes).toBeUndefined();
      const facts = ((await rig.call(lead, "get_state", { taskIds: [taskId] })) as any).result.tasks[0].workers[0];
      expect(facts).toMatchObject({ branch: `moved/${place}`, headSha: head, handedOver: true });
      expect(facts.dirtyFiles).toContain("more.txt");
      expect(facts).not.toHaveProperty("aheadOfBase");
    });
  }

  test("a branch name longer than the store keeps costs neither the hand over nor a report", async () => {
    const { lead, s, taskId } = await planned("folder");
    const names = ["first", "second"].map((w) => `${w}/${"a".repeat(120)}/${"b".repeat(120)}`) as [string, string];
    // Written as packed refs: on Windows git cannot create a loose ref whose path is this long.
    git(s.folder, "pack-refs", "--all");
    const packed = join(s.folder, ".git", "packed-refs");
    const kept = readFileSync(packed, "utf8").split("\n").filter((l) => l && !l.startsWith("#"));
    const head = git(s.folder, "rev-parse", "HEAD");
    writeFileSync(packed, `${[...kept, ...names.map((n) => `${head} refs/heads/${n}`)].join("\n")}\n`);
    const switchTo = (name: string) => git(s.folder, "symbolic-ref", "HEAD", `refs/heads/${name}`);
    switchTo(names[0]);
    await start(lead, taskId);
    await taken(taskId);
    expect(names[0]).toStartWith(workerRows(s)[0]!.branch!);
    switchTo(names[1]);
    rig.svc.onWorkerTurnEnd(s.id, { at: Date.now(), reportTail: "Moved.", stopReason: "end_turn" } as never);
    await until(() => sentTo(lead).some((t) => t.includes("Moved.")), "the report");
    expect(names[1]).toStartWith(workerRows(s)[0]!.branch!);
  });
});

for (const place of PLACES) {
  test(`${place}: turns that bring nothing new are told to the Lead, and ${place === "copy" ? "a commit" : "only a new report, never a commit someone else can have made,"} counts as progress`, async () => {
    const { lead, s, taskId } = await planned(place);
    await start(lead, taskId);
    await taken(taskId);
    let turns = 0;
    const turn = async (reportTail = "Still looking.") => {
      const seen = sentTo(lead).length;
      rig.svc.onWorkerTurnEnd(s.id, { at: Date.now(), reportTail, stopReason: "end_turn" } as never);
      turns++;
      await until(() => sentTo(lead).length > seen, `the report of turn ${turns}`);
      await settled();
    };
    const stalls = () => taskOf(taskId).history.filter((h) => h.kind === "stall").length;
    const commit = () => git(s.folder, "commit", "-q", "--allow-empty", "-m", "progress");
    const progress = async () => {
      if (place === "folder") return turn("Found the cause.");
      commit();
      return turn();
    };
    for (let i = 0; i < 3; i++) await turn();
    await progress();
    expect(stalls()).toBe(0);
    if (place === "folder") commit();
    for (let i = 0; i < 3; i++) await turn(place === "folder" ? "Found the cause." : undefined);
    expect(stalls()).toBe(1);
  });
}

test("working on another agent's task is no hand over", async () => {
  rig = makeRig();
  const { workerId } = await working(rig);
  await expect(request({ kind: "say", text: ASK, handOverSessionId: workerId })).rejects.toMatchObject({ code: "HAND_OVER_TAKEN" });
});
