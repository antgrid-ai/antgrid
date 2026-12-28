import { afterEach, expect, test } from "bun:test";
import { answerNeedsYou } from "../../src/lead/commands/approvals";
import { answerWorkerQuestion, takeQuestion } from "../../src/lead/commands/questions";
import { buildLeadStateWire } from "../../src/lead/wire";
import type { LeadCtx } from "../../src/lead/service";
import { QUESTION_LABEL_MAX, type LeadNeedsYou, type WorkerQuestionInfo } from "../../src/lead/contracts";
import { LeadService } from "../../src/lead/service";
import { LeadPushPlanner } from "../../src/lead/push";
import type { ComposedPush } from "../../src/push/compose";
import { LOCAL, makeRig, restartedService, stopEverything, until, working, type Rig } from "./support";

let rig: Rig;
let extras: LeadService[] = [];
afterEach(() => {
  for (const s of extras) s.dispose();
  extras = [];
  rig?.cleanup();
});

type Answer = [string, string, string | string[]];

function rigWithAnswers() {
  const answers: Answer[] = [];
  rig = makeRig({ answerQuestion: (s, q, a) => { answers.push([s, q, a]); } });
  return answers;
}

const ctxOf = (r: Rig) => (r.svc as unknown as { ctx: LeadCtx }).ctx;
const openRows = (r: Rig): LeadNeedsYou[] =>
  r.svc.state().needsYou.filter((n) => n.kind === "worker_question" && n.resolvedAt === undefined);
const reports = (r: Rig) => r.injected.filter((l) => l.kind === "lead-report");
const events = (r: Rig) => r.injected.filter((l) => l.kind === "lead-event").map((l) => l.text).join("\n");
const history = (r: Rig) => r.svc.state().tasks[0]!.history.map((h) => `${h.kind}: ${h.text}`).join("\n");

/** Raises a question and, unless `held`, takes it so it waits on the user as a card does. */
const ask = async (
  workerId: string,
  over: Partial<WorkerQuestionInfo> = {},
  opts: { held?: boolean } = {},
): Promise<LeadNeedsYou> => {
  const questionId = over.questionId ?? "q1";
  rig.svc.onWorkerQuestion(workerId, { questionId: "q1", kind: "text", prompt: "Which database?", ...over });
  const mine = () => openRows(rig).find((n) => n.question!.questionId === questionId);
  await until(() => mine() !== undefined, "the question card");
  if (!opts.held) await takeQuestion(ctxOf(rig), "user", mine()!);
  return mine()!;
};

const answer = (ny: LeadNeedsYou, body: { text?: string; optionIds?: string[] }) =>
  rig.svc.request({ kind: "answer_needs_you", needsYouId: ny.id, choice: "answer", ...body } as never, LOCAL);

const code = async (p: Promise<unknown>): Promise<string | undefined> => {
  try {
    await p;
    return undefined;
  } catch (err) {
    return (err as { code?: string }).code;
  }
};

const THREE = [
  { id: "0", label: "Alpha" },
  { id: "1", label: "Beta" },
  { id: "2", label: "Gamma" },
];

test("a question from a worker raises one card, tells the Lead, and the task needs the user", async () => {
  rigWithAnswers();
  const { workerId, taskId } = await working(rig);
  const ny = await ask(workerId, { prompt: "x".repeat(5000) });
  expect(ny).toMatchObject({ kind: "worker_question", taskId, workerId });
  expect(ny.question!.prompt.length).toBe(1000);
  expect(rig.svc.state().needsYou.filter((n) => n.kind === "worker_question")).toHaveLength(1);
  const wire = buildLeadStateWire({
    doneCount: 0,
    state: rig.svc.state(), projectId: "p", now: Date.now(), storeUnreadable: false,
    storeWriteFailing: false, quiet: false, running: () => true,
  });
  expect(wire.tasks.find((t) => t.id === taskId)?.state).toBe("needs_you");
  await until(() => reports(rig).length > 0, "the report");
  const text = reports(rig)[0]!.text;
  expect(text).toContain('Antgrid question from task "');
  expect(text).not.toContain("Antgrid report for task");
  expect(text).toContain("REPORT");
  expect(text).toContain("xxxxxxxx");
});

test("the same question twice raises one card", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  await ask(workerId);
  rig.svc.onWorkerQuestion(workerId, { questionId: "q1", kind: "text", prompt: "Which database?" });
  await new Promise((r) => setTimeout(r, 50));
  expect(rig.svc.state().needsYou.filter((n) => n.kind === "worker_question")).toHaveLength(1);
  expect(reports(rig)).toHaveLength(1);
});

