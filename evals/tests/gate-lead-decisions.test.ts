import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fenceClose, fenceOpen } from "../../bridge/src/session-bus/delivery";
import { setupTestEnv, type TestEnv } from "../helpers/harness";
import { initDevelopmentRepo, leadRequest, postLeadToolAs, readSink, waitLeadState, waitSink } from "../support/lead";

/**
 * Decisions the user makes in their own words, end to end: recorded by a
 * scripted Lead from a message or a card answer, carried to the task's agent,
 * and ended again by the user. The scripts are what the Lead "decides"; every
 * check the bridge applies to those calls is real.
 */

const QUOTE = "Use the new endpoint, not the old one";
const USER_TEXT = `Add a hello note to the project. ${QUOTE}.`;
const MESSAGE_ID = "\\[Antgrid · message ([0-9a-f-]{36})";

const createHello = (extra: Record<string, unknown> = {}) => ({
  tool: "create_task",
  args: {
    title: "Add a hello note",
    short: "Hello note",
    areas: ["docs"],
    userMessageIds: ["${mid}"],
    goals: [{
      title: "Hello note added",
      quote: "Add a hello note to the project",
      userMessageId: "${mid}",
      proof: { kind: "report" },
    }],
    allowedCommands: [],
    ...extra,
  },
  save: { taskId: "taskId" },
});

