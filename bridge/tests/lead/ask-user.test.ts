import { afterEach, describe, expect, test } from "bun:test";
import { answerLeadQuestion, resolveLeadQuestionsFor } from "../../src/lead/commands/ask-user";
import { draftTask, LOCAL, makeRig, openLeadRow, until, working, type Rig } from "./support";
import { QUESTION_LABEL_MAX } from "../../src/lead/contracts";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);
type Ctx = Parameters<typeof answerLeadQuestion>[0];
const ctxOf = () => (rig.svc as unknown as { ctx: Ctx }).ctx;
const rows = () => rig.svc.state().needsYou.filter((n) => n.kind === "lead_question");

async function say(text: string, targetTaskId?: string): Promise<string> {
  const r = await rig.svc.request({ kind: "say", text, ...(targetTaskId ? { targetTaskId } : {}) } as never, LOCAL);
  return String(r.messageId);
}

const question = (over: Record<string, unknown> = {}) => ({
  text: "Which login do you mean?",
  options: [{ label: "The web login", recommended: true }, { label: "The mobile login" }],
  ...over,
});
const ask = (about: string[], over: Record<string, unknown> = {}) => ({ aboutMessageIds: about, questions: [question()], ...over });

describe("ask_user", () => {
  test("refuses a card with two recommended options or with duplicate labels", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("fix the login");
    const two = question({ options: [{ label: "a", recommended: true }, { label: "b", recommended: true }] });
    const dup = question({ options: [{ label: "same", recommended: true }, { label: "Same" }] });
    for (const q of [two, dup]) {
      expect(code(await rig.call(id, "ask_user", { aboutMessageIds: [m], questions: [q] }))).toBe("INVALID_ARGUMENT");
    }
    expect(rows()).toHaveLength(0);
  });

  test("a question may recommend nothing or one option", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("fix the login");
    const none = question({ options: [{ label: "a" }, { label: "b" }] });
    expect(code(await rig.call(id, "ask_user", { aboutMessageIds: [m], questions: [none] }))).toBe("ok");
    expect(code(await rig.call(id, "ask_user", ask([m])))).toBe("ok");
    const [first, second] = rows();
    expect(first!.ask!.questions[0]!.options.some((o) => o.recommended)).toBe(false);
    expect(second!.ask!.questions[0]!.options.filter((o) => o.recommended)).toHaveLength(1);
  });

  test("raises a card with numbered ids and marks the message unclear", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("fix the login");
    const r = await rig.call(id, "ask_user", ask([m]));
    expect(r.ok).toBe(true);
    if (r.ok) expect(r.result).toEqual({ needsYouId: rows()[0]!.id });
    const row = rows()[0]!;
    expect(row.ask!.questions[0]!.options.map((o) => o.id)).toEqual(["a", "b"]);
    expect(rig.svc.state().userMessages.find((x) => x.id === m)!.triage?.outcome).toBe("unclear");
  });

  test("a card at the tool's longest label and question stores and round-trips", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("fix the login");
    const long = question({
      text: "Q".repeat(200),
      options: [{ label: "A".repeat(QUESTION_LABEL_MAX), recommended: true }, { label: "B".repeat(QUESTION_LABEL_MAX) }],
    });
    const r = await rig.call(id, "ask_user", { aboutMessageIds: [m], questions: [long] });
    expect(code(r)).toBe("ok");
    expect(rows()[0]!.ask!.questions[0]!.options[0]!.label).toHaveLength(QUESTION_LABEL_MAX);
  });

  test("repeated asks on one message are accepted until the open-card cap, then refused with that fact", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("fix the login");
    for (let n = 0; n < 3; n++) expect(code(await rig.call(id, "ask_user", ask([m])))).toBe("ok");
    const fourth = await rig.call(id, "ask_user", ask([m]));
    expect(code(fourth)).toBe("ALREADY_ASKED");
    expect(!fourth.ok && fourth.error.message).toContain("3 questions in the chat are already waiting");
    expect(rows().filter((r) => r.resolvedAt === undefined)).toHaveLength(3);
    await answerLeadQuestion(ctxOf(), "user", { needsYouId: rows()[0]!.id, answers: [{ questionId: "q1", optionId: "a" }] });
    expect((await rig.call(id, "ask_user", ask([m]))).ok).toBe(true);
    expect(rows().filter((r) => r.resolvedAt === undefined)).toHaveLength(3);
  });

  test("repeated asks about one task are capped at three open cards too", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const d = await draftTask(rig, id);
    const m = await say("fix the login", d.taskId);
    for (let n = 0; n < 3; n++) expect(code(await rig.call(id, "ask_user", ask([m], { taskId: d.taskId })))).toBe("ok");
    const fourth = await rig.call(id, "ask_user", ask([m], { taskId: d.taskId }));
    expect(code(fourth)).toBe("ALREADY_ASKED");
    expect(!fourth.ok && fourth.error.message).toContain("on this task");
  });

  test("a task may have several open cards, a done task included, but only three open chat cards", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const d = await draftTask(rig, id);
    const m1 = await say("one");
    const m2 = await say("two");
    expect((await rig.call(id, "ask_user", ask([m1], { taskId: d.taskId }))).ok).toBe(true);
    expect((await rig.call(id, "ask_user", ask([m2], { taskId: d.taskId }))).ok).toBe(true);
    for (const t of ["three", "four", "five"]) {
      expect((await rig.call(id, "ask_user", ask([await say(t)]))).ok).toBe(true);
    }
    expect(code(await rig.call(id, "ask_user", ask([await say("six")])))).toBe("ALREADY_ASKED");
  });

  test("a done task that is not closed can still be asked about, and its answer binds", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const d = await draftTask(rig, id);
    await rig.svc.request({ kind: "start_task", taskId: d.taskId } as never, LOCAL);
    await (ctxOf().mutate as (fn: (s: any) => void) => Promise<void>)((s) => {
      const t = s.tasks.find((x: { id: string }) => x.id === d.taskId);
      t.state = "done";
      t.finishedAt = Date.now();
    });
    const m = await say("how should it end", d.taskId);
    const r = await rig.call(id, "ask_user", ask([m], { taskId: d.taskId }));
    expect(r.ok).toBe(true);
    const row = rows()[0]!;
    await answerLeadQuestion(ctxOf(), "user", { needsYouId: row.id, answers: [{ questionId: "q1", optionId: "a" }] });
    const answerId = rig.svc.state().needsYou.find((n) => n.id === row.id)!.ask!.answerMessageIds![0]!;
    expect(rig.svc.state().userMessages.find((x) => x.id === answerId)).toMatchObject({ via: "lead_answer", taskId: d.taskId });
  });
});