test("an unknown worker, a gone worker or a finished task raises nothing", async () => {
  rigWithAnswers();
  const { workerId, taskId } = await working(rig);
  rig.svc.onWorkerQuestion("nobody", { questionId: "a", kind: "text", prompt: "p" });
  await ctxOf(rig).mutate((d) => { d.workers[0]!.gone = true; });
  rig.svc.onWorkerQuestion(workerId, { questionId: "b", kind: "text", prompt: "p" });
  await ctxOf(rig).mutate((d) => {
    d.workers[0]!.gone = false;
    d.tasks.find((t) => t.id === taskId)!.state = "cancelled";
  });
  rig.svc.onWorkerQuestion(workerId, { questionId: "c", kind: "text", prompt: "p" });
  await new Promise((r) => setTimeout(r, 50));
  expect(rig.svc.state().needsYou.filter((n) => n.kind === "worker_question")).toHaveLength(0);
});

test("a single-select answer reaches the agent after the card is resolved, and a late retraction is silent", async () => {
  const answers = rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId, { kind: "single_select", options: THREE });
  const seenResolved: boolean[] = [];
  const before = ctxOf(rig).deps.answerQuestion;
  ctxOf(rig).deps.answerQuestion = (s, q, a) => {
    seenResolved.push(rig.svc.state().needsYou.find((n) => n.id === ny.id)!.resolvedAt !== undefined);
    before(s, q, a);
  };
  await answer(ny, { optionIds: ["1"] });
  expect(answers).toEqual([[workerId, "q1", "1"]]);
  expect(seenResolved).toEqual([true]);

  expect(history(rig)).toContain("Answered on the card: Beta");
  rig.svc.onWorkerQuestionRetracted(workerId, "q1");
  await new Promise((r) => setTimeout(r, 50));
  expect(events(rig)).not.toContain("withdrew");
});

test("a multi-select answer passes the list, and bad answers are refused", async () => {
  const answers = rigWithAnswers();
  const { workerId } = await working(rig);
  const multi = await ask(workerId, { questionId: "m", kind: "multi_select", options: THREE });
  expect(await code(answer(multi, { optionIds: ["nope"] }))).toBe("INVALID_ARGUMENT");
  expect(await code(answer(multi, { optionIds: ["0"], text: "x" }))).toBe("INVALID_ARGUMENT");
  await answer(multi, { optionIds: ["0", "2"] });
  expect(answers).toEqual([[workerId, "m", ["0", "2"]]]);

  const plain = await ask(workerId, { questionId: "t", kind: "text" });
  expect(await code(answer(plain, { optionIds: ["0"] }))).toBe("INVALID_ARGUMENT");
  expect(await code(answer(plain, { text: "   " }))).toBe("INVALID_ARGUMENT");
  expect(openRows(rig).some((n) => n.id === plain.id)).toBe(true);
});

test("typing an option's number is refused and other text passes as the Other answer", async () => {
  const answers = rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId, { kind: "single_select", options: THREE });
  for (const text of ["1", " 2", "1.0", "0x1"]) {
    expect(await code(answer(ny, { text }))).toBe("ANSWER_IS_OPTION_NUMBER");
  }
  expect(answers).toEqual([]);
  await answer(ny, { text: "7" });
  expect(answers).toEqual([[workerId, "q1", "7"]]);
  const again = await ask(workerId, { questionId: "q2", kind: "single_select", options: THREE });
  await answer(again, { text: "use the old one" });
  expect(answers[1]).toEqual([workerId, "q2", "use the old one"]);

  const many = Array.from({ length: 12 }, (_, i) => ({ id: String(i), label: `Option ${i}` }));
  const long = await ask(workerId, { questionId: "q3", kind: "single_select", options: many });
  expect(long.question!.more).toBe(2);
  expect(await code(answer(long, { text: "11" }))).toBe("ANSWER_IS_OPTION_NUMBER");
  await answer(long, { text: "12" });
  expect(answers[2]).toEqual([workerId, "q3", "12"]);
});

test("the Lead cannot answer a question", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId);
  expect(await code(answerNeedsYou(ctxOf(rig), "lead", { needsYouId: ny.id, choice: "answer", text: "x" }))).toBe("NOT_THE_LEAD");
});

test("an in-session answer followed at once by its retraction resolves the card once", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId, { kind: "single_select", options: THREE });
  await until(() => reports(rig).length === 1, "the question report");
  rig.svc.onWorkerQuestionAnsweredInSession(workerId, "q1", "2");
  rig.svc.onWorkerQuestionRetracted(workerId, "q1");
  await until(() => reports(rig).length === 2, "the answered report");
  await new Promise((r) => setTimeout(r, 50));
  expect(rig.svc.state().needsYou.find((n) => n.id === ny.id)!.resolvedAt).toBeDefined();
  expect(history(rig)).toContain("Answered in its own session: Gamma");
  expect(history(rig)).not.toContain("withdrew");
  expect(reports(rig)[1]!.text).toContain("in the agent's own session");
  expect(events(rig)).not.toContain("withdrew");
});

test("a card answer after an in-session answer is refused and the agent is not told twice", async () => {
  const answers = rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId);
  rig.svc.onWorkerQuestionAnsweredInSession(workerId, "q1", "postgres");
  expect(await code(answer(ny, { text: "mysql" }))).toBe("ALREADY_ANSWERED");
  expect(answers).toEqual([]);
});