const startWorker = {
  on: "started\\. Its goals",
  calls: [
    { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", goalId: "tasks.0.goals.0.id" } },
    {
      tool: "start_worker",
      args: {
        taskId: "${taskId}",
        goalIds: ["${goalId}"],
        tool: "claude-code",
        name: "hello-worker",
        instruction: "run the checks and write the note",
      },
    },
  ],
  reply: "Started an agent.",
};

const decide = (overrides: Record<string, unknown> = {}) => ({
  tool: "record_decision",
  args: {
    taskId: "${taskId}",
    text: "Use the new endpoint",
    quote: QUOTE,
    userMessageId: "${mid}",
    ...overrides,
  },
});

interface Question { prompt: string; kind: "text" | "single_select" | "multi_select"; options?: string[] }

function script(sinkDir: string, lead: unknown[], questions: Question[] = []): Record<string, unknown> {
  return {
    lead,
    worker: {
      sinkDir,
      onPrompt: [{
        on: "run the checks",
        actions: [
          { write: { path: "hello.txt", content: "hello\n" } },
          ...questions.map((question) => ({ question })),
        ],
        reply: "Checks done: hello written.",
      }],
    },
  };
}

const cleanups: Array<() => void | Promise<void>> = [];
afterEach(async () => {
  for (const c of cleanups.splice(0).reverse()) await c();
});

interface Rig { env: TestEnv; sink: string; projectId: string }

async function boot(lead: unknown[], questions: Question[] = []): Promise<Rig> {
  const sink = mkdtempSync(join(tmpdir(), "antgrid-lead-decisions-"));
  const scriptPath = join(sink, "script.json");
  writeFileSync(scriptPath, JSON.stringify(script(sink, lead, questions)));
  const env = await setupTestEnv({
    fixtureName: "basic",
    env: { ANTGRID_TEST_LEAD_SCRIPT: scriptPath, ANTGRID_EVAL_SINK: join(sink, "sink.txt") },
    prepareProject: initDevelopmentRepo,
  });
  cleanups.push(async () => {
    await env.teardown();
    try { rmSync(sink, { recursive: true, force: true }); } catch { /* handles on Windows */ }
  });
  return { env, sink, projectId: env.projectId };
}

async function openLead(r: Rig): Promise<void> {
  expect((await leadRequest(r.env.app, r.projectId, { kind: "open", tool: "claude-code" })).ok).toBe(true);
  await waitLeadState(r.env.app, (s) => s.lead?.status === "running");
}

/** Says `text`, starts the draft it produces, and returns the worker's session id. */
async function startTask(r: Rig, text: string): Promise<{ taskId: string; workerId: string }> {
  expect((await leadRequest(r.env.app, r.projectId, { kind: "say", text })).ok).toBe(true);
  const drafted = await waitLeadState(r.env.app, (s) => s.tasks.some((t: any) => t.state === "draft"));
  const taskId = drafted.tasks.find((t: any) => t.state === "draft").id as string;
  expect((await leadRequest(r.env.app, r.projectId, { kind: "start_task", taskId })).ok).toBe(true);
  const withWorker = await waitLeadState(r.env.app, (s) => s.workers.length > 0, 40_000);
  return { taskId, workerId: withWorker.workers[0].sessionId as string };
}

const calls = (r: Rig) => readSink(r.sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
const workerLog = (r: Rig, workerId: string) => readSink(r.sink, `worker-${workerId}.log`) as string;
const liveDecisions = (s: any, taskId: string) =>
  s.decisions.filter((d: any) => d.taskId === taskId && d.state === "live");

describe("lead: decisions", () => {
  const decidedOnMessage = [
    {
      on: `${MESSAGE_ID}[\\s\\S]*Add a hello note`,
      capture: { mid: 1 },
      calls: [createHello(), decide()],
      reply: "Proposed a task and kept the choice.",
    },
    startWorker,
  ];

  test("a decision recorded from the user's words is live on the task and reaches its agent inside the instruction fence", async () => {
    const r = await boot(decidedOnMessage);
    await openLead(r);
    const { taskId, workerId } = await startTask(r, USER_TEXT);

    const state = await waitLeadState(r.env.app, (s) => liveDecisions(s, taskId).length === 1);
    expect(liveDecisions(state, taskId)[0].quote).toBe(QUOTE);
    expect(calls(r).find((c) => c.tool === "record_decision")!.result.ok).toBe(true);

    // The goal quotes other words of the same message, so only the decisions block can carry this line.
    const line = `- "${QUOTE}"`;
    const log = await waitSink<string>(r.sink, `worker-${workerId}.log`, (t) => t.includes(line), 40_000);
    const open = log.indexOf(fenceOpen("INSTRUCTION"));
    const close = log.indexOf(fenceClose("INSTRUCTION"), open);
    const header = log.indexOf("Decisions the user made, in their words.");
    expect(open).toBeGreaterThanOrEqual(0);
    expect(header).toBeGreaterThan(open);
    expect(log.indexOf(line)).toBeGreaterThan(header);
    expect(log.indexOf(line)).toBeLessThan(close);
  }, 120_000);

  test("undoing a decision tells the agent once, under 'No longer in force', and the state shows it undone", async () => {
    const r = await boot(decidedOnMessage);
    await openLead(r);
    const { taskId, workerId } = await startTask(r, USER_TEXT);
    const live = await waitLeadState(r.env.app, (s) => liveDecisions(s, taskId).length === 1);
    await waitSink<string>(r.sink, `worker-${workerId}.log`, (t) => t.includes(QUOTE), 40_000);
    const decisionId = liveDecisions(live, taskId)[0].id as string;

    expect((await leadRequest(r.env.app, r.projectId, { kind: "undo_decision", decisionId })).ok).toBe(true);
    const undone = await waitLeadState(r.env.app, (s) => s.decisions.some((d: any) => d.id === decisionId && d.state === "undone"));
    expect(liveDecisions(undone, taskId)).toHaveLength(0);

    const log = await waitSink<string>(r.sink, `worker-${workerId}.log`, (t) => t.includes("No longer in force"), 40_000);
    await Bun.sleep(1_500);
    const after = workerLog(r, workerId);
    expect(after.split("No longer in force")).toHaveLength(2);
    expect(after.slice(after.indexOf("No longer in force"))).toContain(`"${QUOTE}"`);
    expect(log).toContain("There are no decisions for this task now.");
  }, 120_000);

  test("a quote that is not in the message, and a decision text unrelated to its quote, are refused and nothing is stored", async () => {
    const r = await boot([
      {
        on: `${MESSAGE_ID}[\\s\\S]*Add a hello note`,
        capture: { mid: 1 },
        calls: [
          createHello(),
          decide({ quote: "Always use the legacy endpoint" }),
          decide({ text: "Zebra giraffe parade" }),
        ],
        reply: "Tried twice.",
      },
    ]);
    await openLead(r);
    expect((await leadRequest(r.env.app, r.projectId, { kind: "say", text: USER_TEXT })).ok).toBe(true);
    await waitLeadState(r.env.app, (s) => s.tasks.some((t: any) => t.state === "draft"));
    const attempts = (await waitSink<any[]>(r.sink, "lead-calls.jsonl", (l) => l.filter((c) => c.tool === "record_decision").length === 2))
      .filter((c) => c.tool === "record_decision");
    expect(attempts.map((a) => [a.result.ok, a.result.error?.code])).toEqual([
      [false, "QUOTE_NOT_FOUND"],
      [false, "QUOTE_NOT_FOUND"],
    ]);
    // Both share a code; the reasons tell the missing quote from the ungrounded text.
    expect(attempts[0].result.error.message).toContain("That quote is not in the user's message");
    expect(attempts[1].result.error.message).toContain("The decision must be in the user's words");
    const state = await waitLeadState(r.env.app, (s) => s.tasks.length > 0);
    expect(state.decisions).toEqual([]);
  }, 90_000);

  test("a choice the user makes on an agent's question card is recorded as a decision from the answer's message id", async () => {
    const r = await boot(
      [
        {
          on: `${MESSAGE_ID}[\\s\\S]*Add a hello note`,
          capture: { mid: 1 },
          calls: [createHello()],
          reply: "Proposed a task.",
        },
        startWorker,
        {
          on: "answered its agent's question on the card \\(message ([0-9a-f-]{36})\\)",
          capture: { answerId: 1 },
          calls: [
            { tool: "get_state", args: {}, save: { taskId: "tasks.0.id" } },
            {
              tool: "record_decision",
              args: { taskId: "${taskId}", text: "Remove the old endpoint", quote: "Remove it", userMessageId: "${answerId}" },
            },
          ],
          reply: "Recorded the choice.",
        },
      ],
      [{ prompt: "Which endpoint should stay?", kind: "single_select", options: ["Keep the old endpoint", "Remove it"] }],
    );
    await openLead(r);
    const { taskId } = await startTask(r, "Add a hello note to the project.");

    // The scripted Lead ends its turn without answering, so the card reaches the user.
    const raised = await waitLeadState(
      r.env.app,
      (s) => s.needsYou.some((n: any) => n.kind === "worker_question" && n.resolvedAt === undefined && n.waitsOn === "user"),
      40_000,
    );
    const card = raised.needsYou.find((n: any) => n.kind === "worker_question" && n.resolvedAt === undefined);
    expect((await leadRequest(r.env.app, r.projectId, {
      kind: "answer_needs_you", needsYouId: card.id, choice: "answer", optionIds: ["1"],
    })).ok).toBe(true);

    const state = await waitLeadState(r.env.app, (s) => liveDecisions(s, taskId).length === 1, 40_000);
    expect(liveDecisions(state, taskId)[0].quote).toBe("Remove it");
    const recorded = calls(r).find((c) => c.tool === "record_decision")!;
    expect(recorded.result.ok).toBe(true);
    const answers = state.userMessages.filter((m: any) => m.via === "answer" && m.taskId === taskId);
    expect(answers).toHaveLength(1);
    expect(recorded.args.userMessageId).toBe(answers[0].id);
  }, 120_000);

  test("undo_decision is not a lead tool", async () => {
    const r = await boot([]);
    await openLead(r);
    const env = await waitSink<any[]>(r.sink, "lead-env.jsonl", (l) => l.length >= 1);
    const { terminalId, secret, port } = env[0];
    const refused = await postLeadToolAs(r.env.abDir, terminalId, secret, "undo_decision", { decisionId: "x" }, port);
    expect(refused.body.ok).toBe(false);
    expect(refused.body.error.code).toBe("INVALID_ARGUMENT");
    expect(refused.body.error.message).toContain("There is no tool undo_decision");
  }, 60_000);
});
