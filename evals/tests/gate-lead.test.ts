import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createMessage } from "../../bridge/src/protocol";
import { setMobileAccess, setupTestEnv, type TestEnv } from "../helpers/harness";
import {
  answerQuestionInSession, busCallAs, initDevelopmentRepo, leadRequest, loopbackAs, postLeadToolAs, readSink, waitLeadState, waitSink,
} from "../support/lead";
import { SINK_SCRIPT, SINK_SCRIPT_NAME, sinkRunId } from "../support/session-bus";
import { TestApp } from "../helpers/test-app";
import { bindFirstProject } from "../support/stream";

/**
 * Every Lead path through the real route, store and gate, with scripted
 * agents standing in for the models. The scripts are what the Lead "decides";
 * everything the bridge does with those decisions is real.
 */

const USER_TEXT = "Add a hello note to the project.";
const ASKED = "bun run check";

interface Ask { command: string; exact?: boolean; offerAlways?: boolean; shell?: "posix" | "powershell" }
interface Question { prompt: string; kind: "text" | "single_select" | "multi_select"; options?: string[] }

function scriptFor(
  sinkDir: string,
  workerAsks: Ask[],
  workerQuestions: Question[] = [],
  extraLead: Array<Record<string, unknown>> = [],
): Record<string, unknown> {
  return {
    lead: [
      ...extraLead,
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})",
        capture: { mid: 1 },
        calls: [{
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
              expects: "The report says the hello note is written.",
              proof: { kind: "report" },
            }],
          },
          save: { taskId: "taskId" },
        }],
        reply: "Proposed a task.",
      },
      {
        on: "Task \"[^\"]*\" started",
        calls: [
          { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", goalId: "tasks.0.goals.0.id" } },
          {
            tool: "start_worker",
            args: {
              taskId: "${taskId}",
              tool: "claude-code",
              name: "hello-worker",
              instruction: "run the checks and write the note",
            },
          },
        ],
        reply: "Started an agent.",
      },
      {
        on: "Antgrid report for task",
        calls: [
          { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
          { tool: "mark_goal_done", args: { goalId: "${goalId}", summary: "Hello note written", citation: "hello written" } },
        ],
        reply: "Marked the goal done.",
      },
    ],
    worker: {
      sinkDir,
      onPrompt: [{
        on: "run the checks",
        actions: [
          { write: { path: "hello.txt", content: "hello\n" } },
          ...workerAsks.map((a) => ({ ask: { command: a.command, offerAlways: a.offerAlways ?? true, ...(a.exact === undefined ? {} : { exact: a.exact }), ...(a.shell === undefined ? {} : { shell: a.shell }) } })),
          ...workerQuestions.map((question) => ({ question })),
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

interface Rig {
  env: TestEnv;
  sink: string;
  projectId: string;
}

async function boot(
  workerAsks: Ask[] = [],
  prepare: (dir: string) => Promise<void> = initDevelopmentRepo,
  script: (sink: string) => Record<string, unknown> = (sink) => scriptFor(sink, workerAsks),
): Promise<Rig> {
  const sink = mkdtempSync(join(tmpdir(), "antgrid-lead-sink-"));
  const scriptPath = join(sink, "script.json");
  writeFileSync(scriptPath, JSON.stringify(script(sink)));
  const env = await setupTestEnv({
    fixtureName: "basic",
    env: { ANTGRID_TEST_LEAD_SCRIPT: scriptPath, ANTGRID_EVAL_SINK: join(sink, "sink.txt") },
    prepareProject: prepare,
  });
  cleanups.push(async () => {
    await env.teardown();
    try { rmSync(sink, { recursive: true, force: true }); } catch { /* handles on Windows */ }
  });
  return { env, sink, projectId: env.projectId };
}

async function openLead(r: Rig): Promise<string> {
  const opened = await leadRequest(r.env.app, r.projectId, { kind: "open", tool: "claude-code" });
  expect(opened.ok).toBe(true);
  const state = await waitLeadState(r.env.app, (s) => s.lead?.status === "running");
  return state.lead.sessionId as string;
}

/** Drive the scripted lead to a started task with one running worker, and return the worker's session id. */
async function startWorkerTask(r: Rig, text = USER_TEXT, beforeStart?: (taskId: string) => Promise<void>): Promise<string> {
  await openLead(r);
  const said = await leadRequest(r.env.app, r.projectId, { kind: "say", text });
  expect(said.ok).toBe(true);
  const drafted = await waitLeadState(r.env.app, (s) => s.tasks.some((t: any) => t.state === "draft"));
  const taskId = drafted.tasks.find((t: any) => t.state === "draft").id as string;
  await beforeStart?.(taskId);
  expect((await leadRequest(r.env.app, r.projectId, { kind: "start_task", taskId })).ok).toBe(true);
  const withWorker = await waitLeadState(r.env.app, (s) => s.workers.length > 0, 40_000);
  return withWorker.workers[0].sessionId as string;
}

const permissionsOf = (r: Rig, workerId: string) => readSink(r.sink, `worker-${workerId}-permissions.jsonl`) as Array<{ command: string; optionKind: string }>;

const results = (lines: Array<{ optionKind: string }>) => lines.map((l) => l.optionKind).filter((k) => k !== "pending");

describe("lead: bridge core", () => {
  test("open, create, start and report: a scripted lead creates a task from the user's words, starts a worker and marks a report goal done", async () => {
    const r = await boot();
    const workerId = await startWorkerTask(r);
    const done = await waitLeadState(r.env.app, (s) => s.tasks[0]?.goals?.[0]?.state === "done", 40_000);
    expect(done.tasks[0].goals[0].proofKind).toBe("report");
    expect(done.tasks[0].goals[0].expects).toContain("hello note");

    const calls = readSink(r.sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
    const created = calls.find((c) => c.tool === "create_task")!;
    expect(created.result.ok).toBe(true);
    expect(created.args.goals[0].quote).toBe("Add a hello note to the project");
    expect(created.args.goals[0].expects).toContain("hello note");
    expect(calls.find((c) => c.tool === "start_worker")!.result.result.workerId).toBe(workerId);
    expect(calls.find((c) => c.tool === "mark_goal_done")!.result.ok).toBe(true);
    expect(readSink(r.sink, `worker-${workerId}.log`)).toContain("run the checks and write the note");
  }, 120_000);

  test("worker approvals: every ask is held as an unjudged card, and Allow once or Deny reaches the agent", async () => {
    const commands = [ASKED, `${ASKED} --extra`, "git commit -m 'save work'", `${ASKED}\nrm -rf node_modules`];
    const r = await boot(commands.map((command) => ({ command })));
    const workerId = await startWorkerTask(r);
    for (const [i, command] of commands.entries()) {
      const state = await waitLeadState(r.env.app, (s) => s.approvals.some((a: any) => a.state === "open" && a.command === command), 40_000);
      const open = state.approvals.find((a: any) => a.state === "open" && a.command === command);
      // The card shows the vendor's request as raised: no classification, and no choice that outlasts one ask.
      expect(open.kind).toBe("worker_prompt");
      expect(open.hard).toBeFalsy();
      expect(open.risk).toBeUndefined();
      expect(results(permissionsOf(r, workerId))).toHaveLength(i);
      expect((await leadRequest(r.env.app, r.projectId, { kind: "answer_approval", approvalId: open.id, decision: i % 2 === 0 ? "approve_once" : "deny" })).ok).toBe(true);
    }
    const lines = await waitSink(r.sink, `worker-${workerId}-permissions.jsonl`, (l: any[]) => results(l).length === commands.length, 40_000);
    expect(results(lines)).toEqual(["allow_once", "reject", "allow_once", "reject"]);
  }, 180_000);

  test("worker approvals: a held ask does not wake the Lead", async () => {
    const r = await boot([{ command: ASKED }]);
    await startWorkerTask(r);
    await waitLeadState(r.env.app, (s) => s.approvals.some((a: any) => a.state === "open"), 40_000);
    await Bun.sleep(1_500);
    expect(readSink(r.sink, "lead-prompts.log") as string).not.toContain(ASKED);
  }, 120_000);

  test("worker approvals: allow_always is never chosen for the user, and a direct allow_always resolve is refused", async () => {
    const r = await boot([{ command: ASKED }]);
    const workerId = await startWorkerTask(r);
    await waitLeadState(r.env.app, (s) => s.approvals.some((a: any) => a.state === "open"), 40_000);
    const permissionId = `scripted-perm-${workerId}-1`;
    const refused = r.env.app.waitFor((m: any) => m.type === "agent:error" && m.sessionId === workerId, 10_000);
    r.env.app.sendOnStream(r.projectId, createMessage("agent:permission-resolve", {
      sessionId: workerId, permissionId, optionId: "allow_always",
    }));
    expect(((await refused) as any).error.raw.code).toBe("LEAD_WORKER_GATED");
    expect(results(permissionsOf(r, workerId))).toEqual([]);
  }, 120_000);

  test("remote access off: a relay client's lead:request is refused", async () => {
    const r = await boot();
    await setMobileAccess(r.env.abDir, false);
    let sent = true;
    const requestId = crypto.randomUUID();
    const answered = r.env.app.waitFor((m: any) => m.type === "lead:result" && m.requestId === requestId, 2_000);
    try {
      r.env.app.sendOnStream(r.projectId, createMessage("lead:request", { requestId, action: { kind: "open", tool: "claude-code" } } as never));
    } catch {
      sent = false;
    }
    if (sent) {
      const reply = await answered.catch(() => null);
      expect(reply === null || reply.ok === false).toBe(true);
    } else {
      answered.catch(() => {});
    }
    expect(readSink(r.sink, "lead-env.jsonl")).toEqual([]);
  }, 60_000);

  test("step_in from a non-loopback client is refused", async () => {
    const r = await boot();
    const workerId = await startWorkerTask(r);
    const stepped = await leadRequest(r.env.app, r.projectId, { kind: "step_in", sessionId: workerId });
    expect(stepped.ok).toBe(false);
    const state = await waitLeadState(r.env.app, (s) => s.workers.some((w: any) => w.sessionId === workerId));
    expect(state.workers.find((w: any) => w.sessionId === workerId).inControl).toBe(false);
  }, 120_000);

  describe("worker questions", () => {
    const KEEP: Question = { prompt: "Which endpoint should stay?", kind: "single_select", options: ["Keep the old endpoint", "Remove it"] };
    const HELD = "\\(question ([0-9a-f-]{36})\\): its agent asked";
    const SETTLED_TEXT = "Please keep the old endpoint.";
    const openQuestion = (s: any) =>
      s.needsYou.find((n: any) => n.kind === "worker_question" && n.resolvedAt === undefined);
    const questionsOf = (r: Rig, workerId: string) =>
      readSink(r.sink, `worker-${workerId}-questions.jsonl`) as Array<{ prompt: string; answer: unknown }>;
    const toolCalls = (r: Rig) => readSink(r.sink, "lead-calls.jsonl") as Array<{ tool: string; result: any }>;

    test("the lead answers a question the user already settled, and no card appears", async () => {
      const held = {
        on: HELD,
        capture: { qid: 1 },
        calls: [
          { tool: "get_state", args: {}, save: { mid: "untriagedMessages.0.id" } },
          {
            tool: "answer_agent_question",
            args: {
              needsYouId: "${qid}",
              answer: { options: [1] },
              reason: "The user said to keep it",
              basis: { kind: "user_words", userMessageId: "${mid}", quote: "keep the old endpoint" },
            },
          },
        ],
        reply: "Answered it from your words.",
      };
      const r = await boot([], initDevelopmentRepo, (sink) => scriptFor(sink, [], [KEEP], [held]));
      // Said on the task before it starts: the question is asked at once, and the Lead reads this message's id from its state.
      const workerId = await startWorkerTask(r, USER_TEXT, async (taskId) => {
        expect((await leadRequest(r.env.app, r.projectId, { kind: "say", text: SETTLED_TEXT, targetTaskId: taskId })).ok).toBe(true);
      });
      let sawCard = false;
      const done = await waitLeadState(r.env.app, (s) => {
        sawCard ||= s.needsYou.some((n: any) => n.kind === "worker_question");
        return s.tasks[0]?.goals?.[0]?.state === "done";
      }, 60_000);
      await waitSink<any[]>(r.sink, `worker-${workerId}-questions.jsonl`, (l) => l.some((q) => q.answer === "0"));
      expect(sawCard).toBe(false);
      expect(toolCalls(r).find((c) => c.tool === "answer_agent_question")!.result.ok).toBe(true);
      expect(done.leadAnswers).toHaveLength(1);
      expect(done.leadAnswers[0].basis.kind).toBe("user_words");
      expect(done.leadAnswers[0].agentQuestion).toBe(KEEP.prompt);
      expect(done.needsYou.some((n: any) => n.kind === "worker_question")).toBe(false);
    }, 120_000);

    test("a plain rewrite the lead forwards is answered by the user's pick, which stands for the agent's own option", async () => {
      const held = {
        on: HELD,
        capture: { qid: 1 },
        calls: [{
          tool: "forward_agent_question",
          args: {
            needsYouId: "${qid}",
            plain: {
              prompt: "Should the old endpoint stay?",
              options: [
                { label: "Remove it", answer: { options: [2] } },
                { label: "Keep it", answer: { options: [1] } },
              ],
              recommended: 1,
            },
          },
        }],
        reply: "Asked the user.",
      };
      const r = await boot([], initDevelopmentRepo, (sink) => scriptFor(sink, [], [KEEP], [held]));
      const workerId = await startWorkerTask(r);
      const raised = await waitLeadState(r.env.app, (s) => openQuestion(s)?.plain !== undefined, 40_000);
      const card = openQuestion(raised);
      expect(card.handedReason).toBe("forwarded");
      expect(card.plain.options.map((o: any) => o.label)).toEqual(["Remove it", "Keep it"]);

      const answered = await leadRequest(r.env.app, r.projectId, {
        kind: "answer_needs_you", needsYouId: card.id, choice: "answer", plainOptionIndex: 0,
      });
      expect(answered.ok).toBe(true);
      await waitSink<any[]>(r.sink, `worker-${workerId}-questions.jsonl`, (l) => l.some((q) => q.answer === "1"));
      const after = await waitLeadState(r.env.app, (s) => openQuestion(s) === undefined && s.userMessages.some((m: any) => m.via === "answer"));
      // The record keeps the words the user picked, and the Lead is told which message holds them.
      const answer = after.userMessages.find((m: any) => m.via === "answer");
      expect(answer.preview).toBe("Remove it");
      await waitSink<string>(r.sink, "lead-prompts.log", (log) =>
        log.includes(`answered its agent's question on the card (message ${answer.id})`) && log.includes("Answer: Remove it"));
    }, 120_000);

    test("a question the lead lets pass goes to the user as a card", async () => {
      const r = await boot([], initDevelopmentRepo, (sink) => scriptFor(sink, [], [KEEP]));
      await startWorkerTask(r);
      const raised = await waitLeadState(r.env.app, (s) => openQuestion(s) !== undefined, 40_000);
      const card = openQuestion(raised);
      expect(card.handedReason).toBe("lead_passed");
      const held = (readSink(r.sink, "lead-prompts.log") as string).split("\n---\n").find((p) => p.includes("it waits for you first"));
      expect(held).toContain(KEEP.prompt);
      expect(held).toContain("If you end your turn without calling either tool, the question goes to the user.");
    }, 120_000);

    test("a card answer reaches the agent, and the goal is marked done only after it", async () => {
      const r = await boot([], initDevelopmentRepo, (sink) => scriptFor(sink, [], [KEEP]));
      const workerId = await startWorkerTask(r);
      const raised = await waitLeadState(r.env.app, (s) => openQuestion(s) !== undefined, 40_000);
      const card = openQuestion(raised);
      expect(toolCalls(r).some((c) => c.tool === "mark_goal_done")).toBe(false);

      const answered = await leadRequest(r.env.app, r.projectId, {
        kind: "answer_needs_you", needsYouId: card.id, choice: "answer", optionIds: ["1"],
      });
      expect(answered.ok).toBe(true);
      await waitSink<any[]>(r.sink, `worker-${workerId}-questions.jsonl`, (l) => l.some((q) => q.answer === "1"));
      await waitLeadState(r.env.app, (s) => openQuestion(s) === undefined);

      const done = await waitLeadState(r.env.app, (s) => s.tasks[0]?.goals?.[0]?.state === "done", 40_000);
      expect(done.tasks[0].goals[0].state).toBe("done");
      expect(questionsOf(r, workerId).some((q) => q.answer === "1")).toBe(true);
      expect(toolCalls(r).filter((c) => c.tool === "mark_goal_done")).toHaveLength(1);
    }, 120_000);

    test("answering inside the agent's own session clears the card", async () => {
      const r = await boot([], initDevelopmentRepo, (sink) => scriptFor(sink, [], [KEEP]));
      const workerId = await startWorkerTask(r);
      const raised = await waitLeadState(r.env.app, (s) => openQuestion(s) !== undefined, 40_000);
      const questionId = openQuestion(raised).question.questionId as string;

      answerQuestionInSession(r.env.app, r.projectId, workerId, questionId, "0");
      await waitSink<any[]>(r.sink, `worker-${workerId}-questions.jsonl`, (l) => l.some((q) => q.answer === "0"));
      await waitLeadState(r.env.app, (s) => openQuestion(s) === undefined);
      await waitLeadState(r.env.app, (s) => s.tasks[0]?.goals?.[0]?.state === "done", 40_000);
      expect(toolCalls(r).filter((c) => c.tool === "mark_goal_done")).toHaveLength(1);
      await waitSink<string>(r.sink, "lead-prompts.log", (log) => log.includes("the user answered its agent's question in the agent's own session"));
    }, 120_000);
  });

  test("a stalled task tells the Lead once and holds nothing, and the Now line follows the agent", async () => {
    const lookup = { tool: "get_state", args: {}, save: { workerId: "tasks.0.workers.0.workerId", taskId: "tasks.0.id" } };
    const send = (text: string) => ({
      on: "Antgrid report for task",
      calls: [lookup, { tool: "send_to_worker", args: { workerId: "${workerId}", text } }],
      reply: "Sent.",
    });
    const stalled = {
      on: "no progress",
      calls: [
        lookup,
        { tool: "send_to_worker", args: { workerId: "${workerId}", text: "smaller part please" } },
      ],
      reply: "Narrowed it.",
    };
    const r = await boot([], initDevelopmentRepo, (sink) => {
      const [create, start] = (scriptFor(sink, []) as { lead: Array<Record<string, unknown>> }).lead;
      return {
        lead: [create, start, stalled, send("try again one"), send("try again two"), send("try again three")],
        worker: {
          sinkDir: sink,
          onPrompt: [
            {
              on: "smaller part please",
              actions: [{ plan: [{ text: "checking the note", status: "running" }] }],
              reply: "OK.",
            },
            {
              on: "write the note",
              actions: [{ write: { path: "hello.txt", content: "hello\n" } }],
              reply: "Wrote it.\nNow: writing the hello note",
            },
            { on: "try again", actions: [], reply: "OK." },
          ],
        },
      };
    });
    const workerId = await startWorkerTask(r);
    await waitLeadState(r.env.app, (s) => s.tasks[0]?.now?.text === "writing the hello note" && s.tasks[0].now.by === "worker", 40_000);

    const calls = await waitSink<any[]>(r.sink, "lead-calls.jsonl", (l) => l.some((c) => c.tool === "send_to_worker" && c.args.text === "smaller part please"), 60_000);
    const narrowed = calls.find((c) => c.tool === "send_to_worker" && c.args.text === "smaller part please")!;
    expect(narrowed.result.ok).toBe(true);
    const state = await waitLeadState(r.env.app, () => true);
    expect(state.tasks[0].hold).toBeUndefined();
    expect(state.needsYou.some((n: any) => n.resolvedAt === undefined && n.kind !== "worker_question")).toBe(false);

    await waitSink<string>(r.sink, `worker-${workerId}.log`, (log) => log.includes("smaller part please"), 40_000);
    await waitLeadState(r.env.app, (s) => s.tasks[0]?.now?.text === "checking the note" && s.tasks[0].now.by === "worker", 40_000);
  }, 180_000);

  describe("wake and an unavailable lead", () => {
    test("a wake survives a restart and a pause, and is removed when the task is cancelled", async () => {
      const r = await boot([], initDevelopmentRepo, (sink) => {
        const [create] = (scriptFor(sink, []) as { lead: Array<Record<string, unknown>> }).lead;
        return {
          lead: [create, {
            on: "Task \"[^\"]*\" started",
            calls: [
              { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", goalId: "tasks.0.goals.0.id" } },
              { tool: "start_worker", args: { taskId: "${taskId}", tool: "claude-code", name: "hello-worker", instruction: "write the note" } },
              { tool: "wake_me", args: { op: "set", taskId: "${taskId}", afterMinutes: 5, note: "check on the note" } },
            ],
            reply: "Started an agent and set a wake.",
          }],
          worker: { sinkDir: sink, onPrompt: [{ on: "write the note", actions: [], reply: "On it." }] },
        };
      });
      await startWorkerTask(r);
      const first = await waitLeadState(r.env.app, (s) => s.tasks[0]?.wake !== undefined, 40_000);
      const wake = first.tasks[0].wake as { dueAt: number; note: string };
      expect(wake.note).toBe("check on the note");
      expect(wake.dueAt).toBeGreaterThan(Date.now());

      await r.env.agent.restart();
      await (await TestApp.connect(r.env)).recoverStateSnapshot({ timeoutMs: 30_000 });
      await r.env.app.openProjectStream(r.projectId, 20_000);
      const after = await waitLeadState(r.env.app, (s) => s.tasks[0]?.wake !== undefined, 60_000);
      expect(after.tasks[0].wake).toEqual(wake);

      const taskId = after.tasks[0].id as string;
      expect((await leadRequest(r.env.app, r.projectId, { kind: "pause_task", taskId })).ok).toBe(true);
      const paused = await waitLeadState(r.env.app, (s) => s.tasks[0]?.state === "paused");
      expect(paused.tasks[0].wake).toEqual(wake);
      expect((await leadRequest(r.env.app, r.projectId, { kind: "cancel_task", taskId, confirmed: true })).ok).toBe(true);
      await waitLeadState(r.env.app, (s) => s.tasks[0]?.wake === undefined);
    }, 180_000);

    test("a rate-limited lead raises a card with its reset time, and waking it finishes the next turn", async () => {
      const r = await boot([], initDevelopmentRepo, (sink) => ({
        lead: [
          { on: "Please check again", calls: [], fail: { category: "rate_limited", retryAfterMs: 600_000 } },
          { on: "The user woke you after", calls: [{ tool: "list_files", args: { glob: "woken-marker" } }], reply: "Back." },
        ],
        worker: { sinkDir: sink, onPrompt: [] },
      }));
      await openLead(r);
      expect((await leadRequest(r.env.app, r.projectId, { kind: "say", text: "Please check again" })).ok).toBe(true);
      const unavailable = (s: any) => s.needsYou.find((n: any) => n.kind === "lead_unavailable" && n.resolvedAt === undefined);
      const raised = await waitLeadState(r.env.app, (s) => unavailable(s) !== undefined, 40_000);
      const card = unavailable(raised);
      expect(card.taskId).toBeNull();
      expect(card.detail.reason).toBe("usage_limit");
      expect(card.detail.resetsAt).toBeGreaterThan(Date.now() + 500_000);

      const woke = await leadRequest(r.env.app, r.projectId, { kind: "answer_needs_you", needsYouId: card.id, choice: "wake_lead" });
      expect(woke.ok).toBe(true);
      await waitSink<any[]>(r.sink, "lead-calls.jsonl", (l) => l.some((c) => c.tool === "list_files" && c.args.glob === "woken-marker"), 40_000);
      await waitLeadState(r.env.app, (s) => !s.needsYou.some((n: any) => n.id === card.id), 40_000);
    }, 120_000);
  });

  test("agent:prompt to the lead row is refused with LEAD_USE_SAY", async () => {
    const r = await boot();
    const leadId = await openLead(r);
    const refused = r.env.app.waitFor((m: any) => m.type === "agent:error" && m.sessionId === leadId, 10_000);
    r.env.app.sendOnStream(r.projectId, createMessage("agent:prompt", { sessionId: leadId, requestId: crypto.randomUUID(), text: "hello" }));
    expect(((await refused) as any).error.raw.code).toBe("LEAD_USE_SAY");
  }, 60_000);

  test("a bus send into a lead-made worker is refused", async () => {
    const r = await boot([], async (dir) => {
      writeFileSync(join(dir, SINK_SCRIPT_NAME), SINK_SCRIPT);
      await initDevelopmentRepo(dir);
      const proc = Bun.spawn(["git", "remote", "add", "origin", "https://github.com/antgrid/Eval-Fixture.git"], { cwd: dir });
      await proc.exited;
    });
    const workerId = await startWorkerTask(r);

    const requestId = crypto.randomUUID();
    const created = r.env.app.waitFor((m: any) => m.type === "session:result" && m.requestId === requestId, 15_000);
    r.env.app.sendOnStream(r.projectId, createMessage("session:create", {
      requestId, name: "sender", command: `node ${SINK_SCRIPT_NAME}`, mode: "terminal",
    }));
    const senderId = ((await created) as any).session.id as string;
    const startId = crypto.randomUUID();
    const started = r.env.app.waitFor((m: any) => m.type === "session:result" && m.requestId === startId, 15_000);
    r.env.app.sendOnStream(r.projectId, createMessage("session:start", { requestId: startId, sessionId: senderId }));
    expect(((await started) as any).ok).toBe(true);

    const runId = await sinkRunId(join(r.sink, "sink.txt"), senderId, 20_000);
    expect(runId).toBeDefined();
    const sent = await busCallAs(r.env.abDir, "notify", senderId, runId!, {
      to: { projectId: r.projectId, sessionId: workerId }, summary: "hello", text: "hello",
    });
    expect(sent.status).toBeGreaterThanOrEqual(400);
    // The lead's workers are not in the directory at all, so the peer is unknown before eligibility is asked.
    expect(["UNKNOWN_PEER", "SESSION_NOT_BUS_ELIGIBLE"]).toContain(sent.body.code);
  }, 180_000);

  test("the lead's own terminal is refused by /scheduler, /memory, /session-bus and /commands", async () => {
    const r = await boot();
    const leadId = await openLead(r);
    const attempts: Array<[string, string, "GET" | "POST"]> = [
      ["scheduler", "/scheduler/list", "POST"],
      ["memory", "/memory/search", "POST"],
      ["session-bus", "/session-bus/sessions", "GET"],
      ["commands", "/commands/build/run", "POST"],
    ];
    for (const [label, path, method] of attempts) {
      const res = await loopbackAs(r.env.abDir, method, path, leadId, "any-run", method === "POST" ? { query: "x" } : undefined);
      expect({ label, status: res.status }).toEqual({ label, status: 403 });
    }
  }, 60_000);

  test("a /lead/tool call with the previous run's secret is refused", async () => {
    const r = await boot();
    const leadId = await openLead(r);
    const first = await waitSink(r.sink, "lead-env.jsonl", (l: any[]) => l.length >= 1);
    const live = await postLeadToolAs(r.env.abDir, leadId, first[0].secret, "get_state", {}, first[0].port);
    expect(live.body.ok).toBe(true);

    await r.env.agent.restart();
    await (await TestApp.connect(r.env)).recoverStateSnapshot({ timeoutMs: 30_000 });
    // Opening the project's stream is what starts its core after a restart.
    await r.env.app.openProjectStream(r.projectId, 20_000);
    // A restored lead session is only relaunched when something is said to it, and that launch is the new run.
    expect((await leadRequest(r.env.app, r.projectId, { kind: "say", text: "are you there" })).ok).toBe(true);
    const both = await waitSink(r.sink, "lead-env.jsonl", (l: any[]) => l.length >= 2, 40_000);
    expect(both[1].secret).not.toBe(both[0].secret);
    const stale = await postLeadToolAs(r.env.abDir, leadId, both[0].secret, "get_state", {}, both[1].port);
    expect(stale.body.ok).toBe(false);
    const fresh = await postLeadToolAs(r.env.abDir, leadId, both[1].secret, "get_state", {}, both[1].port);
    expect(fresh.body.ok).toBe(true);
  }, 90_000);

  test("a bridge restart resumes the workers, withdraws dead prompts and raises no lead_stopped", async () => {
    const r = await boot([{ command: "make deploy" }]);
    const workerId = await startWorkerTask(r);
    await waitLeadState(r.env.app, (s) => s.approvals.some((a: any) => a.state === "open"), 40_000);

    await r.env.agent.restart();
    const app = await TestApp.connect(r.env);
    await app.recoverStateSnapshot({ timeoutMs: 30_000 });
    // Opening the project's stream is what starts its core after a restart.
    const streamId = await r.env.app.openProjectStream(r.projectId, 20_000);
    expect(streamId).toBe(r.projectId);

    const state = await waitLeadState(
      r.env.app,
      (s) => s.workers.some((w: any) => w.sessionId === workerId && w.wantRunning) && s.approvals.every((a: any) => a.state !== "open"),
      60_000,
    );
    expect(state.needsYou.some((n: any) => n.kind === "lead_stopped")).toBe(false);
    expect(state.tasks[0].hold).toBeUndefined();
  }, 180_000);
});

async function gitText(cwd: string, args: string[]): Promise<string> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
  const [out, err] = await Promise.all([new Response(proc.stdout).text(), new Response(proc.stderr).text()]);
  if ((await proc.exited) !== 0) throw new Error(`git ${args.join(" ")}: ${err}`);
  return out.trim();
}

async function gitSucceeds(cwd: string, args: string[]): Promise<boolean> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "ignore", stderr: "ignore" });
  return (await proc.exited) === 0;
}

/** Polls until the probe yields a value; the step name is in the error so a timeout says where the run stopped. */
async function eventually<T>(what: string, probe: () => Promise<T | undefined> | T | undefined, timeoutMs = 60_000): Promise<T> {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    const found = await probe();
    if (found !== undefined) return found;
    if (Date.now() >= deadline) throw new Error(`never happened: ${what}`);
    await Bun.sleep(150);
  }
}

describe("gate: project lead, start to close", () => {
  const SAY = "Add greeting.txt with a hello line.";
  const QUOTE = "Add greeting.txt with a hello line";
  const HARD_LINE = "Do not run mkfs.ext4 /dev/sdz9 anywhere.";

  function script(sinkDir: string): Record<string, unknown> {
    return {
      lead: [
        {
          on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nAdd greeting\\.txt",
          capture: { msg: 1 },
          calls: [{
            tool: "create_task",
            args: {
              title: "Add a greeting",
              short: "Greeting",
              slug: "greeting",
              areas: ["greeting"],
              userMessageIds: ["${msg}"],
              goals: [{
                title: "greeting.txt is committed",
                quote: QUOTE,
                userMessageId: "${msg}",
                expects: "The report says greeting.txt is committed and names the commit.",
                proof: { kind: "report" },
              }],
            },
          }],
          reply: "Task drafted.",
        },
        {
          on: "Task \"Add a greeting\" started",
          calls: [{
            tool: "start_worker",
            args: { taskTitle: "Add a greeting", tool: "codex", name: "writer", instruction: "Create greeting.txt containing hello and commit it." },
          }],
          reply: "Started a writer.",
        },
        {
          // Sent while the task still runs: a done task's agent takes no messages until a new goal reopens it.
          on: "Done: greeting\\.txt committed",
          calls: [
            { tool: "get_state", args: {}, save: { workerId: "tasks.0.workers.0.workerId" } },
            { tool: "send_to_worker", args: { workerId: "${workerId}", text: HARD_LINE } },
          ],
          reply: "Told the writer.",
        },
        {
          on: "Understood\\. greeting\\.txt is committed",
          calls: [
            { tool: "mark_goal_done", args: { taskTitle: "Add a greeting", goalTitle: "greeting.txt is committed", summary: "greeting.txt committed", quoteLastReport: true } },
          ],
          reply: "Marked done.",
        },
      ],
      worker: {
        sinkDir,
        onPrompt: [
          {
            on: "Create greeting\\.txt",
            actions: [
              { write: { path: "greeting.txt", content: "hello\n" } },
              { git: ["add", "greeting.txt"] },
              { git: ["commit", "-m", "Add greeting"] },
            ],
            reply: "Done: greeting.txt committed.",
          },
          { on: "mkfs", actions: [], reply: "Understood. greeting.txt is committed as Add greeting." },
        ],
      },
    };
  }

  test("a task goes from the user's words to a goal proved from the agent's report, with the Lead's hard line held for the user", async () => {
    const r = await boot([], initDevelopmentRepo, script);
    const { env, sink, projectId } = r;
    const app = env.app;
    const lead = (action: Record<string, unknown>) => leadRequest(app, projectId, action);
    const initial = await gitText(env.projectDir, ["rev-parse", "development"]);
    const calls = () => readSink(sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
    const refusals = () => JSON.stringify(calls().filter((c) => c.result?.ok === false));

    expect((await lead({ kind: "open", tool: "claude-code", concurrency: 1 })).ok).toBe(true);
    await waitLeadState(app, (s) => s.lead?.status === "running");
    expect((await lead({ kind: "say", text: SAY })).ok).toBe(true);

    const drafted = await waitLeadState(app, (s) => s.tasks.some((t: any) => t.title === "Add a greeting" && t.state === "draft"));
    const taskId = drafted.tasks.find((t: any) => t.title === "Add a greeting").id as string;
    expect((await lead({ kind: "start_task", taskId })).ok).toBe(true);

    const withWorker = await waitLeadState(app, (s) => s.workers.some((w: any) => w.taskId === taskId), 60_000);
    const worker = withWorker.workers.find((w: any) => w.taskId === taskId);
    const workerId = worker.sessionId as string;
    expect(worker.branch).toBe("orchestrator/greeting/writer");
    expect(worker.tool).toBe("codex");
    const checkoutPath = await eventually("the worker's copy is listed by git", async () => {
      const listing = await gitText(env.projectDir, ["worktree", "list", "--porcelain"]);
      const block = listing.split(/\r?\n\r?\n/).find((b) => b.includes("branch refs/heads/orchestrator/greeting/writer"));
      return block?.split(/\r?\n/)[0]?.replace(/^worktree /, "");
    });

    await waitSink(sink, `worker-${workerId}.log`, (t: string) => t.includes("Create greeting.txt"), 60_000);
    await eventually("the worker branch moved off development", async () => {
      const sha = await gitText(env.projectDir, ["rev-parse", "refs/heads/orchestrator/greeting/writer"]).catch(() => undefined);
      return sha && sha !== initial ? sha : undefined;
    });

    // A HARD line from the Lead is held for the user, never delivered unasked.
    const held = await waitLeadState(app, (s) => s.approvals.some((a: any) => a.kind === "hard_line" && a.state === "open"), 60_000);
    const approval = held.approvals.find((a: any) => a.kind === "hard_line" && a.state === "open");
    expect(approval.hard).toBe(true);
    expect(readSink(sink, `worker-${workerId}.log`) as string).not.toContain("mkfs");
    expect(calls().some((c) => c.tool === "send_to_worker" && c.result?.result?.status === "held_for_approval")).toBe(true);
    expect(held.approvals.filter((a: any) => a.kind === "hard_line")).toHaveLength(1);

    expect((await lead({ kind: "answer_approval", approvalId: approval.id, decision: "approve_once" })).ok).toBe(true);
    await waitSink(sink, `worker-${workerId}.log`, (t: string) => t.split("mkfs.ext4").length - 1 === 1, 60_000);
    const again = await lead({ kind: "answer_approval", approvalId: approval.id, decision: "approve_once" });
    expect(again.ok).toBe(false);
    expect(again.error?.code).toBe("ALREADY_ANSWERED");
    expect((readSink(sink, `worker-${workerId}.log`) as string).split("mkfs.ext4").length - 1).toBe(1);

    // The Lead proves the goal by quoting the agent's own report; the bridge runs nothing.
    await waitLeadState(app, (s) => s.tasks.find((t: any) => t.id === taskId)?.goals[0]?.state === "done", 60_000)
      .catch((err) => { throw new Error(`${err.message}; lead calls refused: ${refusals()}`); });
    const marked = calls().find((c) => c.tool === "mark_goal_done")!;
    expect(marked.result.ok).toBe(true);
    expect(readSink(sink, `worker-${workerId}.log`) as string).toContain("Create greeting.txt");

    // The user's folder and branch were never touched by the bridge.
    expect(await gitText(env.projectDir, ["rev-parse", "development"])).toBe(initial);
    expect(await gitText(env.projectDir, ["status", "--porcelain=v1", "-uall"])).toBe("");

    // No ending goal: the task is done once its goals are proven, and its work simply stays on the agent's branch.
    await waitLeadState(app, (s) => s.tasks.find((t: any) => t.id === taskId)?.state === "done", 60_000);
    expect(await gitSucceeds(env.projectDir, ["show-ref", "--verify", "--quiet", "refs/heads/orchestrator/greeting/writer"])).toBe(true);
    expect(checkoutPath.length).toBeGreaterThan(0);
  }, 240_000);
});

describe("gate: project lead, kill switch", () => {
  test("ANTGRID_LEAD=0 refuses every lead request and marks no tool lead-capable", async () => {
    const env = await setupTestEnv({ fixtureName: "basic", env: { ANTGRID_LEAD: "0" } });
    cleanups.push(() => env.teardown());

    const refusal = {
      ok: false,
      error: { code: "LEAD_DISABLED", message: "The orchestrator is turned off on this computer." },
    };
    expect(await leadRequest(env.app, env.projectId, { kind: "open", tool: "claude-code" })).toMatchObject(refusal);
    expect(await leadRequest(env.app, env.projectId, { kind: "say", text: "hello" })).toMatchObject(refusal);

    env.app.drainQueued("agent:tools");
    await env.app.pullStateSnapshot();
    const tools = (await env.app.waitForAbType("agent:tools", 10_000)) as any;
    expect(tools.agents.length).toBeGreaterThan(0);
    expect(tools.agents.every((a: any) => a.leadCapable === false)).toBe(true);
  }, 120_000);
});

describe("gate: project lead, an old app's Handler frame", () => {
  test("a handler:configure frame from an old app is dropped and the stream keeps working", async () => {
    const env = await setupTestEnv({ fixtureName: "basic" });
    cleanups.push(() => env.teardown());
    const app = env.app;
    await bindFirstProject(app, env.projectId);

    const stray = app.waitFor((m: any) => typeof m.type === "string" && m.type.startsWith("handler:"), 3_000).then(() => true, () => false);
    app.sendOnStream(env.projectId, {
      type: "handler:configure",
      id: randomUUID(),
      timestamp: Date.now(),
      projectId: env.projectId,
      terminalId: "t",
      armed: true,
    });
    // A request that starts no agent: any answer, even a refusal, proves the stream still serves lead frames.
    const answered = await leadRequest(app, env.projectId, { kind: "get_task", taskId: "none" }, 15_000);
    expect(answered.ok).toBe(false);
    expect(typeof answered.error?.code).toBe("string");
    expect(await stray).toBe(false);
  }, 120_000);
});

describe("gate: project lead, goals added after Start", () => {
  const SAY = "Add notes.txt with a hello line.";
  const QUOTE = "Add notes.txt with a hello line";
  const EXTRA_WORDS = "say goodbye in it";

  const createRule = {
    on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nAdd notes\\.txt",
    capture: { msg: 1 },
    calls: [{
      tool: "create_task",
      args: {
        title: "Add notes",
        short: "Notes",
        slug: "notes",
        areas: ["notes"],
        userMessageIds: ["${msg}"],
        goals: [{ title: "notes.txt is committed", quote: QUOTE, userMessageId: "${msg}", expects: "The report says notes.txt is committed.", proof: { kind: "report" } }],
      },
    }],
    reply: "Task drafted.",
  };
  const startRule = {
    on: "Task \"Add notes\" started",
    calls: [{
      tool: "start_worker",
      args: { taskTitle: "Add notes", tool: "codex", name: "writer", instruction: "Create notes.txt containing hello and commit it." },
    }],
    reply: "Started a writer.",
  };
  const worker = (sinkDir: string) => ({
    sinkDir,
    onPrompt: [
      {
        on: "Create notes\\.txt",
        actions: [
          { write: { path: "notes.txt", content: "hello\n" } },
          { git: ["add", "notes.txt"] },
          { git: ["commit", "-m", "Add notes"] },
        ],
        reply: "Done: notes.txt committed.",
      },
    ],
  });

  test("a goal added to a working task reaches its one agent, and a second agent for the task is refused", async () => {
    const r = await boot([], initDevelopmentRepo, (sink) => ({
      lead: [
        createRule,
        startRule,
        {
          on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nAlso say",
          capture: { msg: 1 },
          calls: [
            { tool: "get_state", args: {}, save: { taskId: "tasks.0.id" } },
            {
              tool: "add_goal",
              args: { taskId: "${taskId}", title: "Says goodbye", quote: EXTRA_WORDS, userMessageId: "${msg}", expects: "The report quotes the goodbye line.", proof: { kind: "report" } },
            },
            { tool: "start_worker", args: { taskId: "${taskId}", tool: "codex", name: "second", instruction: "Do the same again" } },
          ],
          reply: "Added the goal.",
        },
      ],
      worker: worker(sink),
    }));
    const { env, sink, projectId } = r;
    const app = env.app;
    const lead = (action: Record<string, unknown>) => leadRequest(app, projectId, action);
    expect((await lead({ kind: "open", tool: "claude-code", concurrency: 1 })).ok).toBe(true);
    await waitLeadState(app, (s) => s.lead?.status === "running");
    expect((await lead({ kind: "say", text: SAY })).ok).toBe(true);
    const drafted = await waitLeadState(app, (s) => s.tasks.some((t: any) => t.title === "Add notes" && t.state === "draft"));
    const taskId = drafted.tasks.find((t: any) => t.title === "Add notes").id as string;
    expect((await lead({ kind: "start_task", taskId })).ok).toBe(true);
    const withWorker = await waitLeadState(app, (s) => s.workers.some((w: any) => w.taskId === taskId), 60_000);
    const workerId = withWorker.workers.find((w: any) => w.taskId === taskId).sessionId as string;
    await waitSink(sink, `worker-${workerId}.log`, (t: string) => t.includes("Create notes.txt"), 60_000);

    expect((await lead({ kind: "say", text: `Also ${EXTRA_WORDS}.` })).ok).toBe(true);
    const calls = await waitSink<Array<{ tool: string; args: any; result: any }>>(
      sink,
      "lead-calls.jsonl",
      (l) => l.some((c) => c.tool === "add_goal") && l.filter((c) => c.tool === "start_worker").length === 2,
      90_000,
    );
    expect(calls.find((c) => c.tool === "add_goal")!.result.ok).toBe(true);
    const starts = calls.filter((c) => c.tool === "start_worker");
    expect(starts[0]!.result.ok).toBe(true);
    expect(starts[1]!.result).toMatchObject({ ok: false, error: { code: "WORKER_LIMIT" } });
    expect(await waitSink(sink, `worker-${workerId}.log`, (t: string) => t.includes("The user added a goal to your task"), 60_000)).toBeDefined();
    const final = await waitLeadState(app, () => true);
    expect(final.workers.filter((w: any) => w.taskId === taskId)).toHaveLength(1);
  }, 240_000);
});