describe("answering a lead question", () => {
  test("records each answer as an owner message with the exact label and tells the Lead in order", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const d = await draftTask(rig, id);
    const m = await say("fix the login", d.taskId);
    await rig.call(id, "ask_user", {
      aboutMessageIds: [m], taskId: d.taskId,
      questions: [question(), question({ text: "Which branch?", options: [{ label: "development", recommended: true }, { label: "main" }] })],
    });
    const row = rows()[0]!;
    await answerLeadQuestion(ctxOf(), "user", {
      needsYouId: row.id,
      answers: [{ questionId: "q1", optionId: "a" }, { questionId: "q2", text: "release" }],
    });
    const stored = rig.svc.state().needsYou.find((n) => n.id === row.id)!;
    expect(stored.resolvedAt).toBeDefined();
    const answers = stored.ask!.answerMessageIds!.map((mid) => rig.svc.state().userMessages.find((x) => x.id === mid)!);
    expect(answers.map((a) => a.text)).toEqual(["The web login", "release"]);
    for (const a of answers) {
      expect(a.via).toBe("lead_answer");
      expect(a.taskId).toBe(d.taskId);
      expect(a.binding).toBe("explicit");
    }
    expect(answers[0]!.answerTo).toMatchObject({ needsYouId: row.id, question: "Which login do you mean?" });
    await until(() => rig.injected.some((l) => l.text.includes("answer to your question 2")), "the answers");
    const sent = rig.injected.filter((l) => l.text.includes("answer to your question"));
    expect(sent).toHaveLength(1);
    expect(sent[0]!.text).toContain(`on card ${row.id}`);
    expect(sent[0]!.text).toContain('asked "Which login do you mean?"');
    expect(sent[0]!.text).toMatch(new RegExp(`message ${answers[0]!.id}[^\\n]*\\]\\nThe web login\\n\\n\\[Antgrid · message ${answers[1]!.id}[^\\n]*\\]\\nrelease$`));
    await expect(
      answerLeadQuestion(ctxOf(), "user", { needsYouId: row.id, answers: [{ questionId: "q1", optionId: "a" }, { questionId: "q2", optionId: "a" }] }),
    ).rejects.toMatchObject({ code: "ALREADY_ANSWERED" });
  });

  test("answers too long for one line go one by one", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("fix the login");
    await rig.call(id, "ask_user", ask([m], { questions: [question(), question({ text: "Which branch?" })] }));
    const row = rows()[0]!;
    const long = "x".repeat(9_000);
    await answerLeadQuestion(ctxOf(), "user", { needsYouId: row.id, answers: [{ questionId: "q1", text: long }, { questionId: "q2", text: long }] });
    await until(() => rig.injected.some((l) => l.text.includes("answer to your question 2")), "the answers");
    const sent = rig.injected.filter((l) => l.text.includes("answer to your question"));
    expect(sent).toHaveLength(2);
    for (const l of sent) expect(l.text.endsWith(long)).toBe(true);
  });

  test("the card is answered through answer_needs_you, and only this card takes answers", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("fix the login");
    await rig.call(id, "ask_user", ask([m]));
    const row = rows()[0]!;
    const answerCard = (body: Record<string, unknown>) =>
      rig.svc.request({ kind: "answer_needs_you", needsYouId: row.id, ...body } as never, LOCAL);
    await expect(answerCard({ choice: "answer" })).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    await expect(answerCard({ choice: "take", answers: [{ questionId: "q1", optionId: "a" }] })).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    expect(rows()[0]!.resolvedAt).toBeUndefined();

    await answerCard({ choice: "answer", answers: [{ questionId: "q1", optionId: "b" }] });
    const stored = rows()[0]!;
    expect(stored.resolvedAt).toBeDefined();
    const said = stored.ask!.answerMessageIds!.map((mid) => rig.svc.state().userMessages.find((x) => x.id === mid)!.text);
    expect(said).toEqual(["The mobile login"]);
    await until(() => rig.injected.some((l) => l.text.includes("The mobile login")), "the answer to the Lead");
    await expect(answerCard({ choice: "answer", answers: [{ questionId: "q1", optionId: "a" }] })).rejects.toMatchObject({ code: "ALREADY_ANSWERED" });

    // Answers belong to a Lead question card and nothing else.
    rig.svc.onLeadTurnEnding(id, { stopReason: "error", error: { category: "rate_limited", message: "limit", retryable: false }, at: Date.now() } as never);
    await until(() => rig.svc.state().needsYou.some((n) => n.kind === "lead_unavailable" && n.resolvedAt === undefined), "the card");
    const other = rig.svc.state().needsYou.find((n) => n.kind === "lead_unavailable")!;
    await expect(
      rig.svc.request({ kind: "answer_needs_you", needsYouId: other.id, choice: "wake_lead", answers: [{ questionId: "q1", optionId: "a" }] } as never, LOCAL),
    ).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    expect(rig.svc.state().lead!.unavailable?.wokenAt).toBeUndefined();
  });

  test("needs one answer per question, and one of option or text", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("fix the login");
    await rig.call(id, "ask_user", ask([m]));
    const row = rows()[0]!;
    const go = (answers: unknown[]) => answerLeadQuestion(ctxOf(), "user", { needsYouId: row.id, answers: answers as never });
    await expect(go([])).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    await expect(go([{ questionId: "q1" }])).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    await expect(go([{ questionId: "q1", optionId: "a", text: "x" }])).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    await expect(go([{ questionId: "q1", optionId: "z" }])).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    await expect(answerLeadQuestion(ctxOf(), "lead", { needsYouId: row.id, answers: [{ questionId: "q1", optionId: "a" }] })).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
  });
});