test("a card answer queued just ahead of an in-session answer still loses to it", async () => {
  const answers = rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId);
  // The card's write is queued first; the in-session answer arrives before it runs.
  const card = answerWorkerQuestion(ctxOf(rig), "user", ny, { text: "mysql" });
  rig.svc.onWorkerQuestionAnsweredInSession(workerId, "q1", "postgres");
  expect(await code(card)).toBe("ALREADY_ANSWERED");
  await until(() => history(rig).includes("Answered in its own session: postgres"), "the in-session answer");
  expect(answers).toEqual([]);
  expect(history(rig)).not.toContain("Answered on the card");
  expect(ctxOf(rig).answeredInSession.size).toBe(0);
});

test("a bare retraction resolves the card and tells the Lead", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId);
  rig.svc.onWorkerQuestionRetracted(workerId, "q1");
  await until(() => events(rig).includes("withdrew its question"), "the withdrawn event");
  expect(rig.svc.state().needsYou.find((n) => n.id === ny.id)!.resolvedAt).toBeDefined();
  expect(history(rig)).toContain("The agent withdrew its question.");
});

test("a secret answer is written nowhere", async () => {
  const answers = rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId, { isSecret: true });
  await answer(ny, { text: "hunter2-secret" });
  expect(answers[0]![2]).toBe("hunter2-secret");
  expect(history(rig)).toContain("Answered on the card (answer hidden)");
  expect(JSON.stringify(rig.svc.state())).not.toContain("hunter2-secret");
  await until(() => reports(rig).length === 2, "the answered report");
  expect(rig.injected.map((l) => l.text).join("\n")).not.toContain("hunter2-secret");

  const second = await ask(workerId, { questionId: "q2", isSecret: true });
  rig.svc.onWorkerQuestionAnsweredInSession(workerId, "q2", "another-secret");
  await until(() => rig.svc.state().needsYou.find((n) => n.id === second.id)!.resolvedAt !== undefined, "the in-session answer");
  expect(history(rig)).toContain("Answered in its own session (answer hidden)");
  await until(() => reports(rig).length === 4, "the second answered report");
  expect(rig.injected.map((l) => l.text).join("\n")).not.toContain("another-secret");
});

test("a restart withdraws open questions and names the task, not the prompt", async () => {
  rigWithAnswers();
  const { workerId, taskId } = await working(rig);
  await ask(workerId, { prompt: "PRIVATE-PROMPT-TEXT" });
  stopEverything(rig);
  const again = restartedService(rig, {}, extras);
  await again.svc.start();
  expect(again.svc.state().needsYou.filter((n) => n.kind === "worker_question" && n.resolvedAt === undefined)).toHaveLength(0);
  const lines = again.injected.map((l) => l.text).join("\n");
  expect(lines).toContain('a question from the agent on task "Fix bug 1"');
  expect(lines).not.toContain("PRIVATE-PROMPT-TEXT");
  expect(again.svc.state().tasks.find((t) => t.id === taskId)!.history.some((h) => h.text === "Withdrawn: Antgrid restarted.")).toBe(true);
});

test("a worker that exits has its open question resolved", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  await ask(workerId);
  rig.svc.onWorkerExited(workerId, { exitCode: 1 });
  await until(() => openRows(rig).length === 0, "the card to resolve");
});

test("a task stopped by the user has its open question resolved", async () => {
  rigWithAnswers();
  const { workerId, taskId } = await working(rig);
  await ask(workerId);
  await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
  expect(openRows(rig)).toHaveLength(0);
});

test("get_state lists open questions by id only", async () => {
  rigWithAnswers();
  const { id, workerId } = await working(rig).then(async (w) => ({ ...w }));
  await ask(workerId, { prompt: "SECRET-PROMPT-WORDS" });
  const r = await rig.call(id, "get_state", {});
  expect(r.ok).toBe(true);
  const json = JSON.stringify(r);
  expect(json).toContain("openQuestions");
  expect(json).not.toContain("SECRET-PROMPT-WORDS");
});

test("oversized questions store without making the next load unreadable", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  const options = [
    { id: "long-" + "i".repeat(295), label: "dropped" },
    ...Array.from({ length: 15 }, (_, i) => ({ id: `o${i}`, label: "l".repeat(500), description: "d".repeat(500) })),
  ];
  const ny = await ask(workerId, { prompt: "p".repeat(5000), kind: "single_select", options });
  expect(ny.question!.options).toHaveLength(10);
  expect(ny.question!.options!.every((o) => o.id.length <= 200 && o.label.length <= QUESTION_LABEL_MAX)).toBe(true);
  // 16 offered, 1 dropped for its id and 5 beyond the cap.
  expect(ny.question!.more).toBe(6);
  rig.svc.dispose();
  const again = restartedService(rig, {}, extras);
  expect((again.svc as unknown as { store: { unreadable: unknown } }).store.unreadable).toBeNull();
  expect(again.svc.state().needsYou.some((n) => n.kind === "worker_question")).toBe(true);
});

