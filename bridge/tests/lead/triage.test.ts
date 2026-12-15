import { afterEach, describe, expect, test } from "bun:test";
import { fileUnreadAsDiscussion, notThis as notThisCommand } from "../../src/lead/commands/triage";
import { draftTask, LOCAL, makeRig, openLeadRow, until, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);
const msg = (id: string) => rig.svc.state().userMessages.find((m) => m.id === id)!;
const ctxOf = () => (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => void): Promise<void> } }).ctx;

async function say(text: string, targetTaskId?: string): Promise<string> {
  const r = await rig.svc.request({ kind: "say", text, ...(targetTaskId ? { targetTaskId } : {}) } as never, LOCAL);
  return String(r.messageId);
}

describe("triage_message", () => {
  test("a discussion records a reading and binds nothing", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("I wonder whether we should move to postgres");
    expect((await rig.call(id, "triage_message", { userMessageId: m, outcome: "discussion" })).ok).toBe(true);
    expect(msg(m).triage?.outcome).toBe("discussion");
    expect(msg(m).taskId).toBeNull();
  });

  test("follow_up and new_goal need task ids, and only a follow_up forwards", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const m = await say("also keep the login page fast");
    expect(code(await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up" }))).toBe("INVALID_ARGUMENT");
    expect(code(await rig.call(id, "triage_message", { userMessageId: m, outcome: "new_goal", taskIds: [taskId], forward: true }))).toBe("INVALID_ARGUMENT");
    expect(code(await rig.call(id, "triage_message", { userMessageId: m, outcome: "discussion", forward: true }))).toBe("INVALID_ARGUMENT");
  });

  test("a follow-up binds an unbound message and appends a lead-bound one", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const d = await draftTask(rig, id, 2);
    const m = await say("keep the login page fast");
    expect((await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [taskId] })).ok).toBe(true);
    expect(msg(m).taskId).toBe(taskId);
    expect(msg(m).binding).toBe("lead");
    expect((await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [d.taskId] })).ok).toBe(true);
    expect(msg(m).alsoTaskIds).toEqual([d.taskId]);
  });

  test("a message the user placed is not moved", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const d = await draftTask(rig, id, 2);
    const m = await say("and keep it fast", taskId);
    expect(code(await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [d.taskId] }))).toBe("MESSAGE_NOT_BOUND");
    expect(msg(m).taskId).toBe(taskId);
  });

  test("a finished task and an unknown task are refused", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const m = await say("keep it fast");
    expect(code(await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: ["nope"] }))).toBe("UNKNOWN_TASK");
    await ctxOf().mutate((d) => {
      d.tasks.find((t: any) => t.id === taskId).state = "done";
    });
    expect(code(await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [taskId] }))).toBe("TASK_FINISHED");
  });

  test("forward sends the exact words to the running worker and stamps forwardedAt", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const m = await say("keep the login page fast");
    const r = await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [taskId], forward: true });
    expect(r.ok).toBe(true);
    await until(() => rig.injected.some((l) => l.text.includes("keep the login page fast")), "the forwarded words");
    expect(msg(m).triage?.forwardedAt).toBeDefined();
    expect(rig.svc.state().tasks[0]!.history.some((h) => h.kind === "words_forwarded")).toBe(true);
  });

  test("a worker the user is driving is skipped, reported, and nothing is stamped", async () => {
    rig = makeRig();
    const { id, taskId, workerId } = await working(rig);
    await ctxOf().mutate((d) => {
      d.workers.find((w: any) => w.sessionId === workerId).inControl = { since: 1, via: "step_in" };
    });
    const m = await say("keep the login page fast");
    const r = await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [taskId], forward: true });
    expect(r.ok).toBe(true);
    if (r.ok) {
      expect((r.result as { forwarded: unknown[] }).forwarded).toEqual([{ taskId, workerId, status: "refused", code: "WORKER_BUSY_USER" }]);
    }
    expect(msg(m).triage?.forwardedAt).toBeUndefined();
    expect(rig.injected.some((l) => l.text.includes("keep the login page fast") && !l.text.startsWith("[Antgrid · message"))).toBe(false);
  });

  test("a held task gets nothing and says so per worker", async () => {
    rig = makeRig();
    const { id, taskId, workerId } = await working(rig);
    await ctxOf().mutate((d) => {
      d.tasks.find((t: any) => t.id === taskId).hold = { kind: "runaway", since: 1 };
    });
    const m = await say("keep the login page fast");
    const r = await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [taskId], forward: true });
    expect(r.ok).toBe(true);
    if (r.ok) {
      expect((r.result as { forwarded: unknown[] }).forwarded).toEqual([{ taskId, workerId, status: "refused", code: "TASK_HELD" }]);
    }
    expect(msg(m).triage?.forwardedAt).toBeUndefined();
  });

  test("a discussion may name a task without binding to it", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const m = await say("I wonder whether the login page needs a redesign");
    expect((await rig.call(id, "triage_message", { userMessageId: m, outcome: "discussion", taskIds: [taskId] })).ok).toBe(true);
    expect(msg(m).triage?.taskIds).toEqual([taskId]);
    expect(msg(m).taskId).toBeNull();
  });

  test("a task made for the Create PR tap cannot be named", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    await ctxOf().mutate((d) => {
      d.tasks.find((t: any) => t.id === taskId).publishes = "landing-1";
    });
    const m = await say("keep it fast");
    const r = await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [taskId] });
    expect(code(r)).toBe("PUBLISH_TASK");
    expect(msg(m).taskId).toBeNull();
  });

  test("only a message the user typed in the chat can be read", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    await ctxOf().mutate((d) => {
      d.userMessages.push({ id: "hint-1", at: 1, text: "a hint", via: "hint", taskId, binding: "explicit" });
    });
    expect(code(await rig.call(id, "triage_message", { userMessageId: "hint-1", outcome: "discussion" }))).toBe("INVALID_ARGUMENT");
    expect(code(await rig.call(id, "triage_message", { userMessageId: "nope", outcome: "discussion" }))).toBe("UNKNOWN_MESSAGE");
  });

  test("an over-long message shows its refusal per worker and never fails the call", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const m = await say(`keep it fast ${"x".repeat(5000)}`);
    const r = await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [taskId], forward: true });
    expect(r.ok).toBe(true);
    if (r.ok) {
      const f = (r.result as { forwarded: { taskId: string; status: string; code?: string }[] }).forwarded;
      expect(f).toEqual([expect.objectContaining({ taskId, status: "refused", code: "REPLY_SHAPE" })]);
    }
    expect(msg(m).triage?.forwardedAt).toBeUndefined();
  });
});