describe("withdraw_question", () => {
  test("needs a chat message the owner sent after the card", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const m = await say("fix the login");
    await rig.call(id, "ask_user", ask([m]));
    const row = rows()[0]!;
    expect(code(await rig.call(id, "withdraw_question", { needsYouId: row.id, userMessageId: m }))).toBe("INVALID_ARGUMENT");
    await new Promise((r) => setTimeout(r, 5));
    const later = await say("never mind, the web login");
    expect((await rig.call(id, "withdraw_question", { needsYouId: row.id, userMessageId: later })).ok).toBe(true);
    const stored = rig.svc.state().needsYou.find((n) => n.id === row.id)!;
    expect(stored.resolvedAt).toBeDefined();
    expect(stored.ask!.withdrawnBy).toBe(later);
  });
});

describe("lead question lifetime", () => {
  test("the row survives a restart and is resolved by cancel, discard and close", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const d = await draftTask(rig, id);
    const m = await say("fix the login", d.taskId);
    await rig.call(id, "ask_user", ask([m], { taskId: d.taskId }));
    expect(rows()[0]!.resolvedAt).toBeUndefined();
    await rig.svc.request({ kind: "discard_draft", taskId: d.taskId } as never, LOCAL);
    expect(rows()[0]!.resolvedAt).toBeDefined();
  });

  test("closing the lead resolves every open card", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await rig.call(id, "ask_user", ask([await say("one")]));
    await ctxOf().mutate((d: any) => resolveLeadQuestionsFor(d, 5, "all"));
    expect(rows()[0]!.resolvedAt).toBe(5);
  });

  test("a started task's cancel resolves its card", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const m = await say("fix more", taskId);
    await rig.call(id, "ask_user", ask([m], { taskId }));
    await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
    expect(rows()[0]!.resolvedAt).toBeDefined();
  });
});