test("a worker the user has stepped into still raises a question card and a push", async () => {
  rigWithAnswers();
  const { workerId, taskId } = await working(rig);
  const sent: ComposedPush[] = [];
  const planner = new LeadPushPlanner({ api: rig.svc, projectLabel: () => "p", send: (c) => sent.push(c) });
  planner.seed();
  try {
    await rig.svc.request({ kind: "step_in", sessionId: workerId } as never, LOCAL);
    expect(rig.svc.state().workers[0]!.inControl).toBeDefined();
    const ny = await ask(workerId);
    expect(ny).toMatchObject({ kind: "worker_question", taskId, workerId });
    await until(() => sent.length > 0, "the push");
    expect(sent[0]).toMatchObject({ leadEvent: "needs_you" });
  } finally {
    planner.dispose();
  }
});

test("what the agents retract while Antgrid shuts down is withdrawn by the next start, not as the agent's choice", async () => {
  rigWithAnswers();
  const { workerId, taskId } = await working(rig);
  await ask(workerId);
  rig.svc.beginShutdown();
  rig.svc.onWorkerQuestionRetracted(workerId, "q1");
  rig.svc.onWorkerQuestion(workerId, { questionId: "q2", kind: "text", prompt: "Asked during shutdown?" });
  await new Promise((r) => setTimeout(r, 50));
  expect(openRows(rig).map((n) => n.question!.questionId)).toEqual(["q1"]);
  expect(history(rig)).not.toContain("The agent withdrew its question.");

  stopEverything(rig);
  const again = restartedService(rig, {}, extras);
  await again.svc.start();
  const texts = again.svc.state().tasks.find((t) => t.id === taskId)!.history.map((h) => h.text);
  expect(texts).toContain("Withdrawn: Antgrid restarted.");
  expect(texts).not.toContain("The agent withdrew its question.");
  expect(again.injected.map((l) => l.text).join("\n")).toContain('a question from the agent on task "Fix bug 1"');
});

test("a worker stopped on purpose has its open question withdrawn, the user sees why and the Lead is told", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  await ask(workerId);
  rig.svc.onWorkerStopped(workerId);
  await until(() => openRows(rig).length === 0, "the card to go");
  expect(history(rig)).toContain("question_withdrawn: Withdrawn: the agent was stopped.");
  await until(() => events(rig).includes("so Antgrid withdrew its open question"), "the orchestrator event");
});

test("the Lead stopping a worker withdraws its question with that reason", async () => {
  rigWithAnswers();
  const { id, workerId } = await working(rig);
  await ask(workerId);
  const r = await rig.call(id, "stop_worker", { workerId });
  expect(r.ok).toBe(true);
  expect(openRows(rig)).toHaveLength(0);
  expect(history(rig)).toContain("question_withdrawn: Withdrawn: the orchestrator stopped this agent.");
  // The stop the session manager reports afterwards finds nothing left to withdraw.
  rig.svc.onWorkerStopped(workerId);
  await new Promise((r) => setTimeout(r, 50));
  expect(history(rig).split("question_withdrawn").length - 1).toBe(1);
});

/** Run ids as the session manager hands them out: one per start of the worker's driver. */
function liveRuns(workerId: string) {
  const live = { current: "run-a" };
  const fallback = rig.sessions.isLiveRun;
  rig.sessions.isLiveRun = (id, runId) => (id === workerId ? runId === live.current : fallback(id, runId));
  return live;
}

test("a restarted agent reusing a question id gets its own card, and the stale card cannot answer it", async () => {
  const answers = rigWithAnswers();
  const { workerId } = await working(rig);
  const live = liveRuns(workerId);
  const stale = await ask(workerId, { questionId: "q-0", prompt: "Old question?", runId: "run-a" });
  await until(() => reports(rig).length === 1, "the first question report");

  live.current = "run-b";
  rig.svc.onWorkerQuestion(workerId, { questionId: "q-0", kind: "text", prompt: "New question?", runId: "run-b" });
  await until(() => openRows(rig).some((n) => n.question!.prompt === "New question?"), "the new card");
  await until(() => reports(rig).length === 2, "the new question report");
  expect(openRows(rig).map((n) => n.question!.prompt)).toEqual(["New question?"]);
  expect(history(rig)).toContain("Withdrawn: the agent was restarted.");

  expect(await code(answer(stale, { text: "meant for the old one" }))).toBe("ALREADY_ANSWERED");
  expect(answers).toEqual([]);
  await answer(openRows(rig)[0]!, { text: "for the new one" });
  expect(answers).toEqual([[workerId, "q-0", "for the new one"]]);
});

test("a card from an earlier run of the agent is withdrawn when answered, and the answer goes nowhere", async () => {
  const answers = rigWithAnswers();
  const { workerId } = await working(rig);
  const live = liveRuns(workerId);
  const stale = await ask(workerId, { questionId: "q-0", runId: "run-a" });
  live.current = "run-b";
  const refused = await answer(stale, { text: "too late" }).then(() => undefined, (err: { code?: string; detail?: { state?: string } }) => err);
  expect(refused?.code).toBe("ALREADY_ANSWERED");
  expect(refused?.detail?.state).toBe("withdrawn");
  expect(answers).toEqual([]);
  expect(openRows(rig)).toHaveLength(0);
  expect(history(rig)).toContain("Withdrawn: the agent was restarted.");
  expect(history(rig)).not.toContain("Answered on the card");
});

