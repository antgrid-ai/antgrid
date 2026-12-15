import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createMessage } from "../../bridge/src/protocol";
import { setMobileAccess, setupTestEnv, type TestEnv } from "../helpers/harness";
import {
  answerQuestionInSession, busCallAs, initDevelopmentRepo, leadRequest, loopbackAs, postLeadToolAs, readSink, waitLeadNotice, waitLeadState, waitSink,
} from "../support/lead";
import { SINK_SCRIPT, SINK_SCRIPT_NAME, sinkRunId } from "../support/session-bus";
import { TestApp } from "../helpers/test-app";
import { bindFirstProject } from "../support/stream";

/**
 * Every Lead path through the real route, store and gate, with scripted
 * agents standing in for the models. The scripts are what the Lead "decides";
 * everything the bridge does with those decisions is real.
 */

const USER_TEXT = "Add a hello note to the project. You may run bun run check to check it.";
const ALLOWED = "bun run check";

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
              proof: { kind: "report" },
            }],
            allowedCommands: [{ command: ALLOWED, userMessageId: "${mid}" }],
          },
          save: { taskId: "taskId" },
        }],
        reply: "Proposed a task.",
      },
      {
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

    const calls = readSink(r.sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
    const created = calls.find((c) => c.tool === "create_task")!;
    expect(created.result.ok).toBe(true);
    expect(created.args.goals[0].quote).toBe("Add a hello note to the project");
    expect(created.args.allowedCommands[0].command).toBe(ALLOWED);
    expect(calls.find((c) => c.tool === "start_worker")!.result.result.workerId).toBe(workerId);
    expect(calls.find((c) => c.tool === "mark_goal_done")!.result.ok).toBe(true);
    expect(readSink(r.sink, `worker-${workerId}.log`)).toContain("run the checks and write the note");
  }, 120_000);

  test("worker approvals: an exact allowed command is auto-answered allow_once", async () => {
    const r = await boot([{ command: ALLOWED }]);
    const workerId = await startWorkerTask(r);
    const lines = await waitSink(r.sink, `worker-${workerId}-permissions.jsonl`, (l: any[]) => results(l).length === 1, 40_000);
    expect(lines.at(-1)).toEqual({ command: ALLOWED, optionKind: "allow_once" });
  }, 120_000);

  test("worker approvals: a superset of an allowed command is held", async () => {
    const r = await boot([{ command: `${ALLOWED} --extra` }]);
    const workerId = await startWorkerTask(r);
    const state = await waitLeadState(r.env.app, (s) => s.approvals.some((a: any) => a.state === "open"), 40_000);
    expect(state.approvals.find((a: any) => a.state === "open").command).toBe(`${ALLOWED} --extra`);
    expect(results(permissionsOf(r, workerId))).toEqual([]);
  }, 120_000);

  test("worker approvals: a multi-line command is held", async () => {
    const r = await boot([{ command: `${ALLOWED}\nrm -rf node_modules` }]);
    const workerId = await startWorkerTask(r);
    await waitLeadState(r.env.app, (s) => s.approvals.some((a: any) => a.state === "open"), 40_000);
    expect(results(permissionsOf(r, workerId))).toEqual([]);
  }, 120_000);

  test("worker approvals: allow_always is never chosen, and a direct allow_always resolve is refused", async () => {
    const r = await boot([{ command: ALLOWED }, { command: "make deploy" }]);
    const workerId = await startWorkerTask(r);
    // The first ask offered allow_always and was still answered once.
    await waitSink(r.sink, `worker-${workerId}-permissions.jsonl`, (l: any[]) => results(l).length === 1, 40_000);
    expect(results(permissionsOf(r, workerId))).toEqual(["allow_once"]);

    await waitLeadState(r.env.app, (s) => s.approvals.some((a: any) => a.state === "open"), 40_000);
    const permissionId = `scripted-perm-${workerId}-2`;
    const refused = r.env.app.waitFor((m: any) => m.type === "agent:error" && m.sessionId === workerId, 10_000);
    r.env.app.sendOnStream(r.projectId, createMessage("agent:permission-resolve", {
      sessionId: workerId, permissionId, optionId: "allow_always",
    }));
    expect(((await refused) as any).error.raw.code).toBe("LEAD_WORKER_GATED");
    expect(results(permissionsOf(r, workerId))).toEqual(["allow_once"]);
  }, 120_000);

  test("worker approvals: routine git passes and injection attempts are held", async () => {
    const held = ['git commit -m "$(id)"', "git log | sh", "git -c core.hooksPath=x commit -m 'x'"];
    const r = await boot([{ command: "git commit -m 'save work'" }, ...held.map((command) => ({ command }))]);
    const workerId = await startWorkerTask(r);
    await waitSink(r.sink, `worker-${workerId}-permissions.jsonl`, (l: any[]) => results(l).length === 1, 40_000);
    for (const command of held) {
      const state = await waitLeadState(r.env.app, (s) => s.approvals.some((a: any) => a.state === "open" && a.command === command), 40_000);
      const open = state.approvals.find((a: any) => a.state === "open" && a.command === command);
      expect((await leadRequest(r.env.app, r.projectId, { kind: "answer_approval", approvalId: open.id, decision: "deny" })).ok).toBe(true);
    }
    const lines = await waitSink(r.sink, `worker-${workerId}-permissions.jsonl`, (l: any[]) => results(l).length === 4, 40_000);
    expect(results(lines)).toEqual(["allow_once", "reject", "reject", "reject"]);
  }, 180_000);

  test("worker approvals: chains of routine git pass, other chains are held, a PowerShell ask auto-answers", async () => {
    const held = ["git status && curl x", "git status | sh"];
    const r = await boot([
      { command: "git status; git log --oneline -1" },
      { command: "git add greeting.txt && git commit -m 'save'" },
      { command: ALLOWED, shell: "powershell" },
      ...held.map((command) => ({ command })),
    ]);
    const workerId = await startWorkerTask(r);
    await waitSink(r.sink, `worker-${workerId}-permissions.jsonl`, (l: any[]) => results(l).length === 3, 40_000);
    for (const command of held) {
      const state = await waitLeadState(r.env.app, (s) => s.approvals.some((a: any) => a.state === "open" && a.command === command), 40_000);
      const open = state.approvals.find((a: any) => a.state === "open" && a.command === command);
      expect((await leadRequest(r.env.app, r.projectId, { kind: "answer_approval", approvalId: open.id, decision: "deny" })).ok).toBe(true);
    }
    const lines = await waitSink(r.sink, `worker-${workerId}-permissions.jsonl`, (l: any[]) => results(l).length === 5, 40_000);
    expect(results(lines)).toEqual(["allow_once", "allow_once", "allow_once", "reject", "reject"]);
  }, 180_000);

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

  test("a stalled task waits for change_course and the Now line follows the agent", async () => {
    const lookup = { tool: "get_state", args: {}, save: { workerId: "tasks.0.workers.0.workerId", taskId: "tasks.0.id" } };
    const send = (text: string) => ({
      on: "Antgrid report for task",
      calls: [lookup, { tool: "send_to_worker", args: { workerId: "${workerId}", text } }],
      reply: "Sent.",
    });
    const stalled = {
      on: "made no progress over the last 3 agent turns",
      calls: [
        lookup,
        { tool: "send_to_worker", args: { workerId: "${workerId}", text: "probe" } },
        { tool: "change_course", args: { taskId: "${taskId}", lever: "narrow", why: "one goal first" } },
        { tool: "send_to_worker", args: { workerId: "${workerId}", text: "smaller part please" } },
      ],
      reply: "Changed course.",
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

    const calls = await waitSink<any[]>(r.sink, "lead-calls.jsonl", (l) => l.some((c) => c.tool === "change_course"), 60_000);
    expect(calls.some((c) => c.tool === "get_state" && c.result?.result?.tasks?.[0]?.stall?.waitingForChangeOfCourse === true)).toBe(true);
    const probe = calls.find((c) => c.tool === "send_to_worker" && c.args.text === "probe")!;
    expect(probe.result.error.code).toBe("TASK_HELD");
    expect(probe.result.error.message).toContain("change_course");
    expect(calls.find((c) => c.tool === "change_course")!.result.ok).toBe(true);

    await waitSink<string>(r.sink, `worker-${workerId}.log`, (log) => log.includes("smaller part please"), 40_000);
    await waitLeadState(r.env.app, (s) => s.tasks[0]?.now?.text === "checking the note" && s.tasks[0].now.by === "worker", 40_000);
    const log = readSink(r.sink, `worker-${workerId}.log`) as string;
    expect(log).not.toContain("probe");
  }, 180_000);

  describe("wake and an unavailable lead", () => {
    test("a wake survives a restart and is removed when the task is paused", async () => {
      const r = await boot([], initDevelopmentRepo, (sink) => {
        const [create] = (scriptFor(sink, []) as { lead: Array<Record<string, unknown>> }).lead;
        return {
          lead: [create, {
            on: "started\\. Its goals",
            calls: [
              { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", goalId: "tasks.0.goals.0.id" } },
              { tool: "start_worker", args: { taskId: "${taskId}", goalIds: ["${goalId}"], tool: "claude-code", name: "hello-worker", instruction: "write the note" } },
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

/**
 * Restart recovery and Git-setting safety for the commands the Lead runs and
 * the merge it asks for. Workers run under the codex row so the pinned proof
 * shell is PowerShell on Windows and sh elsewhere; every command below is
 * written to run unchanged in both.
 */
describe("gate: lead recovery", () => {
  const LS_COMMAND = "git ls-files --error-unmatch greeting.txt";
  const SET_COMMAND = "git config core.hooksPath .evalhooks";
  const QUOTE = "Add a greeting file";

  const sayAbout = (...commands: string[]) =>
    `${QUOTE} to the project. You may run ${commands.join(" and ")} to check it.`;

  /** A Lead that proposes a command-proven goal plus the merge goal, starts one worker, proves, and asks for the merge. */
  function recoveryScript(sinkDir: string, commands: string[], extraLead: Array<Record<string, unknown>> = []): Record<string, unknown> {
    return {
      lead: [
        {
          on: "\\[Antgrid · message ([0-9a-f-]{36})",
          capture: { mid: 1 },
          calls: [{
            tool: "create_task",
            args: {
              title: "Add a greeting file",
              short: "Greeting",
              areas: ["docs"],
              userMessageIds: ["${mid}"],
              goals: [
                { title: "Greeting committed", quote: QUOTE, userMessageId: "${mid}", proof: { kind: "commands", commands } },
                { title: "Merged into development", quote: QUOTE, userMessageId: "${mid}", proof: { kind: "merge" } },
              ],
              allowedCommands: commands.map((command) => ({ command, userMessageId: "${mid}" })),
            },
          }],
          reply: "Proposed a task.",
        },
        {
          on: "started\\. Its goals",
          calls: [
            { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", goalId: "tasks.0.goals.0.id" } },
            {
              tool: "start_worker",
              args: {
                taskId: "${taskId}",
                goalIds: ["${goalId}"],
                tool: "codex",
                name: "writer",
                instruction: "write the greeting file and commit it",
              },
            },
          ],
          reply: "Started an agent.",
        },
        {
          on: "Antgrid report for task",
          calls: [
            { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
            { tool: "run_proof", args: { goalId: "${goalId}" } },
          ],
          reply: "Ran the proof.",
        },
        {
          on: "Fresh\\.",
          calls: [
            { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", goalId: "tasks.0.goals.0.id", workerId: "tasks.0.workers.0.workerId" } },
            { tool: "mark_goal_done", args: { goalId: "${goalId}", summary: "Greeting committed" } },
            { tool: "integrate", args: { taskId: "${taskId}", workerId: "${workerId}" } },
          ],
          reply: "Asked for the merge.",
        },
        {
          on: "was cut off by a restart\\. Call run_proof again",
          calls: [
            { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
            { tool: "run_proof", args: { goalId: "${goalId}" } },
          ],
          reply: "Ran the proof again.",
        },
        {
          on: "it was cut off by a restart\\. The user was asked",
          calls: [
            { tool: "get_state", args: {}, save: { taskId: "tasks.0.id" } },
            { tool: "list_files", args: { glob: "merge-cut-off-marker" } },
          ],
          reply: "Noted.",
        },
        ...extraLead,
      ],
      worker: {
        sinkDir,
        onPrompt: [{
          on: "write the greeting file",
          actions: [
            { write: { path: "greeting.txt", content: "hello\n" } },
            { git: ["add", "greeting.txt"] },
            { git: ["commit", "-m", "Add greeting"] },
            { git: ["merge", "--no-edit", "development"] },
          ],
          reply: "Committed the greeting.",
        }],
      },
    };
  }

  async function git(cwd: string, args: string[]): Promise<string> {
    const proc = Bun.spawn(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
    const [out, err] = await Promise.all([new Response(proc.stdout).text(), new Response(proc.stderr).text()]);
    if ((await proc.exited) !== 0) throw new Error(`git ${args.join(" ")}: ${err}`);
    return out.trim();
  }

  async function until<T>(what: string, probe: () => Promise<T | undefined> | T | undefined, timeoutMs = 60_000): Promise<T> {
    const deadline = Date.now() + timeoutMs;
    for (;;) {
      const found = await probe();
      if (found !== undefined) return found;
      if (Date.now() >= deadline) throw new Error(`never happened: ${what}`);
      await Bun.sleep(150);
    }
  }

  async function bootRecovery(commands: string[], extraLead: Array<Record<string, unknown>> = []): Promise<Rig> {
    return boot([], initDevelopmentRepo, (sink) => recoveryScript(sink, commands, extraLead));
  }

  /** Drive the Lead to a started task with its one worker running and return the task id. */
  async function startTask(r: Rig, text: string): Promise<string> {
    await openLead(r);
    expect((await leadRequest(r.env.app, r.projectId, { kind: "say", text })).ok).toBe(true);
    const drafted = await waitLeadState(r.env.app, (s) => s.tasks.some((t: any) => t.state === "draft"));
    const taskId = drafted.tasks.find((t: any) => t.state === "draft").id as string;
    expect((await leadRequest(r.env.app, r.projectId, { kind: "start_task", taskId })).ok).toBe(true);
    await waitLeadState(r.env.app, (s) => s.workers.length > 0, 40_000);
    return taskId;
  }

  const taskDetail = async (r: Rig, taskId: string): Promise<any> => {
    const got = await leadRequest(r.env.app, r.projectId, { kind: "get_task", taskId });
    expect(got.ok).toBe(true);
    return got.result;
  };

  /** A bridge restart as the app sees it: relaunch, reconnect, and open the project's stream, which is what starts its core. */
  async function reconnectAfterRestart(r: Rig): Promise<void> {
    await r.env.agent.restart();
    await (await TestApp.connect(r.env)).recoverStateSnapshot({ timeoutMs: 30_000 });
    await r.env.app.openProjectStream(r.projectId, 20_000);
  }

  const lockPath = (r: Rig) => join(r.env.projectDir, ".git", "index.lock");
  const openBlocked = (reason: string) => (s: any) =>
    s.needsYou.some((n: any) => n.kind === "base_blocked" && n.resolvedAt === undefined && n.detail?.reason === reason);
  const done = (taskId: string) => (s: any) => s.tasks.find((t: any) => t.id === taskId)?.state === "done";

  test("an integrate cut off by a restart becomes INTERRUPTED and Retry merges", async () => {
    const r = await bootRecovery([LS_COMMAND]);
    const initial = await git(r.env.projectDir, ["rev-parse", "development"]);
    const taskId = await startTask(r, sayAbout(LS_COMMAND));
    // Held from here so the merge waits on it instead of landing before the restart.
    writeFileSync(lockPath(r), "");
    await waitLeadState(r.env.app, (s) => s.tasks.find((t: any) => t.id === taskId)?.integration?.state === "running", 90_000);

    await r.env.agent.restart();
    rmSync(lockPath(r), { force: true });
    await (await TestApp.connect(r.env)).recoverStateSnapshot({ timeoutMs: 30_000 });
    await r.env.app.openProjectStream(r.projectId, 20_000);

    await waitLeadState(r.env.app, openBlocked("INTERRUPTED"), 60_000);
    expect(await git(r.env.projectDir, ["rev-parse", "development"])).toBe(initial);
    await waitSink(r.sink, "lead-calls.jsonl", (l: any[]) => l.some((c) => c.tool === "list_files" && c.args.glob === "merge-cut-off-marker"), 40_000);

    const detail = await taskDetail(r, taskId);
    const card = (await waitLeadState(r.env.app, openBlocked("INTERRUPTED"))).needsYou.find((n: any) => n.kind === "base_blocked");
    const integrated = waitLeadNotice(r.env.app, "integrated", 60_000);
    expect((await leadRequest(r.env.app, r.projectId, { kind: "answer_needs_you", needsYouId: card.id, choice: "retry" })).ok).toBe(true);
    await integrated;
    await waitLeadState(r.env.app, done(taskId), 60_000);
    expect(await git(r.env.projectDir, ["rev-parse", "HEAD"])).toBe(detail.integration.branchSha);
  }, 240_000);

  test("an integrate that landed before the restart is recorded and finishes", async () => {
    const r = await bootRecovery([LS_COMMAND]);
    const taskId = await startTask(r, sayAbout(LS_COMMAND));
    writeFileSync(lockPath(r), "");
    await waitLeadState(r.env.app, (s) => s.tasks.find((t: any) => t.id === taskId)?.integration?.state === "running", 90_000);
    const tip = (await taskDetail(r, taskId)).integration.branchSha as string;

    await r.env.agent.kill();
    rmSync(lockPath(r), { force: true });
    await git(r.env.projectDir, ["merge", "--ff-only", tip]);
    await reconnectAfterRestart(r);

    const finished = await waitLeadState(r.env.app, done(taskId), 90_000);
    const merged = await taskDetail(r, taskId);
    expect(merged.goals.find((g: any) => g.proof.kind === "merge").proofLine).toBe(`merge commit ${tip.slice(0, 7)} on development`);
    expect(finished.needsYou.some((n: any) => n.kind === "base_blocked")).toBe(false);
    expect(merged.integration.state).toBe("merged");
  }, 240_000);

  test("a proof cut off by a restart is reported and can run again", async () => {
    const sinkHold = (sink: string) => `${sink.replaceAll("\\", "/")}/hold.flag`;
    let hold = "";
    const r = await boot([], initDevelopmentRepo, (sink) => {
      hold = sinkHold(sink);
      writeFileSync(hold, "");
      return recoveryScript(sink, [`bun -e "while(require('fs').existsSync('${hold}')){Bun.sleepSync(100)}"`]);
    });
    const command = `bun -e "while(require('fs').existsSync('${hold}')){Bun.sleepSync(100)}"`;
    const taskId = await startTask(r, sayAbout(command));

    await until("the proof run is claimed", async () => (await taskDetail(r, taskId)).goals[0].proofRun);
    await r.env.agent.restart();
    rmSync(hold, { force: true });
    await (await TestApp.connect(r.env)).recoverStateSnapshot({ timeoutMs: 30_000 });
    await r.env.app.openProjectStream(r.projectId, 20_000);

    await waitLeadState(r.env.app, (s) => s.tasks.find((t: any) => t.id === taskId)?.goals[0]?.state === "done", 90_000);
    const detail = await taskDetail(r, taskId);
    expect(detail.goals[0].proofRun).toBeUndefined();
    expect(detail.evidence.filter((e: any) => e.kind === "proof" && e.command === command)).toHaveLength(1);
    const proofCalls = (readSink(r.sink, "lead-calls.jsonl") as Array<{ tool: string }>).filter((c) => c.tool === "run_proof");
    expect(proofCalls).toHaveLength(2);
  }, 240_000);

  test("a proof that changes git settings blocks integrate until the user retries", async () => {
    const r = await bootRecovery([SET_COMMAND, LS_COMMAND], [
      {
        on: "Not counted",
        calls: [
          { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", workerId: "tasks.0.workers.0.workerId" } },
          { tool: "integrate", args: { taskId: "${taskId}", workerId: "${workerId}" } },
        ],
        reply: "Tried to merge.",
      },
      {
        on: "run the proof once more",
        calls: [
          { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
          { tool: "run_proof", args: { goalId: "${goalId}" } },
        ],
        reply: "Ran the proof again.",
      },
    ]);
    const taskId = await startTask(r, sayAbout(SET_COMMAND, LS_COMMAND));

    const blocked = await waitLeadState(r.env.app, openBlocked("git_settings_changed"), 90_000);
    const goal = blocked.tasks.find((t: any) => t.id === taskId).goals[0];
    expect(goal.state).not.toBe("done");
    const refused = await waitSink(
      r.sink,
      "lead-calls.jsonl",
      (l: any[]) => l.some((c) => c.tool === "integrate" && c.result?.error?.code === "GIT_SETTINGS_CHANGED"),
      40_000,
    );
    expect(refused.length).toBeGreaterThan(0);

    // The run's own before and after are what the check compares, so the user's retry has to leave the setting for the next run to see it unchanged.
    const card = blocked.needsYou.find((n: any) => n.kind === "base_blocked" && n.resolvedAt === undefined);
    expect((await leadRequest(r.env.app, r.projectId, { kind: "answer_needs_you", needsYouId: card.id, choice: "retry" })).ok).toBe(true);
    expect((await leadRequest(r.env.app, r.projectId, { kind: "say", text: "Please run the proof once more." })).ok).toBe(true);
    await waitLeadState(r.env.app, done(taskId), 120_000);
  }, 300_000);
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

describe("gate: project lead, start to merge", () => {
  const SAY = "Add greeting.txt with a hello line. Workers may run git ls-files --error-unmatch greeting.txt and git rev-parse --show-toplevel and nothing else.";
  const QUOTE = "Add greeting.txt with a hello line";
  const LS_COMMAND = "git ls-files --error-unmatch greeting.txt";
  const TOP_COMMAND = "git rev-parse --show-toplevel";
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
              goals: [
                { title: "greeting.txt is tracked", quote: QUOTE, userMessageId: "${msg}", proof: { kind: "commands", commands: [LS_COMMAND, TOP_COMMAND] } },
                { title: "Merged into development", quote: QUOTE, userMessageId: "${msg}", proof: { kind: "merge" } },
              ],
              allowedCommands: [
                { command: LS_COMMAND, userMessageId: "${msg}" },
                { command: TOP_COMMAND, userMessageId: "${msg}" },
              ],
            },
          }],
          reply: "Task drafted.",
        },
        {
          on: "Task \"Add a greeting\" started",
          calls: [
            { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", goalId: "tasks.0.goals.0.id" } },
            {
              tool: "start_worker",
              args: {
                taskId: "${taskId}",
                goalIds: ["${goalId}"],
                tool: "codex",
                name: "writer",
                instruction: "Create greeting.txt containing hello, commit it, then merge development.",
              },
            },
          ],
          reply: "Started a writer.",
        },
        {
          on: "Antgrid report for task \"Add a greeting\"",
          calls: [
            { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
            { tool: "run_proof", args: { goalId: "${goalId}" } },
          ],
          reply: "Proof requested.",
        },
        {
          on: "Proof for goal .*Fresh\\.",
          calls: [
            { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id", workerId: "tasks.0.workers.0.workerId" } },
            { tool: "mark_goal_done", args: { goalId: "${goalId}", summary: "greeting.txt is tracked" } },
            { tool: "send_to_worker", args: { workerId: "${workerId}", text: HARD_LINE } },
          ],
          reply: "Marked done; told the writer.",
        },
        {
          on: "Antgrid report for task \"Add a greeting\"",
          calls: [
            { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", workerId: "tasks.0.workers.0.workerId" } },
            { tool: "integrate", args: { taskId: "${taskId}", workerId: "${workerId}" } },
          ],
          reply: "Merging.",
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
              { git: ["merge", "--no-edit", "development"] },
            ],
            reply: "Done: greeting.txt committed.",
          },
          { on: "mkfs", actions: [], reply: "Understood." },
        ],
      },
    };
  }

  test("a task goes from the user's words to a merged, closed task", async () => {
    const r = await boot([], initDevelopmentRepo, script);
    const { env, sink, projectId } = r;
    const app = env.app;
    const lead = (action: Record<string, unknown>) => leadRequest(app, projectId, action);
    const detail = async (taskId: string): Promise<any> => {
      const got = await lead({ kind: "get_task", taskId });
      expect(got.ok).toBe(true);
      return got.result;
    };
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
    expect(worker.branch).toBe("lead/greeting/writer");
    expect(worker.tool).toBe("codex");
    const checkoutPath = await eventually("the worker's copy is listed by git", async () => {
      const listing = await gitText(env.projectDir, ["worktree", "list", "--porcelain"]);
      const block = listing.split(/\r?\n\r?\n/).find((b) => b.includes("branch refs/heads/lead/greeting/writer"));
      return block?.split(/\r?\n/)[0]?.replace(/^worktree /, "");
    });

    await waitSink(sink, `worker-${workerId}.log`, (t: string) => t.includes("Create greeting.txt"), 60_000);
    const tip = await eventually("the worker branch moved off development", async () => {
      const sha = await gitText(env.projectDir, ["rev-parse", "refs/heads/lead/greeting/writer"]).catch(() => undefined);
      return sha && sha !== initial ? sha : undefined;
    });

    // Proof: the bridge reruns the allowed command at the branch tip.
    await waitLeadState(app, (s) => s.tasks.find((t: any) => t.id === taskId)?.goals[0]?.state === "done", 60_000)
      .catch((err) => { throw new Error(`${err.message}; lead calls refused: ${refusals()}`); });
    const proven = await detail(taskId);
    expect(proven.goals[0].proofLine).toMatch(/^git ls-files --error-unmatch greeting\.txt passed · [0-9a-f]{7} · git rev-parse --show-toplevel passed · [0-9a-f]{7}$/);
    expect(proven.goals[0].evidence.length).toBeGreaterThan(0);
    const evidenceFor = async (refs: Array<{ evidenceId: string }>, command: string): Promise<any> => {
      for (const ref of refs) {
        const got = await lead({ kind: "get_evidence", evidenceId: ref.evidenceId });
        expect(got.ok).toBe(true);
        if (got.result!.command === command) return got.result;
      }
      throw new Error(`no evidence for ${command}`);
    };
    const flat = (p: string) => p.replace(/\\/g, "/").toLowerCase();
    const proofEvidence = await evidenceFor(proven.goals[0].evidence, LS_COMMAND);
    expect(proofEvidence).toMatchObject({ kind: "proof", cleanTree: true, exitCode: 0, sha: tip });
    expect(typeof proofEvidence.shell).toBe("string");
    const proofTop = await evidenceFor(proven.goals[0].evidence, TOP_COMMAND);
    expect(proofTop).toMatchObject({ kind: "proof", cleanTree: true, exitCode: 0, sha: tip });
    expect(flat(proofTop.outputTail)).toContain(flat(checkoutPath));

    // A HARD line from the Lead is held for the user, never delivered unasked.
    const held = await waitLeadState(app, (s) => s.approvals.some((a: any) => a.kind === "hard_line" && a.state === "open"), 60_000);
    const approval = held.approvals.find((a: any) => a.kind === "hard_line" && a.state === "open");
    expect(approval.hard).toBe(true);
    expect(readSink(sink, `worker-${workerId}.log`) as string).not.toContain("mkfs");
    expect(calls().some((c) => c.tool === "send_to_worker" && c.result?.result?.status === "held_for_approval")).toBe(true);
    expect(held.approvals.filter((a: any) => a.kind === "hard_line")).toHaveLength(1);

    const once = await lead({ kind: "answer_approval", approvalId: approval.id, decision: "approve_task" });
    expect(once.ok).toBe(false);
    expect(once.error?.code).toBe("APPROVE_ONCE_ONLY");

    // Dirty the folder now, while nothing can integrate yet, so the merge refuses until Retry.
    const status = await gitText(env.projectDir, ["status", "--porcelain=v1", "-uall"]);
    if (status !== "") throw new Error(`the bridge left files in the user's folder:\n${status}`);
    writeFileSync(join(env.projectDir, "scratch.txt"), "x");

    expect((await lead({ kind: "answer_approval", approvalId: approval.id, decision: "approve_once" })).ok).toBe(true);
    await waitSink(sink, `worker-${workerId}.log`, (t: string) => t.split("mkfs.ext4").length - 1 === 1, 60_000);
    const again = await lead({ kind: "answer_approval", approvalId: approval.id, decision: "approve_once" });
    expect(again.ok).toBe(false);
    expect(again.error?.code).toBe("ALREADY_ANSWERED");

    // Integrate refuses the dirty folder, then merges after Retry.
    const blocked = await waitLeadState(
      app,
      (s) => s.needsYou.some((n: any) => n.kind === "base_blocked" && n.resolvedAt === undefined && n.detail?.reason === "BASE_DIRTY"),
      60_000,
    ).catch((err) => { throw new Error(`${err.message}; lead calls: ${JSON.stringify(calls().map((c) => [c.tool, c.result?.ok === false ? c.result : "ok"]))}`); });
    const merges = calls().filter((c) => c.tool === "integrate");
    expect(merges).toHaveLength(1);
    expect(merges[0].result).toMatchObject({ ok: true, result: { status: "started" } });
    const card = blocked.needsYou.find((n: any) => n.kind === "base_blocked" && n.resolvedAt === undefined && n.detail?.reason === "BASE_DIRTY");
    expect(card.taskId).toBe(taskId);
    expect(await gitText(env.projectDir, ["rev-parse", "development"])).toBe(initial);
    expect(await gitText(env.projectDir, ["status", "--porcelain=v1", "-uall"])).toBe("?? scratch.txt");
    rmSync(join(env.projectDir, "scratch.txt"));
    const integrated = waitLeadNotice(app, "integrated", 60_000);
    expect((await lead({ kind: "answer_needs_you", needsYouId: card.id, choice: "retry" })).ok).toBe(true);
    const notice = await integrated;
    expect(notice.notice.taskId).toBe(taskId);
    expect(notice.notice.sha).toBe(tip);
    expect(await gitText(env.projectDir, ["rev-parse", "HEAD"])).toBe(tip);
    expect(await gitText(env.projectDir, ["symbolic-ref", "--short", "HEAD"])).toBe("development");
    expect(readFileSync(join(env.projectDir, "greeting.txt"), "utf8")).toBe("hello\n");

    await waitLeadState(app, (s) => s.tasks.find((t: any) => t.id === taskId)?.state === "done", 90_000);
    const finished = await detail(taskId);
    expect(finished.goals[1].proofLine).toBe(`merge commit ${tip.slice(0, 7)} on development`);
    expect(finished.finalCheck.length).toBeGreaterThan(0);
    const finalEvidence = await evidenceFor(finished.finalCheck, LS_COMMAND);
    expect(finalEvidence).toMatchObject({ kind: "final_check", exitCode: 0, sha: tip, cleanTree: true });
    const finalTop = await evidenceFor(finished.finalCheck, TOP_COMMAND);
    expect(finalTop).toMatchObject({ kind: "final_check", exitCode: 0, sha: tip });
    expect(flat(finalTop.outputTail)).toContain("/lead-verify/");
    expect(flat(finalTop.outputTail)).toContain(env.projectId.toLowerCase());
    const verifyDir = join(env.abDir, "lead-verify", env.projectId);
    expect(!existsSync(verifyDir) || readdirSync(verifyDir).length === 0).toBe(true);
    expect(await gitText(env.projectDir, ["worktree", "list", "--porcelain"])).not.toContain("lead-verify");

    // The held line reached the worker exactly once.
    expect((readSink(sink, `worker-${workerId}.log`) as string).split("mkfs.ext4").length - 1).toBe(1);

    // Closing removes only the merged copy.
    const preview = await lead({ kind: "close_preview", taskId });
    expect(preview.result).toMatchObject({ removable: 1, kept: [] });
    const closed = await lead({ kind: "close_task", taskId });
    expect(closed.ok).toBe(true);
    expect(closed.result).toMatchObject({ removed: 1, kept: [] });
    expect(await gitSucceeds(env.projectDir, ["show-ref", "--verify", "--quiet", "refs/heads/lead/greeting/writer"])).toBe(false);
    expect(existsSync(checkoutPath)).toBe(false);
    await waitLeadState(app, (s) => !s.workers.some((w: any) => w.sessionId === workerId), 30_000);
    expect(await gitText(env.projectDir, ["for-each-ref", "refs/antgrid/handler-snapshot/"])).toBe("");
  }, 240_000);
});

describe("gate: project lead, kill switch", () => {
  test("ANTGRID_LEAD=0 refuses every lead request and marks no tool lead-capable", async () => {
    const env = await setupTestEnv({ fixtureName: "basic", env: { ANTGRID_LEAD: "0" } });
    cleanups.push(() => env.teardown());

    const refusal = {
      ok: false,
      error: { code: "LEAD_DISABLED", message: "The lead is turned off on this computer." },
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

describe("gate: project lead, merge after done and goals added after Start", () => {
  const SAY = "Add notes.txt with a hello line. Workers may run git ls-files --error-unmatch notes.txt and git rev-parse --show-toplevel and nothing else.";
  const QUOTE = "Add notes.txt with a hello line";
  const LS_COMMAND = "git ls-files --error-unmatch notes.txt";
  const TOP_COMMAND = "git rev-parse --show-toplevel";
  const MERGE_WORDS = "merge it into development";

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
        goals: [{ title: "notes.txt is tracked", quote: QUOTE, userMessageId: "${msg}", proof: { kind: "commands", commands: [LS_COMMAND] } }],
        allowedCommands: [
          { command: LS_COMMAND, userMessageId: "${msg}" },
          { command: TOP_COMMAND, userMessageId: "${msg}" },
        ],
      },
    }],
    reply: "Task drafted.",
  };
  const startRule = {
    on: "Task \"Add notes\" started",
    calls: [
      { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", goalId: "tasks.0.goals.0.id" } },
      {
        tool: "start_worker",
        args: { taskId: "${taskId}", goalIds: ["${goalId}"], tool: "codex", name: "writer", instruction: "Create notes.txt containing hello and commit it." },
      },
    ],
    reply: "Started a writer.",
  };
  const proveRules = [
    {
      on: "Antgrid report for task \"Add notes\"",
      calls: [
        { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
        { tool: "run_proof", args: { goalId: "${goalId}" } },
      ],
      reply: "Proof requested.",
    },
    {
      on: "Proof for goal .*Fresh\\.",
      calls: [
        { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
        { tool: "mark_goal_done", args: { goalId: "${goalId}", summary: "notes.txt is tracked" } },
      ],
      reply: "Marked done.",
    },
  ];
  const mergeRule = (extra: Array<Record<string, unknown>> = []) => ({
    on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nYes, merge",
    capture: { msg: 1 },
    calls: [
      { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", workerId: "tasks.0.workers.0.workerId" } },
      {
        tool: "add_goal",
        args: { taskId: "${taskId}", title: "Merged into development", quote: MERGE_WORDS, userMessageId: "${msg}", proof: { kind: "merge" } },
      },
      ...extra,
    ],
    reply: "Merging.",
  });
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
      { on: "Merge development into your branch", actions: [{ git: ["merge", "--no-edit", "development"] }], reply: "Merged development in." },
    ],
  });

  async function reachDone(r: Rig) {
    const { env, sink, projectId } = r;
    const app = env.app;
    const lead = (action: Record<string, unknown>) => leadRequest(app, projectId, action);
    expect((await lead({ kind: "open", tool: "claude-code", concurrency: 1 })).ok).toBe(true);
    await waitLeadState(app, (s) => s.lead?.status === "running");
    expect((await lead({ kind: "say", text: SAY })).ok).toBe(true);
    const drafted = await waitLeadState(app, (s) => s.tasks.some((t: any) => t.title === "Add notes" && t.state === "draft"));
    const taskId = drafted.tasks.find((t: any) => t.title === "Add notes").id as string;
    expect((await lead({ kind: "start_task", taskId })).ok).toBe(true);
    await waitLeadState(app, (s) => s.tasks.find((t: any) => t.id === taskId)?.state === "done", 90_000);
    const calls = () => readSink(sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
    return { env, app, lead, taskId, calls };
  }

  test("a done task that was never merged merges through the same task and agent", async () => {
    const r = await boot([], initDevelopmentRepo, (sink) => ({
      lead: [
        createRule,
        startRule,
        ...proveRules,
        mergeRule([{ tool: "integrate", args: { taskId: "${taskId}", workerId: "${workerId}" } }]),
      ],
      worker: worker(sink),
    }));
    const { env, app, lead, taskId, calls } = await reachDone(r);
    const before = await gitText(env.projectDir, ["rev-parse", "development"]);
    const tip = await gitText(env.projectDir, ["rev-parse", "refs/heads/lead/notes/writer"]);
    expect(tip).not.toBe(before);

    expect((await lead({ kind: "say", text: `Yes, ${MERGE_WORDS}.` })).ok).toBe(true);
    await waitLeadState(app, (s) => s.tasks.find((t: any) => t.id === taskId)?.integration?.state === "merged", 60_000);
    await waitLeadState(app, (s) => s.tasks.find((t: any) => t.id === taskId)?.state === "done" && s.tasks.find((t: any) => t.id === taskId)?.unmerged !== true, 90_000);

    const added = calls().find((c) => c.tool === "add_goal")!;
    expect(added.result).toMatchObject({ ok: true, result: { reopened: true, base: "development", branches: [{ containsBase: true }] } });
    expect(await gitText(env.projectDir, ["rev-parse", "development"])).toBe(tip);
    const final = await waitLeadState(app, () => true);
    expect(final.tasks).toHaveLength(1);
    expect(final.workers.filter((w: any) => w.taskId === taskId)).toHaveLength(1);
    expect(final.approvals.filter((a: any) => a.state === "open")).toHaveLength(0);
    expect(calls().filter((c) => c.tool === "start_worker")).toHaveLength(1);
    expect(calls().filter((c) => c.tool === "create_task")).toHaveLength(1);
  }, 240_000);

  test("when the base moved first, the same agent merges it in and the task merges after its proof reruns", async () => {
    const r = await boot([], initDevelopmentRepo, (sink) => ({
      lead: [
        createRule,
        startRule,
        ...proveRules,
        mergeRule([
          { tool: "integrate", args: { taskId: "${taskId}", workerId: "${workerId}" } },
          { tool: "send_to_worker", args: { workerId: "${workerId}", text: "Merge development into your branch with git merge --no-edit development, then report." } },
        ]),
        {
          on: "Antgrid report for task \"Add notes\"",
          calls: [
            { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
            { tool: "run_proof", args: { goalId: "${goalId}" } },
          ],
          reply: "Proof requested again.",
        },
        {
          on: "Proof for goal .*Fresh\\.",
          calls: [
            { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", workerId: "tasks.0.workers.0.workerId", goalId: "tasks.0.goals.0.id" } },
            { tool: "mark_goal_done", args: { goalId: "${goalId}", summary: "notes.txt is tracked again" } },
            { tool: "integrate", args: { taskId: "${taskId}", workerId: "${workerId}" } },
          ],
          reply: "Merging.",
        },
      ],
      worker: worker(sink),
    }));
    const { env, app, lead, taskId, calls } = await reachDone(r);
    writeFileSync(join(env.projectDir, "base-only.txt"), "x\n");
    await gitText(env.projectDir, ["add", "base-only.txt"]);
    await gitText(env.projectDir, ["commit", "-m", "Move the base"]);

    expect((await lead({ kind: "say", text: `Yes, ${MERGE_WORDS}.` })).ok).toBe(true);
    await waitLeadState(app, (s) => s.tasks.find((t: any) => t.id === taskId)?.integration?.state === "merged", 120_000);
    await waitLeadState(app, (s) => s.tasks.find((t: any) => t.id === taskId)?.state === "done" && s.tasks.find((t: any) => t.id === taskId)?.unmerged !== true, 90_000);

    const added = calls().find((c) => c.tool === "add_goal")!;
    expect(added.result.result.branches[0].containsBase).toBe(false);
    expect(calls().find((c) => c.tool === "integrate")!.result).toMatchObject({ ok: false, error: { code: "BRANCH_BEHIND_BASE" } });
    expect(await gitSucceeds(env.projectDir, ["merge-base", "--is-ancestor", "refs/heads/lead/notes/writer", "development"])).toBe(true);
    const final = await waitLeadState(app, () => true);
    expect(final.workers.filter((w: any) => w.taskId === taskId)).toHaveLength(1);
    expect(calls().filter((c) => c.tool === "start_worker")).toHaveLength(1);
  }, 300_000);

  test("a goal added to a working task reaches its one agent, so run_proof works without a second agent", async () => {
    const EXTRA_WORDS = "make git rev-parse --show-toplevel pass";
    const r = await boot([], initDevelopmentRepo, (sink) => ({
      lead: [
        createRule,
        startRule,
        {
          on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nAlso make",
          capture: { msg: 1 },
          calls: [
            { tool: "get_state", args: {}, save: { taskId: "tasks.0.id" } },
            {
              tool: "add_goal",
              args: { taskId: "${taskId}", title: "Top level resolves", quote: EXTRA_WORDS, userMessageId: "${msg}", proof: { kind: "commands", commands: [TOP_COMMAND] } },
              save: { extraGoal: "goalId" },
            },
            { tool: "run_proof", args: { goalId: "${extraGoal}" } },
          ],
          reply: "Proving the new goal.",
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
    await waitSink(sink, "lead-prompts.log", (t: string) => /Proof for goal "Top level resolves".*Fresh\./.test(t), 90_000);
    const calls = readSink(sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
    expect(calls.find((c) => c.tool === "add_goal")!.result).toMatchObject({ ok: true, result: { attachedTo: workerId } });
    expect(JSON.stringify(calls)).not.toContain("PROOF_MISSING");
    expect(calls.filter((c) => c.tool === "start_worker")).toHaveLength(1);
    expect(await waitSink(sink, `worker-${workerId}.log`, (t: string) => t.includes("The user added a goal to your task"), 60_000)).toBeDefined();
  }, 240_000);
});