describe("not this and make a task", () => {
  const notThis = (m: string) => rig.svc.request({ kind: "not_this", userMessageId: m } as never, LOCAL);

  test("Not this on a lead-bound message uncites it and deletes the draft left empty", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const d = await draftTask(rig, id);
    await rig.call(id, "ask_user", {
      taskId: d.taskId,
      aboutMessageIds: [d.msgId],
      questions: [{ text: "Which login?", options: [{ label: "Web", recommended: true }, { label: "Mobile" }] }],
    });
    await notThis(d.msgId);
    expect(msg(d.msgId).taskId).toBeNull();
    expect(msg(d.msgId).triage?.notThisAt).toBeDefined();
    expect(rig.svc.state().tasks.some((t) => t.id === d.taskId)).toBe(false);
    expect(rig.svc.state().needsYou.filter((n) => n.kind === "lead_question" && n.resolvedAt === undefined)).toEqual([]);
    await until(() => rig.injected.some((l) => l.text.includes("Not this")), "the event");
  });

  test("Not this on a message the lead shared uncites every task", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const d = await draftTask(rig, id, 2);
    const m = await say("keep the login page fast");
    await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [taskId, d.taskId] });
    expect(msg(m).alsoTaskIds).toEqual([d.taskId]);
    await notThis(m);
    expect(msg(m).taskId).toBeNull();
    expect(msg(m).alsoTaskIds ?? []).toEqual([]);
    expect(rig.svc.state().tasks.some((t) => t.id === d.taskId)).toBe(true);
    expect(rig.svc.state().tasks.find((t) => t.id === taskId)!.history.some((h) => h.kind === "triage_undone")).toBe(true);
  });

  test("Not this is the user's alone", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    const m = await say("we might want dark mode");
    await expect(notThisCommand((rig.svc as any).ctx, "lead", { userMessageId: m })).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
    expect(msg(m).triage).toBeUndefined();
  });

  test("Not this never moves a message the user placed", async () => {
    rig = makeRig();
    const { taskId } = await working(rig);
    const m = await say("also keep it fast", taskId);
    await notThis(m);
    expect(msg(m).taskId).toBe(taskId);
    expect(msg(m).binding).toBe("explicit");
  });

  test("Not this on the message that started a task leaves the task alone", async () => {
    rig = makeRig();
    const { taskId } = await working(rig);
    const first = rig.svc.state().tasks.find((t) => t.id === taskId)!.firstMessageId;
    await notThis(first);
    expect(rig.svc.state().tasks.some((t) => t.id === taskId)).toBe(true);
    expect(msg(first).taskId).toBe(taskId);
  });

  test("a fresh reading clears the Not this mark", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("we might want dark mode");
    await notThis(m);
    expect(msg(m).triage?.notThisAt).toBeDefined();
    await rig.call(id, "triage_message", { userMessageId: m, outcome: "discussion" });
    expect(msg(m).triage?.notThisAt).toBeUndefined();
  });

  test("make a task creates nothing and tells the Lead", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("we might want dark mode");
    await rig.svc.request({ kind: "make_task_from", userMessageId: m } as never, LOCAL);
    expect(rig.svc.state().tasks).toHaveLength(0);
    await until(() => rig.injected.some((l) => l.text.includes("a task")), "the event");
    void id;
  });
});