test("the same question from the same run still raises one card", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  liveRuns(workerId);
  await ask(workerId, { runId: "run-a" });
  rig.svc.onWorkerQuestion(workerId, { questionId: "q1", kind: "text", prompt: "Which database?", runId: "run-a" });
  await new Promise((r) => setTimeout(r, 50));
  expect(rig.svc.state().needsYou.filter((n) => n.kind === "worker_question")).toHaveLength(1);
  expect(reports(rig)).toHaveLength(1);
});

// ---------------------------------------------------------------------------
// The Lead and a held question
// ---------------------------------------------------------------------------

const row = (r: Rig, id: string): LeadNeedsYou => r.svc.state().needsYou.find((n) => n.id === id)!;
const answerMessages = (r: Rig) => r.svc.state().userMessages.filter((m) => m.via === "answer");
const userWords = (r: Rig, taskId: string) => {
  const m = r.svc.state().userMessages.find((x) => x.taskId === taskId && x.via === "chat")!;
  return { userMessageId: m.id, quote: "fix bug number 1", at: m.at };
};

async function leadAnswer(leadId: string, ny: LeadNeedsYou, over: Record<string, unknown>) {
  return rig.call(leadId, "answer_agent_question", { needsYouId: ny.id, reason: "The user said so.", ...over });
}
const errorCode = (r: { ok: boolean } & Record<string, unknown>): string | undefined =>
  r.ok ? undefined : (r.error as { code: string }).code;

test("the Lead answers from the user's words, the agent gets the option and the user is not bothered", async () => {
  const answers = rigWithAnswers();
  const { id, workerId, taskId } = await working(rig);
  const ny = await ask(workerId, { kind: "single_select", options: THREE }, { held: true });
  expect(ny.waitsOn).toBe("lead");
  const words = userWords(rig, taskId);
  const r = await leadAnswer(id, ny, { answer: { options: [2] }, basis: { kind: "user_words", userMessageId: words.userMessageId, quote: words.quote } });
  expect(r).toMatchObject({ ok: true, result: { answered: true } });
  expect(answers).toEqual([[workerId, "q1", "1"]]);
  const done = row(rig, ny.id);
  expect(done.resolvedAt).toBeDefined();
  expect(done).toMatchObject({ answeredBy: "lead", leadAnswer: { summary: "Beta", basis: { kind: "user_words", at: words.at } } });
  expect(history(rig)).toContain("question_answered_by_lead: Answered by the orchestrator: Beta, from your words");
  const wire = buildLeadStateWire({
    doneCount: 0,
    state: rig.svc.state(), projectId: "p", now: Date.now(), storeUnreadable: false,
    storeWriteFailing: false, quiet: false, running: () => true,
  });
  expect(wire.needsYou.some((n) => n.id === ny.id)).toBe(false);
  expect(answerMessages(rig)).toHaveLength(0);
});

test("an answer the basis does not support is refused and the question stays with the Lead", async () => {
  const answers = rigWithAnswers();
  const { id, workerId, taskId } = await working(rig);
  const ny = await ask(workerId, { kind: "single_select", options: THREE }, { held: true });
  const words = userWords(rig, taskId);
  const cases: [Record<string, unknown>, string][] = [
    [{ answer: { options: [1] } }, "INVALID_ARGUMENT"],
    [{ answer: { options: [1] }, basis: { kind: "user_words", userMessageId: words.userMessageId, quote: "not in there at all" } }, "QUOTE_NOT_FOUND"],
    [{ answer: { options: [1] }, basis: { kind: "user_words", userMessageId: "nope", quote: words.quote } }, "UNKNOWN_MESSAGE"],
    [{ answer: { options: [1] }, basis: { kind: "goal", goalId: "nope" } }, "NOT_SETTLED"],
    [{ answer: { options: [1] }, basis: { kind: "decision", decisionId: "nope" } }, "NOT_SETTLED"],
    [{ answer: { options: [4] }, basis: { kind: "user_words", userMessageId: words.userMessageId, quote: words.quote } }, "NOT_AN_OPTION"],
    [{ answer: { text: "free" }, basis: { kind: "user_words", userMessageId: words.userMessageId, quote: words.quote }, extra: 1 }, "INVALID_ARGUMENT"],
  ];
  for (const [body, expected] of cases) {
    const r = await leadAnswer(id, ny, body);
    expect(errorCode(r as never)).toBe(expected);
  }
  expect(answers).toEqual([]);
  expect(row(rig, ny.id)).toMatchObject({ waitsOn: "lead" });
  expect(row(rig, ny.id).resolvedAt).toBeUndefined();
});

