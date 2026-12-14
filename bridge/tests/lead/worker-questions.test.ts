import { afterEach, expect, test } from "bun:test";
import { answerNeedsYou } from "../../src/lead/commands/approvals";
import { answerWorkerQuestion } from "../../src/lead/commands/questions";
import { buildLeadStateWire } from "../../src/lead/wire";
import type { LeadCtx } from "../../src/lead/service";
import type { LeadNeedsYou, WorkerQuestionInfo } from "../../src/lead/contracts";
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

const ask = async (workerId: string, over: Partial<WorkerQuestionInfo> = {}): Promise<LeadNeedsYou> => {
  rig.svc.onWorkerQuestion(workerId, { questionId: "q1", kind: "text", prompt: "Which database?", ...over });
  await until(() => openRows(rig).length > 0, "the question card");
  return openRows(rig)[0]!;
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
  expect(ny.goalId).toBe(rig.svc.state().workers[0]!.goalIds[0]);
  expect(ny.question!.prompt.length).toBe(1000);
  expect(rig.svc.state().needsYou.filter((n) => n.kind === "worker_question")).toHaveLength(1);
  const wire = buildLeadStateWire({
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
  const card = answerWorkerQuestion(ctxOf(rig), ny, { text: "mysql" });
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
  expect(ny.question!.options!.every((o) => o.id.length <= 200 && o.label.length <= 120)).toBe(true);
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
  await until(() => events(rig).includes("so Antgrid withdrew its open question"), "the Lead event");
});

test("the Lead stopping a worker withdraws its question with that reason", async () => {
  rigWithAnswers();
  const { id, workerId } = await working(rig);
  await ask(workerId);
  const r = await rig.call(id, "stop_worker", { workerId });
  expect(r.ok).toBe(true);
  expect(openRows(rig)).toHaveLength(0);
  expect(history(rig)).toContain("question_withdrawn: Withdrawn: the Lead stopped this agent.");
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