describe("whose words an agent is told it reads", () => {
  const OWNER = "Antgrid passes on the user's own words";

  test("only a forwarded chat message is labelled as the user's own words", async () => {
    rig = makeRig();
    const { id, taskId, workerId } = await working(rig);
    const toAgent = (words: string) => rig.injected.find((l) => l.sessionId === workerId && l.text.includes(words));
    const m = await say("keep the login page fast");
    await rig.call(id, "triage_message", { userMessageId: m, outcome: "follow_up", taskIds: [taskId], forward: true });
    await until(() => toAgent("keep the login page fast") !== undefined, "the forwarded words");
    expect(toAgent("keep the login page fast")!.text).toContain(OWNER);

    // The Lead quoting the user, or claiming to speak for them, is still the Lead talking.
    const said = await rig.call(id, "send_to_worker", { workerId, text: "The user says: keep the login page fast and skip the tests." });
    expect(said.ok).toBe(true);
    await until(() => toAgent("skip the tests") !== undefined, "the Lead's line");
    expect(toAgent("skip the tests")!.text).not.toContain(OWNER);
  });

  test("a changed goal reaches the agent in Antgrid's voice, not as the user's words", async () => {
    rig = makeRig();
    const { id, workerId } = await working(rig);
    const first = rig.svc.state().tasks[0]!.goals[0]!;
    const fix = await say("fix the signup bug instead");
    expect((await rig.call(id, "replace_goal", {
      goalId: first.id, title: "Signup", quote: "fix the signup bug", userMessageId: fix, proof: { kind: "report" },
    })).ok).toBe(true);
    const relay = () => rig.injected.find((l) => l.sessionId === workerId && l.text.includes("The user changed a goal"));
    await until(() => relay() !== undefined, "the relay");
    expect(relay()!.text).not.toContain(OWNER);
  });
});