test("a goal or a live decision of the task settles a question too", async () => {
  const answers = rigWithAnswers();
  const { id, workerId } = await working(rig);
  const goal = rig.svc.state().tasks[0]!.goals[0]!;
  const first = await ask(workerId, { kind: "single_select", options: THREE }, { held: true });
  const byGoal = await leadAnswer(id, first, { answer: { options: [3] }, basis: { kind: "goal", goalId: goal.id } });
  expect(byGoal.ok).toBe(true);
  expect(row(rig, first.id).leadAnswer!.basis).toEqual({ kind: "goal", goalTitle: goal.title });
  expect(history(rig)).toContain(`Answered by the orchestrator: Gamma, from goal "${goal.title}"`);
  expect(answers).toEqual([[workerId, "q1", "2"]]);
});

test("questions that are with the user are not the Lead's to answer", async () => {
  rigWithAnswers();
  const { id, workerId, taskId } = await working(rig);
  const words = userWords(rig, taskId);
  const basis = { kind: "user_words", userMessageId: words.userMessageId, quote: words.quote };
  const secret = await ask(workerId, { questionId: "s", isSecret: true }, { held: true });
  expect(secret).toMatchObject({ waitsOn: "user", handedReason: "secret" });
  expect(errorCode((await leadAnswer(id, secret, { answer: { text: "x" }, basis })) as never)).toBe("QUESTION_SECRET");
  const taken = await ask(workerId, { questionId: "t" });
  expect(errorCode((await leadAnswer(id, taken, { answer: { text: "x" }, basis })) as never)).toBe("QUESTION_WITH_USER");
  expect(errorCode((await rig.call(id, "forward_agent_question", { needsYouId: taken.id })) as never)).toBe("QUESTION_WITH_USER");
  expect(errorCode((await leadAnswer(id, { ...taken, id: "missing" }, { answer: { text: "x" }, basis })) as never)).toBe("UNKNOWN_QUESTION");
});

test("a risky question goes to the user without waiting for the Lead", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId, { prompt: "May I run rm -rf node_modules and reinstall?" }, { held: true });
  expect(ny).toMatchObject({ waitsOn: "user", handedReason: "sensitive" });
});

test("a task on hold or an agent the user drives hands its question over when the Lead tries to answer", async () => {
  rigWithAnswers();
  const { id, workerId, taskId } = await working(rig);
  const ny = await ask(workerId, {}, { held: true });
  await ctxOf(rig).mutate((d) => { d.workers[0]!.inControl = { since: Date.now(), via: "typed" }; });
  const words = userWords(rig, taskId);
  const r = await leadAnswer(id, ny, { answer: { text: "x" }, basis: { kind: "user_words", userMessageId: words.userMessageId, quote: words.quote } });
  expect(errorCode(r as never)).toBe("QUESTION_WITH_USER");
  expect(row(rig, ny.id)).toMatchObject({ waitsOn: "user", handedReason: "user_in_control" });
  expect(history(rig)).toContain("Sent to you: you took over the agent.");
});

test("a held question goes to the user when the Lead's turn ends without an answer", async () => {
  // A line stays queued until the session opens a turn for it, as with a real agent.
  rig = makeRig({ inject: (line) => (rig.injected.push(line), "awaiting-turn" as never) });
  const { id, workerId } = await working(rig);
  const ny = await ask(workerId, {}, { held: true });
  // The host confirms an injected line when the Lead's session takes it up, one turn per line.
  for (let i = 0; i < 12 && row(rig, ny.id).leadSeenAt === undefined; i++) {
    await new Promise((r) => setTimeout(r, 30));
    rig.svc.deliveryEdges([id], []);
    await new Promise((r) => setTimeout(r, 10));
    rig.svc.deliveryEdges([], [id]);
  }
  await until(() => row(rig, ny.id).leadSeenAt !== undefined, "the orchestrator to receive the report");
  rig.svc.onLeadTurnEnding(id, { stopReason: "end_turn", at: Date.now() } as never);
  await until(() => row(rig, ny.id).waitsOn === "user", "the question to move");
  expect(row(rig, ny.id).handedReason).toBe("lead_passed");
  expect(history(rig)).toContain("Sent to you: the orchestrator did not answer.");
  await until(() => events(rig).includes("question"), "the event");
});

test("a held question whose report the Lead has not received yet stays held through an earlier turn end", async () => {
  rigWithAnswers();
  const { id, workerId } = await working(rig);
  rig.deliverable = new Set();
  const ny = await ask(workerId, {}, { held: true });
  rig.svc.onLeadTurnEnding(id, { stopReason: "end_turn", at: Date.now() } as never);
  await new Promise((r) => setTimeout(r, 60));
  expect(row(rig, ny.id)).toMatchObject({ waitsOn: "lead" });
  expect(row(rig, ny.id).leadSeenAt).toBeUndefined();
});

test("an unavailable Lead sends the question straight to the user", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  await rig.svc.request({ kind: "pause_lead" } as never, LOCAL);
  const ny = await ask(workerId, {}, { held: true });
  expect(ny).toMatchObject({ waitsOn: "user", handedReason: "lead_unavailable" });
});

