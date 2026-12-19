import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { generateEphemeralKeypair } from "../../bridge/src/key-exchange";
import { createMessage } from "../../bridge/src/protocol";
import { setupTestEnv, type TestEnv } from "../helpers/harness";
import { initDevelopmentRepo, leadRequest, openSealedPush, readSink, waitLeadState, waitSink } from "../support/lead";
import { firstProjectStream } from "../support/stream";

/**
 * How the Lead reads the user's messages, and what the user can do about a
 * reading: several asks in one message, Not this, a question card, a changed
 * goal and a follow-up passed to the agents word for word. Scripted agents
 * stand in for the models; every check the bridge applies is real.
 */

const MESSAGE_ID = "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\n";

const taskFor = (title: string, quote: string, extra: Record<string, unknown> = {}) => ({
  tool: "create_task",
  args: {
    title,
    short: title,
    areas: [title.toLowerCase()],
    userMessageIds: ["${mid}"],
    goals: [{ title: `${title} done`, quote, userMessageId: "${mid}", expects: "The report says it is done.", proof: { kind: "report" } }],
    ...extra,
  },
});

const startWorker = {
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
};

const cleanups: Array<() => void | Promise<void>> = [];
afterEach(async () => {
  for (const c of cleanups.splice(0).reverse()) await c();
});

interface Rig { env: TestEnv; sink: string; projectId: string }