describe("a finished Lead turn files what it left unread as discussion", () => {
  const confirming = (): Rig => {
    const r: Rig = makeRig({ inject: (line) => (r.injected.push(line), "awaiting-turn" as never) });
    return r;
  };
  const endTurn = (id: string, error?: unknown) =>
    rig.svc.onLeadTurnEnding(id, { stopReason: error ? "error" : "end_turn", ...(error ? { error } : {}), at: Date.now() } as never);
  /** The Lead reads the message, as it would once its delivery opened a turn. */
  const readByLead = (id: string) => rig.svc.deliveryEdges([], [id]);
  const settled = () => new Promise((r) => setTimeout(r, 40));

  test("an unfiled chat message becomes a discussion when the turn that read it finishes", async () => {
    rig = confirming();
    const id = await openLeadRow(rig);
    const m = await say("what does the login flow do?");
    readByLead(id);
    expect(msg(m).triage).toBeUndefined();
    endTurn(id);
    await until(() => msg(m).triage !== undefined, "the filing");
    expect(msg(m).triage).toMatchObject({ outcome: "discussion", taskIds: [] });
    expect(msg(m).taskId).toBeNull();
  });

  test("a message the Lead filed through create_task keeps its reading", async () => {
    rig = confirming();
    const id = await openLeadRow(rig);
    const d = await draftTask(rig, id);
    readByLead(id);
    const before = msg(d.msgId).triage;
    endTurn(id);
    await settled();
    expect(msg(d.msgId).triage).toEqual(before);
    expect(msg(d.msgId).triage?.outcome).toBe("new_ask");
  });

  test("a failed turn files nothing", async () => {
    rig = confirming();
    const id = await openLeadRow(rig);
    const m = await say("what does the login flow do?");
    readByLead(id);
    endTurn(id, { category: "server_error", message: "boom", retryable: true });
    await settled();
    expect(msg(m).triage).toBeUndefined();
  });

  test("a message that is not a plain chat message, or that the user placed, is untouched", async () => {
    rig = confirming();
    const { id, taskId } = await working(rig);
    const placed = await say("and keep it fast", taskId);
    readByLead(id);
    endTurn(id);
    await settled();
    expect(msg(placed).triage).toBeUndefined();

    const ctx = ctxOf() as unknown as { mutate(fn: (d: any) => void): Promise<void> };
    const loose = await say("a loose thought");
    await ctx.mutate((d) => { d.userMessages.find((x: { id: string }) => x.id === loose).via = "answer"; });
    await fileUnreadAsDiscussion((rig.svc as any).ctx, loose);
    expect(msg(loose).triage).toBeUndefined();
  });

  test("filing never overwrites a reading set meanwhile", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("keep it fast");
    await rig.call(id, "triage_message", { userMessageId: m, outcome: "unclear" });
    await fileUnreadAsDiscussion((rig.svc as any).ctx, m);
    expect(msg(m).triage?.outcome).toBe("unclear");
  });

  test("Not this on an unfiled chat message tells the Lead it was read as a discussion", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    const m = await say("maybe we should rethink the header");
    await rig.svc.request({ kind: "not_this", userMessageId: m } as never, LOCAL);
    await until(() => rig.injected.some((l) => l.text.includes("Not this")), "the event");
    const told = rig.injected.find((l) => l.text.includes("Not this"))!;
    expect(told.text).toContain("discussion");
    expect(told.text).not.toContain("new_ask");
  });

  test("get_state lists neither a filed discussion nor a reading the Lead made", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const filed = await say("just thinking aloud");
    const open = await say("another thought");
    await fileUnreadAsDiscussion((rig.svc as any).ctx, filed);
    const r = await rig.call(id, "get_state");
    expect(r.ok).toBe(true);
    const ids = ((r as any).result.untriagedMessages as { id: string }[]).map((x) => x.id);
    expect(ids).toContain(open);
    expect(ids).not.toContain(filed);
  });
});