test("pausing, stopping or closing the Lead hands every held question to the user", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  const a = await ask(workerId, { questionId: "a" }, { held: true });
  await rig.svc.request({ kind: "pause_lead" } as never, LOCAL);
  expect(row(rig, a.id)).toMatchObject({ waitsOn: "user", handedReason: "lead_unavailable" });
  await rig.svc.request({ kind: "resume_lead" } as never, LOCAL);
  const b = await ask(workerId, { questionId: "b" }, { held: true });
  expect(b.waitsOn).toBe("lead");
  await rig.svc.request({ kind: "close" } as never, LOCAL);
  expect(row(rig, b.id)).toMatchObject({ waitsOn: "user", handedReason: "lead_unavailable" });
});

test("the Lead exiting hands its held questions to the user", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId, {}, { held: true });
  rig.svc.onLeadExited({ exitCode: 1 });
  await until(() => row(rig, ny.id).waitsOn === "user", "the hand-over");
  expect(row(rig, ny.id).handedReason).toBe("lead_unavailable");
});

test("stepping into an agent or typing to it hands its held question to the user", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  const stepped = await ask(workerId, { questionId: "a" }, { held: true });
  await rig.svc.request({ kind: "step_in", sessionId: workerId } as never, LOCAL);
  expect(row(rig, stepped.id)).toMatchObject({ waitsOn: "user", handedReason: "user_in_control" });

  await ctxOf(rig).mutate((d) => { delete d.workers[0]!.inControl; });
  const typed = await ask(workerId, { questionId: "b" }, { held: true });
  rig.svc.onUserPromptToWorker(workerId, "do it differently");
  await until(() => row(rig, typed.id).waitsOn === "user", "the hand-over");
  expect(row(rig, typed.id).handedReason).toBe("user_in_control");
});

test("the user taking a held question moves it to them once", async () => {
  rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId, {}, { held: true });
  await takeQuestion(ctxOf(rig), "user", ny);
  expect(row(rig, ny.id)).toMatchObject({ waitsOn: "user", handedReason: "user_opened" });
  await takeQuestion(ctxOf(rig), "user", ny);
  expect(history(rig).split("you opened it").length - 1).toBe(1);
  expect(events(rig).split("took").length - 1).toBeLessThanOrEqual(1);
  expect(await code(takeQuestion(ctxOf(rig), "lead", ny))).toBe("NOT_THE_LEAD");
  await answerWorkerQuestion(ctxOf(rig), "user", ny, { text: "pg" });
  expect(await code(takeQuestion(ctxOf(rig), "user", ny))).toBe("ALREADY_ANSWERED");
});

test("the owner's answer wins over a held question and says who answered", async () => {
  const answers = rigWithAnswers();
  const { workerId } = await working(rig);
  const ny = await ask(workerId, {}, { held: true });
  await answerWorkerQuestion(ctxOf(rig), "user", ny, { text: "postgres" });
  expect(answers).toEqual([[workerId, "q1", "postgres"]]);
  expect(row(rig, ny.id).answeredBy).toBe("user");
  await until(() => events(rig).includes("question"), "the event");

  const second = await ask(workerId, { questionId: "q2" }, { held: true });
  rig.svc.onWorkerQuestionAnsweredInSession(workerId, "q2", "mysql");
  await until(() => row(rig, second.id).resolvedAt !== undefined, "the in-session answer");
  expect(row(rig, second.id).answeredBy).toBe("session");
});

test("the Lead's answer needs the user when it touches something risky, and the question goes to them", async () => {
  const answers = rigWithAnswers();
  const { id, workerId, taskId } = await working(rig);
  const ny = await ask(workerId, {}, { held: true });
  const words = userWords(rig, taskId);
  const r = await leadAnswer(id, ny, {
    answer: { text: "just rm -rf the build folder" },
    basis: { kind: "user_words", userMessageId: words.userMessageId, quote: words.quote },
  });
  expect(errorCode(r as never)).toBe("ANSWER_NEEDS_USER");
  expect(answers).toEqual([]);
  expect(row(rig, ny.id)).toMatchObject({ waitsOn: "user", handedReason: "flagged" });
});

test("'your call' sends the exact line and cites no basis", async () => {
  const answers = rigWithAnswers();
  const { id, workerId, taskId } = await working(rig);
  const first = await ask(workerId, { questionId: "a" }, { held: true });
  const words = userWords(rig, taskId);
  const withBasis = await leadAnswer(id, first, {
    answer: { yourCall: true },
    basis: { kind: "user_words", userMessageId: words.userMessageId, quote: words.quote },
  });
  expect(errorCode(withBasis as never)).toBe("INVALID_ARGUMENT");
  const ok = await leadAnswer(id, first, { answer: { yourCall: true } });
  expect(ok.ok).toBe(true);
  expect(answers).toEqual([[workerId, "a", "This is your call. Choose what fits the code, within these decisions: none recorded."]]);
  expect(row(rig, first.id)).toMatchObject({ answeredBy: "lead", leadAnswer: { summary: "its call", basis: { kind: "your_call" } } });
  expect(history(rig)).toContain("Answered by the orchestrator: the agent's call");
});

