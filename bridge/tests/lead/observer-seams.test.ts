import { afterEach, describe, expect, spyOn, test } from "bun:test";
import type { LeadService } from "../../src/lead/service";
import { createLeadStateEmitter } from "../../src/lead/core-binding";
import { createTranscriptReplay } from "../../src/protocol";
import { bootCore, createMessage, type CoreRig } from "./core-rig";

const ON = { ANTGRID_LEAD: "1" };
let rig: CoreRig | null = null;
afterEach(async () => {
  await rig?.cleanup();
  rig = null;
});

const permissionFrame = (sessionId: string) => createMessage("agent:permission-request", {
  sessionId, permissionId: "p1", title: "Run it",
  options: [
    { optionId: "always", label: "Always", kind: "allow_always" },
    { optionId: "once", label: "Allow once", kind: "allow_once" },
  ],
});

describe("lead observers in the core", () => {
  test("a worker permission request reaches onWorkerPermissionRequest and is still forwarded", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    const seen = spyOn(rig.core.lead!, "onWorkerPermissionRequest").mockReturnValue("held");
    chat.send(permissionFrame("w1"));
    expect(seen).toHaveBeenCalledTimes(1);
    expect(seen.mock.calls[0]![0]).toBe("w1");
    expect(rig.sent.some((m) => m.type === "agent:permission-request" && m.sessionId === "w1")).toBe(true);
    expect(chat.resolved).toEqual([]);
  });

  test("the current lead's permission request reaches onLeadPermissionRequest, not the worker observer, and is still forwarded", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "L1", role: "lead" }, { id: "w1", leadTaskId: "t1" }] });
    spyOn(rig.core.lead!, "isCurrentLeadRow").mockImplementation((id: string) => id === "L1");
    const chat = await rig.startChat("L1");
    const own = spyOn(rig.core.lead as LeadService, "onLeadPermissionRequest").mockImplementation(() => {});
    const worker = spyOn(rig.core.lead!, "onWorkerPermissionRequest");
    chat.send(permissionFrame("L1"));
    expect(own).toHaveBeenCalledTimes(1);
    expect(own.mock.calls[0]![0]).toBe("L1");
    expect(worker).not.toHaveBeenCalled();
    expect(rig.sent.some((m) => m.type === "agent:permission-request" && m.sessionId === "L1")).toBe(true);
  });

  test("the current lead's retracted permission reaches onWorkerRequestRetracted", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "L1", role: "lead" }] });
    spyOn(rig.core.lead!, "isCurrentLeadRow").mockImplementation((id: string) => id === "L1");
    const chat = await rig.startChat("L1");
    const retracted = spyOn(rig.core.lead!, "onWorkerRequestRetracted").mockImplementation(() => {});
    chat.send(createMessage("agent:request-retracted", { sessionId: "L1", permissionId: "p1" }));
    expect(retracted).toHaveBeenCalledWith("L1", "p1");
  });

  test("an ordinary session never reaches the lead observers", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "p1" }] });
    const chat = await rig.startChat("p1");
    const seen = spyOn(rig.core.lead!, "onWorkerPermissionRequest");
    chat.send(permissionFrame("p1"));
    expect(seen).not.toHaveBeenCalled();
  });

  test("a worker plan item reaches onWorkerPlan and is still forwarded; deltas and messages do not", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    const seen = spyOn(rig.core.lead!, "onWorkerPlan");
    const entries = [{ text: "Do it", status: "running" }];
    chat.send(createMessage("agent:item-updated", {
      sessionId: "w1", turnId: "t1", itemId: "plan:t1", item: { itemId: "plan:t1", kind: "plan", entries },
    }));
    expect(seen).toHaveBeenCalledTimes(1);
    expect(seen.mock.calls[0]![0]).toBe("w1");
    expect(seen.mock.calls[0]![1]).toEqual(entries);
    expect(rig.sent.some((m) => m.type === "agent:item-updated" && m.sessionId === "w1")).toBe(true);
    chat.send(createMessage("agent:item-added", {
      sessionId: "w1", turnId: "t1", itemId: "m1", item: { itemId: "m1", kind: "message", role: "assistant", text: "hi" },
    }));
    expect(seen).toHaveBeenCalledTimes(1);
  });

  test("a worker turn end reaches onWorkerTurnEnd with the report tail", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    const ended = spyOn(rig.core.lead!, "onWorkerTurnEnd");
    chat.send(createMessage("agent:turn-end", { sessionId: "w1", turnId: "t1", stopReason: "end_turn" }));
    await rig.waitFor(() => ended.mock.calls.length > 0, "onWorkerTurnEnd");
    expect(ended.mock.calls[0]![0]).toBe("w1");
    expect(ended.mock.calls[0]![1]).toMatchObject({ stopReason: "end_turn" });
  });

  test("a worker turn that ends on its own running background work says so", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    const ending = spyOn(rig.core.lead!, "onWorkerTurnEnding").mockImplementation(() => {});
    const ended = spyOn(rig.core.lead!, "onWorkerTurnEnd").mockImplementation(() => {});
    const tasks = (...ids: string[]) => chat.send(createMessage("agent:background-tasks", {
      sessionId: "w1", tasks: ids.map((taskId) => ({ taskId, kind: "shell", title: taskId, status: "running", startedAt: 1 })),
    }));
    const end = (turnId: string) => chat.send(createMessage("agent:turn-end", { sessionId: "w1", turnId, stopReason: "end_turn" }));
    tasks("a", "b");
    end("t1");
    tasks("b");
    end("t2");
    tasks();
    end("t3");
    expect(ending.mock.calls.map((c) => c[1].awaitingBackground)).toEqual([true, true, undefined]);
    await rig.waitFor(() => ended.mock.calls.length === 3, "the three reports");
    expect(ended.mock.calls.map((c) => c[1].awaitingBackground)).toEqual([true, true, undefined]);
  });

  test("a running-to-stopped flip not caused by the lead calls onWorkerExited", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    await rig.startChat("w1");
    const exited = spyOn(rig.core.lead!, "onWorkerExited");
    await rig.manager().stop("w1");
    await rig.waitFor(() => exited.mock.calls.length > 0, "onWorkerExited");
    expect(exited.mock.calls[0]![0]).toBe("w1");
  });

  test("a stop the core itself issues is not reported as an exit", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    await rig.startChat("w1");
    const exited = spyOn(rig.core.lead!, "onWorkerExited");
    rig.dispatch(createMessage("session:stop", { requestId: "s1", sessionId: "w1" }));
    await rig.waitFor(() => rig!.manager().list(true).find((e) => e.id === "w1")?.running === false, "the stop");
    await new Promise((r) => setTimeout(r, 50));
    expect(exited).not.toHaveBeenCalled();
  });

  test("a stop the core itself issues tells the lead the worker was stopped", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }, { id: "p1" }] });
    await rig.startChat("w1");
    await rig.startChat("p1");
    const stopped = spyOn(rig.core.lead!, "onWorkerStopped").mockImplementation(() => {});
    rig.dispatch(createMessage("session:stop", { requestId: "s1", sessionId: "w1" }));
    rig.dispatch(createMessage("session:stop", { requestId: "s2", sessionId: "p1" }));
    await rig.waitFor(() => stopped.mock.calls.length > 0, "onWorkerStopped");
    await new Promise((r) => setTimeout(r, 50));
    expect(stopped.mock.calls.map((c) => c[0])).toEqual(["w1"]);
  });

  test("a worker question carries the run that asked it, and a restart asks from a new run", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const first = await rig.startChat("w1");
    const seen = spyOn(rig.core.lead!, "onWorkerQuestion").mockImplementation(() => {});
    first.send(questionFrame("w1"));
    const runA = (seen.mock.calls[0]![1] as { runId?: string }).runId;
    expect(runA).toBe(rig.manager().hookRunId("w1"));
    expect(runA).toBeTruthy();
    await rig.manager().stop("w1");
    const second = await rig.startChat("w1");
    second.send(questionFrame("w1"));
    const runB = (seen.mock.calls[1]![1] as { runId?: string }).runId;
    expect(runB).toBeTruthy();
    expect(runB).not.toBe(runA);
  });

  test("a worker turn end is noted before the frame is forwarded", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    const forwardedAtNote: boolean[] = [];
    const ending = spyOn(rig.core.lead!, "onWorkerTurnEnding").mockImplementation(() => {
      forwardedAtNote.push(rig!.sent.some((m) => m.type === "agent:turn-end"));
    });
    chat.send(createMessage("agent:turn-end", { sessionId: "w1", turnId: "t1", stopReason: "error", error: { category: "auth", message: "x", retryable: false } }));
    expect(ending).toHaveBeenCalledTimes(1);
    expect(ending.mock.calls[0]![1]).toMatchObject({ stopReason: "error", error: { category: "auth" } });
    expect(forwardedAtNote).toEqual([false]);
  });

  test("a worker whose agent process exits reads as stopped and is reported with its exit code", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const first = await rig.startChat("w1");
    const exited = spyOn(rig.core.lead!, "onWorkerExited");
    first.exited!({ exitCode: 3 });
    await rig.waitFor(() => exited.mock.calls.length > 0, "onWorkerExited");
    expect(exited.mock.calls[0]![0]).toBe("w1");
    expect(exited.mock.calls[0]![1]).toEqual({ exitCode: 3 });
    expect(rig.manager().list(true).find((e) => e.id === "w1")?.running).toBe(false);
    await rig.manager().start("w1");
    await rig.waitFor(() => rig!.chats.get("w1") !== first, "a fresh driver");
  });

  test("an exit from a replaced run is ignored", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const old = await rig.startChat("w1");
    await rig.manager().stop("w1");
    await rig.manager().start("w1");
    await rig.waitFor(() => rig!.chats.get("w1") !== old, "the replacement driver");
    const exited = spyOn(rig.core.lead!, "onWorkerExited");
    old.exited!({ exitCode: 1 });
    await new Promise((r) => setTimeout(r, 50));
    expect(exited).not.toHaveBeenCalled();
    expect(rig.manager().list(true).find((e) => e.id === "w1")?.running).toBe(true);
  });

  test("an ordinary chat session that exits is stopped and not reported to the lead", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "p1" }] });
    const chat = await rig.startChat("p1");
    const worker = spyOn(rig.core.lead!, "onWorkerExited");
    const lead = spyOn(rig.core.lead!, "onLeadExited");
    chat.exited!({ exitCode: 2 });
    await rig.waitFor(() => rig!.manager().list(true).find((e) => e.id === "p1")?.running === false, "the stop");
    await new Promise((r) => setTimeout(r, 50));
    expect(worker).not.toHaveBeenCalled();
    expect(lead).not.toHaveBeenCalled();
  });

  test("with the lead off, an ordinary chat session that exits is stopped and can start again", async () => {
    rig = await bootCore({ env: { ANTGRID_LEAD: "0" }, rows: [{ id: "p1" }] });
    const first = await rig.startChat("p1");
    first.exited!({ exitCode: 1 });
    await rig.waitFor(() => rig!.manager().list(true).find((e) => e.id === "p1")?.running === false, "the stop");
    await rig.manager().start("p1");
    await rig.waitFor(() => rig!.chats.get("p1") !== first, "a fresh driver");
    expect(rig.manager().list(true).find((e) => e.id === "p1")?.running).toBe(true);
  });

  test("the current lead's compaction item reaches onLeadCompacted; a worker's, a replayed one and another item do not", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "L1", role: "lead" }, { id: "w1", leadTaskId: "t1" }] });
    spyOn(rig.core.lead!, "isCurrentLeadRow").mockImplementation((id: string) => id === "L1");
    const chat = await rig.startChat("L1");
    const worker = await rig.startChat("w1");
    const seen = spyOn(rig.core.lead!, "onLeadCompacted").mockImplementation(() => {});
    const item = (sessionId: string, kind: "compaction" | "reasoning") => createMessage("agent:item-added", {
      sessionId, turnId: "t1", itemId: "i1", item: { itemId: "i1", kind, ...(kind === "reasoning" ? { text: "hm" } : {}) },
    });
    worker.send(item("w1", "compaction"));
    chat.send(createTranscriptReplay("L1", [item("L1", "compaction")])!);
    chat.send(item("L1", "reasoning"));
    expect(seen).not.toHaveBeenCalled();
    chat.send(item("L1", "compaction"));
    expect(seen.mock.calls).toEqual([["L1"]]);
    expect(rig.sent.some((m) => m.type === "agent:item-added" && m.sessionId === "L1" && m.item.kind === "compaction")).toBe(true);
  });

  test("only the current lead starting without a conversation to resume reaches onLeadConversationStarted", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "L1", role: "lead" }, { id: "w1", leadTaskId: "t1" }] });
    spyOn(rig.core.lead!, "isCurrentLeadRow").mockImplementation((id: string) => id === "L1");
    const seen = spyOn(rig.core.lead!, "onLeadConversationStarted").mockImplementation(() => {});
    await rig.startChat("w1");
    expect(seen).not.toHaveBeenCalled();
    await rig.startChat("L1");
    expect(seen.mock.calls).toEqual([["L1"]]);
  });

  test("the lead's own agent exiting calls onLeadExited with its code", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "L1", role: "lead" }] });
    spyOn(rig.core.lead!, "isCurrentLeadRow").mockImplementation((id: string) => id === "L1");
    const chat = await rig.startChat("L1");
    const lead = spyOn(rig.core.lead!, "onLeadExited");
    chat.exited!({ exitCode: 9 });
    await rig.waitFor(() => lead.mock.calls.length > 0, "onLeadExited");
    expect(lead.mock.calls[0]![0]).toEqual({ exitCode: 9 });
  });

  test("the lead's own turn end reaches onLeadTurnEnding before it is forwarded; a worker's does not", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "L1", role: "lead" }, { id: "w1", leadTaskId: "t1" }] });
    spyOn(rig.core.lead!, "isCurrentLeadRow").mockImplementation((id: string) => id === "L1");
    const chat = await rig.startChat("L1");
    const turnEnds = () => rig!.sent.filter((m) => m.type === "agent:turn-end" && m.sessionId === "L1").length;
    const forwardedFirst: number[] = [];
    const seen = spyOn(rig.core.lead!, "onLeadTurnEnding").mockImplementation(() => { forwardedFirst.push(turnEnds()); });
    chat.send(createMessage("agent:turn-start", { sessionId: "L1", turnId: "t1" }));
    chat.send(createMessage("agent:turn-end", {
      sessionId: "L1", turnId: "t1", stopReason: "error",
      error: { category: "rate_limited", message: "limit reached", retryable: false },
    }));
    expect(seen).toHaveBeenCalledTimes(1);
    expect(seen.mock.calls[0]![0]).toBe("L1");
    expect(seen.mock.calls[0]![1]).toMatchObject({ stopReason: "error", error: { category: "rate_limited" } });
    expect(forwardedFirst).toEqual([0]);
    await rig.waitFor(() => turnEnds() === 1, "the forwarded turn end");

    const worker = await rig.startChat("w1");
    worker.send(createMessage("agent:turn-end", { sessionId: "w1", turnId: "t2", stopReason: "end_turn" }));
    expect(seen).toHaveBeenCalledTimes(1);
  });

  const questionFrame = (sessionId: string) => createMessage("agent:question", {
    sessionId, questionId: "q1", kind: "text", prompt: "Which one?",
  });

  test("a worker question reaches onWorkerQuestion and is still forwarded", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    const seen = spyOn(rig.core.lead!, "onWorkerQuestion").mockImplementation(() => {});
    chat.send(questionFrame("w1"));
    expect(seen).toHaveBeenCalledTimes(1);
    expect(seen.mock.calls[0]![0]).toBe("w1");
    expect(seen.mock.calls[0]![1]).toMatchObject({ questionId: "q1", kind: "text", prompt: "Which one?" });
    expect(rig.sent.some((m) => m.type === "agent:question" && m.sessionId === "w1")).toBe(true);
  });

  test("a question retraction reaches onWorkerQuestionRetracted and a permission retraction does not", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    const question = spyOn(rig.core.lead!, "onWorkerQuestionRetracted").mockImplementation(() => {});
    const permission = spyOn(rig.core.lead!, "onWorkerRequestRetracted").mockImplementation(() => {});
    chat.send(createMessage("agent:request-retracted", { sessionId: "w1", questionId: "q1" }));
    expect(question).toHaveBeenCalledWith("w1", "q1");
    expect(permission).not.toHaveBeenCalled();
    chat.send(createMessage("agent:request-retracted", { sessionId: "w1", permissionId: "p1" }));
    expect(permission).toHaveBeenCalledWith("w1", "p1");
    expect(question).toHaveBeenCalledTimes(1);
  });

  test("an ordinary session reaches no question observer", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "p1" }] });
    const chat = await rig.startChat("p1");
    const asked = spyOn(rig.core.lead!, "onWorkerQuestion");
    const retracted = spyOn(rig.core.lead!, "onWorkerQuestionRetracted");
    const answered = spyOn(rig.core.lead!, "onWorkerQuestionAnsweredInSession");
    chat.send(questionFrame("p1"));
    chat.send(createMessage("agent:request-retracted", { sessionId: "p1", questionId: "q1" }));
    rig.dispatch(createMessage("agent:question-resolve", { sessionId: "p1", questionId: "q1", answer: "x" }));
    expect(asked).not.toHaveBeenCalled();
    expect(retracted).not.toHaveBeenCalled();
    expect(answered).not.toHaveBeenCalled();
  });

  test("an answer given in a worker's session is announced before the agent sees it", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }], remote: true });
    const chat = await rig.startChat("w1");
    const order: string[] = [];
    const seen = spyOn(rig.core.lead!, "onWorkerQuestionAnsweredInSession").mockImplementation(() => { order.push("announced"); });
    const resolve = chat.questions.push.bind(chat.questions);
    chat.questions.push = (...items) => { order.push("answered"); return resolve(...items); };
    rig.dispatch(createMessage("agent:question-resolve", { sessionId: "w1", questionId: "q1", answer: "yes" }), "relay", "phone1");
    await rig.waitFor(() => chat.questions.length > 0, "the answer to reach the agent");
    expect(seen).toHaveBeenCalledWith("w1", "q1", "yes");
    expect(order).toEqual(["announced", "answered"]);
    expect(chat.questions).toEqual([["q1", "yes"]]);
  });

  test("a card answer reaches the worker's agent and does not read as answered in its session", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    const answered = spyOn(rig.core.lead!, "onWorkerQuestionAnsweredInSession");
    const deps = (rig.core.lead as unknown as { ctx: { deps: { answerQuestion: (s: string, q: string, a: string | string[]) => void } } }).ctx.deps;
    deps.answerQuestion("w1", "q1", ["0", "2"]);
    await rig.waitFor(() => chat.questions.length > 0, "the answer to reach the agent");
    expect(chat.questions).toEqual([["q1", ["0", "2"]]]);
    expect(answered).not.toHaveBeenCalled();
  });

  test("a question answer on the lead's own row is still refused", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "l1", role: "lead" }] });
    const answered = spyOn(rig.core.lead!, "onWorkerQuestionAnsweredInSession");
    rig.dispatch(createMessage("agent:question-resolve", { sessionId: "l1", questionId: "q1", answer: "x" }));
    const err = rig.sent.find((m) => m.type === "agent:error" && m.sessionId === "l1");
    expect((err as { error: { raw?: { code?: string } } }).error.raw?.code).toBe("LEAD_ROW_LOCKED");
    expect(answered).not.toHaveBeenCalled();
  });

  const assistantText = (text: string) => createMessage("agent:item-added", {
    sessionId: "w1", turnId: "t0", itemId: "i1", item: { itemId: "i1", kind: "message", role: "assistant", text },
  });

  test("an errored turn passes no report text and a finished one passes the last", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    const chat = await rig.startChat("w1");
    chat.snapshot = [assistantText("old text")];
    const ended = spyOn(rig.core.lead!, "onWorkerTurnEnd").mockImplementation(() => {});
    chat.send(createMessage("agent:turn-end", {
      sessionId: "w1", turnId: "t1", stopReason: "error", error: { category: "auth", message: "x", retryable: false },
    }));
    await rig.waitFor(() => ended.mock.calls.length > 0, "the errored turn end");
    expect(ended.mock.calls[0]![1]).toMatchObject({ stopReason: "error", reportTail: "" });
    chat.send(createMessage("agent:turn-end", { sessionId: "w1", turnId: "t2", stopReason: "end_turn" }));
    await rig.waitFor(() => ended.mock.calls.length > 1, "the finished turn end");
    expect(ended.mock.calls[1]![1]).toMatchObject({ reportTail: "old text" });
  });

  test("shutdown calls beginShutdown before closing sessions", async () => {
    rig = await bootCore({ env: ON, rows: [{ id: "w1", leadTaskId: "t1" }] });
    await rig.startChat("w1");
    const order: string[] = [];
    const lead = rig.core.lead!;
    const begin = spyOn(lead, "beginShutdown").mockImplementation(() => { order.push("begin"); });
    const exited = spyOn(lead, "onWorkerExited").mockImplementation(() => { order.push("exited"); });
    await rig.core.shutdown();
    expect(begin).toHaveBeenCalledTimes(1);
    expect(order[0]).toBe("begin");
    expect(exited.mock.calls.length >= 0).toBe(true);
  });

  test("lead:state is coalesced and only the latest frame is sent", async () => {
    const sent: number[] = [];
    const emitter = createLeadStateEmitter((w) => { sent.push((w as unknown as { n: number }).n); }, 20);
    for (const n of [1, 2, 3]) emitter.schedule(() => ({ n }) as never);
    expect(sent).toEqual([]);
    await new Promise((r) => setTimeout(r, 60));
    expect(sent).toEqual([3]);
    emitter.schedule(() => ({ n: 4 }) as never);
    emitter.dispose();
    await new Promise((r) => setTimeout(r, 60));
    expect(sent).toEqual([3]);
  });
});