async function boot(lead: unknown[]): Promise<Rig> {
  const sink = mkdtempSync(join(tmpdir(), "antgrid-lead-triage-"));
  const scriptPath = join(sink, "script.json");
  writeFileSync(scriptPath, JSON.stringify({
    lead,
    worker: {
      sinkDir: sink,
      onPrompt: [{
        on: "run the checks",
        actions: [{ write: { path: "hello.txt", content: "hello\n" } }],
        reply: "Checks done: hello written.",
      }],
    },
  }));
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

const say = async (r: Rig, text: string, extra: Record<string, unknown> = {}) =>
  expect((await leadRequest(r.env.app, r.projectId, { kind: "say", text, ...extra })).ok).toBe(true);

/** Drafts one task from `text`, starts it, and returns its id and its worker's session id. */
async function startTask(r: Rig, text: string): Promise<{ taskId: string; workerId: string }> {
  await say(r, text);
  const drafted = await waitLeadState(r.env.app, (s) => s.tasks.some((t: any) => t.state === "draft"));
  const taskId = drafted.tasks.find((t: any) => t.state === "draft").id as string;
  expect((await leadRequest(r.env.app, r.projectId, { kind: "start_task", taskId })).ok).toBe(true);
  const withWorker = await waitLeadState(r.env.app, (s) => s.workers.length > 0, 40_000);
  return { taskId, workerId: withWorker.workers[0].sessionId as string };
}

const calls = (r: Rig) => readSink(r.sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
const leadPrompts = (r: Rig) => readSink(r.sink, "lead-prompts.log") as string;

describe("lead: triage", () => {
  test("one message with two asks makes two drafts that share it", async () => {
    const r = await boot([{
      on: `${MESSAGE_ID}[\\s\\S]*Fix the login bug`,
      capture: { mid: 1 },
      calls: [
        taskFor("Login", "Fix the login bug"),
        taskFor("Notes", "write the release notes"),
      ],
      reply: "Two drafts.",
    }]);
    await openLead(r);
    await say(r, "Fix the login bug. Also write the release notes.");

    const state = await waitLeadState(r.env.app, (s) => s.tasks.filter((t: any) => t.state === "draft").length === 2);
    expect(calls(r).filter((c) => c.tool === "create_task").map((c) => c.result.ok)).toEqual([true, true]);
    const message = state.userMessages[0];
    const drafts = state.tasks.filter((t: any) => t.state === "draft");
    expect(new Set([message.taskId, ...message.alsoTaskIds])).toEqual(new Set(drafts.map((t: any) => t.id)));
    expect(message.alsoTaskIds).toHaveLength(1);
  }, 90_000);

  test("Not this removes the Lead's binding and its draft, and the Lead is told in an event", async () => {
    const r = await boot([{
      on: `${MESSAGE_ID}[\\s\\S]*Rename the button`,
      capture: { mid: 1 },
      calls: [taskFor("Rename", "Rename the button")],
      reply: "Drafted.",
    }]);
    await openLead(r);
    await say(r, "Rename the button to Save.");
    const drafted = await waitLeadState(r.env.app, (s) => s.tasks.some((t: any) => t.state === "draft"));
    const messageId = drafted.userMessages[0].id as string;
    expect(drafted.userMessages[0].binding).toBe("lead");

    expect((await leadRequest(r.env.app, r.projectId, { kind: "not_this", userMessageId: messageId })).ok).toBe(true);
    const state = await waitLeadState(r.env.app, (s) => s.tasks.length === 0);
    const message = state.userMessages.find((m: any) => m.id === messageId);
    expect(message.taskId).toBeNull();
    expect(message.binding).toBeNull();

    const line = `The user tapped Not this on message ${messageId}`;
    await waitSink<string>(r.sink, "lead-prompts.log", (t) => t.includes(line), 30_000);
    const prompt = leadPrompts(r).split("\n---\n").find((p) => p.includes(line))!;
    expect(prompt).toContain("Antgrid events for this project");
  }, 90_000);

  test("a question to the user pushes once, is answered over the peer path with the exact label, and is not asked twice", async () => {
    const keys = generateEphemeralKeypair();
    const ask = {
      tool: "ask_user",
      args: {
        aboutMessageIds: ["${mid}"],
        questions: [{
          text: "Which thing do you mean?",
          options: [{ label: "The button", recommended: true }, { label: "The page" }],
        }],
      },
    };
    const r = await boot([{
      on: `${MESSAGE_ID}[\\s\\S]*Rename the thing`,
      capture: { mid: 1 },
      calls: [ask, ask],
      reply: "Asked.",
    }]);
    const streamId = await firstProjectStream(r.env.app, r.projectId, 10_000);
    r.env.app.sendOnStream(streamId, createMessage("push:register", {
      pushToken: "EVAL_LEAD_TRIAGE", provider: "fcm", pushPubkey: keys.publicKey.toString("base64"),
    } as never));
    r.env.app.sendOnStream(streamId, createMessage("client:focus-state", { paused: true } as never));
    await Bun.sleep(500);
    await openLead(r);
    await say(r, "Rename the thing to Save.");

    const raised = await waitLeadState(
      r.env.app,
      (s) => s.needsYou.some((n: any) => n.kind === "lead_question" && n.resolvedAt === undefined),
    );
    const card = raised.needsYou.find((n: any) => n.kind === "lead_question");
    const asks = (await waitSink<any[]>(r.sink, "lead-calls.jsonl", (l) => l.filter((c) => c.tool === "ask_user").length === 2))
      .filter((c) => c.tool === "ask_user");
    expect(asks[0].result.ok).toBe(true);
    expect(asks[1].result.ok).toBe(false);
    expect(asks[1].result.error.code).toBe("ALREADY_ASKED");
    expect(asks[1].result.error.message).toContain("Your question about this message is still open");

    const deadline = Date.now() + 20_000;
    while (r.env.relay.pushDeliveries().length < 1 && Date.now() < deadline) await Bun.sleep(100);
    await Bun.sleep(2_000);
    expect(r.env.relay.pushDeliveries()).toHaveLength(1);
    const push = openSealedPush(r.env.relay.pushDeliveries()[0]!, keys.privateKey);
    expect(push.kind).toBe("lead");
    expect(push.leadEvent).toBe("needs_you");
    expect(push.body).toBe("Which thing do you mean? Tap to open.");

    expect((await leadRequest(r.env.app, r.projectId, {
      kind: "answer_needs_you", needsYouId: card.id, choice: "answer", answers: [{ questionId: "q1", optionId: "a" }],
    })).ok).toBe(true);
    const told = await waitSink<string>(r.sink, "lead-prompts.log", (t) => t.includes("· answer to your question 1"), 30_000);
    expect(told).toMatch(/· answer to your question 1 on card [0-9a-f-]{36} · asked "Which thing do you mean\?"\]\nThe button/);
    expect(r.env.relay.pushDeliveries()).toHaveLength(1);
  }, 120_000);

  test("replacing a goal marks the old one replaced and tells the running agent the user changed it", async () => {
    const r = await boot([
      {
        on: `${MESSAGE_ID}[\\s\\S]*Add a hello note`,
        capture: { mid: 1 },
        calls: [taskFor("Hello", "Add a hello note to the project")],
        reply: "Drafted.",
      },
      startWorker,
      {
        on: `${MESSAGE_ID}[\\s\\S]*write a goodbye note`,
        capture: { mid2: 1 },
        calls: [
          { tool: "get_state", args: {}, save: { oldGoalId: "tasks.0.goals.0.id" } },
          {
            tool: "replace_goal",
            args: {
              goalId: "${oldGoalId}",
              title: "Goodbye note added",
              quote: "write a goodbye note",
              userMessageId: "${mid2}",
              expects: "The report says it is done.", proof: { kind: "report" },
            },
          },
        ],
        reply: "Swapped the goal.",
      },
    ]);
    await openLead(r);
    const { taskId, workerId } = await startTask(r, "Add a hello note to the project.");
    await say(r, "Actually, write a goodbye note instead.", { targetTaskId: taskId });

    const state = await waitLeadState(r.env.app, (s) => s.tasks[0]?.goals?.some((g: any) => g.replacedBy !== undefined));
    const [old, fresh] = [
      state.tasks[0].goals.find((g: any) => g.replacedBy !== undefined),
      state.tasks[0].goals.find((g: any) => g.replaces !== undefined),
    ];
    expect(old.state).toBe("dropped");
    expect(fresh.title).toBe("Goodbye note added");
    expect(old.replacedBy).toBe(fresh.id);

    const log = await waitSink<string>(r.sink, `worker-${workerId}.log`, (t) => t.includes("The user changed a goal"), 40_000);
    expect(log).toContain('It was: "Add a hello note to the project"');
    expect(log).toContain('It is now: "write a goodbye note"');
  }, 120_000);

  test("a follow-up forwarded by the Lead reaches the agent as the user's exact words", async () => {
    const words = "Please also mention today's date in the note.";
    const r = await boot([
      {
        on: `${MESSAGE_ID}[\\s\\S]*Add a hello note`,
        capture: { mid: 1 },
        calls: [taskFor("Hello", "Add a hello note to the project")],
        reply: "Drafted.",
      },
      startWorker,
      {
        on: `${MESSAGE_ID}[\\s\\S]*mention today's date`,
        capture: { mid2: 1 },
        calls: [
          { tool: "get_state", args: {}, save: { taskId: "tasks.0.id" } },
          {
            tool: "triage_message",
            args: { userMessageId: "${mid2}", outcome: "follow_up", taskIds: ["${taskId}"], forward: true },
          },
        ],
        reply: "Passed it on.",
      },
    ]);
    await openLead(r);
    const { workerId } = await startTask(r, "Add a hello note to the project.");
    await say(r, words);

    const log = await waitSink<string>(r.sink, `worker-${workerId}.log`, (t) => t.includes(words), 40_000);
    expect(log).toContain("Antgrid passes on the user's own words");
    const triage = calls(r).find((c) => c.tool === "triage_message")!;
    expect(triage.result.ok).toBe(true);
    expect(triage.result.result.forwarded.map((f: any) => f.status)).toEqual(["queued"]);
  }, 120_000);
});