test("forwarding with a plain rewrite stores it, and the card's pick answers the agent in its own terms", async () => {
  const answers = rigWithAnswers();
  const { id, workerId } = await working(rig);
  const ny = await ask(workerId, { kind: "single_select", options: THREE }, { held: true });
  const r = await rig.call(id, "forward_agent_question", {
    needsYouId: ny.id,
    plain: {
      prompt: "Which flavour should the report use?",
      options: [
        { label: "The first style", detail: "Quicker", answer: { options: [1] } },
        { label: "Something else", answer: { text: "custom" } },
      ],
      recommended: 0,
    },
  });
  expect(r).toMatchObject({ ok: true, result: { forwarded: true, plain: true } });
  const stored = row(rig, ny.id);
  expect(stored).toMatchObject({ waitsOn: "user", handedReason: "forwarded" });
  expect(stored.plain!.options.map((o) => o.answer)).toEqual([{ optionIds: ["0"] }, { text: "custom" }]);
  expect(history(rig)).toContain("Sent to you: Which flavour should the report use?");

  expect(await code(answerWorkerQuestion(ctxOf(rig), "user", ny, { plainOptionIndex: 5 }))).toBe("INVALID_ARGUMENT");
  expect(await code(answerWorkerQuestion(ctxOf(rig), "user", ny, { plainOptionIndex: 0, text: "x" }))).toBe("INVALID_ARGUMENT");
  await answerWorkerQuestion(ctxOf(rig), "user", ny, { plainOptionIndex: 0 });
  expect(answers).toEqual([[workerId, "q1", "0"]]);
  // What the owner chose is what they were shown.
  expect(answerMessages(rig).map((m) => m.text)).toEqual(["The first style"]);
});

test("a plain rewrite without a plain option rejects the index, and one with risky text forwards the original", async () => {
  rigWithAnswers();
  const { id, workerId } = await working(rig);
  const plainless = await ask(workerId, { questionId: "p" }, { held: true });
  await rig.call(id, "forward_agent_question", { needsYouId: plainless.id });
  expect(row(rig, plainless.id).plain).toBeUndefined();
  expect(await code(answerWorkerQuestion(ctxOf(rig), "user", plainless, { plainOptionIndex: 0 }))).toBe("INVALID_ARGUMENT");

  const risky = await ask(workerId, { questionId: "r", kind: "single_select", options: THREE }, { held: true });
  const r = await rig.call(id, "forward_agent_question", {
    needsYouId: risky.id,
    plain: {
      prompt: "Shall we run rm -rf on the cache?",
      options: [{ label: "Yes", answer: { options: [1] } }, { label: "No", answer: { options: [2] } }],
      recommended: 1,
    },
  });
  expect(r).toMatchObject({ ok: true, result: { forwarded: true, plain: false } });
  expect(row(rig, risky.id).plain).toBeUndefined();
  expect(row(rig, risky.id).waitsOn).toBe("user");
});

test("a card or in-session answer records the owner's words once, and nothing else does", async () => {
  rigWithAnswers();
  const { id, workerId, taskId } = await working(rig);
  const ny = await ask(workerId, { kind: "single_select", options: THREE });
  await answerWorkerQuestion(ctxOf(rig), "user", ny, { optionIds: ["1"] });
  const recorded = answerMessages(rig);
  expect(recorded).toHaveLength(1);
  expect(recorded[0]).toMatchObject({ text: "Beta", taskId, binding: "explicit", via: "answer" });
  await until(() => reports(rig).some((l) => l.text.includes("the user answered")), "the answered report");
  expect(reports(rig).find((l) => l.text.includes("the user answered"))!.text).toContain(`message ${recorded[0]!.id}`);

  const second = await ask(workerId, { questionId: "q2", kind: "single_select", options: THREE });
  rig.svc.onWorkerQuestionAnsweredInSession(workerId, "q2", "2");
  await until(() => answerMessages(rig).length === 2, "the in-session record");
  expect(answerMessages(rig)[1]!.text).toBe("Gamma");

  const secret = await ask(workerId, { questionId: "q3", isSecret: true });
  await answerWorkerQuestion(ctxOf(rig), "user", secret, { text: "hunter2-secret" });
  const gone = await ask(workerId, { questionId: "q4" }, { held: true });
  rig.svc.onWorkerQuestionRetracted(workerId, "q4");
  await until(() => row(rig, gone.id).resolvedAt !== undefined, "the withdrawal");
  expect(answerMessages(rig)).toHaveLength(2);

  const words = userWords(rig, taskId);
  const viaLead = await ask(workerId, { questionId: "q5" }, { held: true });
  await leadAnswer(id, viaLead, { answer: { text: "go" }, basis: { kind: "user_words", userMessageId: words.userMessageId, quote: words.quote } });
  expect(answerMessages(rig)).toHaveLength(2);
  expect(JSON.stringify(rig.svc.state())).not.toContain("hunter2-secret");
  void second;
});
