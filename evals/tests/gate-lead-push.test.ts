import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { generateEphemeralKeypair } from "../../bridge/src/key-exchange";
import { createMessage } from "../../bridge/src/protocol";
import { setupTestEnv, type TestEnv } from "../helpers/harness";
import type { LocalTestClient } from "../helpers/local-client";
import {
  connectLoopbackOwner, initDevelopmentRepo, leadRequest, localLeadRequest, openSealedPush, waitLeadState, waitSink,
} from "../support/lead";
import { firstProjectStream } from "../support/stream";

/**
 * Lead pushes end to end: a real relay delivers sealed pushes, and a loopback
 * view lease on the machine silences them without losing the next one.
 */

/** The agent asks to run a command; the vendor's request reaches the user as a card, unjudged. */
function startAskingWorker(index: number, name: string): Record<string, unknown> {
  return {
    calls: [
      { tool: "get_state", args: {}, save: { taskId: `tasks.${index}.id` } },
      { tool: "start_worker", args: { taskId: "${taskId}", tool: "claude-code", name, instruction: `Run the ${name} migration` } },
    ],
    reply: "Started.",
  };
}

/** A question the Lead itself puts to the user on a task, which is a card of its own. */
function askAbout(index: number, text: string): Record<string, unknown> {
  return {
    capture: { mid: 1 },
    calls: [
      { tool: "get_state", args: {}, save: { taskId: `tasks.${index}.id` } },
      { tool: "ask_user", args: { taskId: "${taskId}", aboutMessageIds: ["${mid}"], questions: [{ text, options: [{ label: "Yes", recommended: true }, { label: "No" }] }] } },
    ],
    reply: "Asked.",
  };
}

const QUESTION_PROMPT = "Keep the old endpoint?";
const SETTLED_PROMPT = "Which endpoint should stay?";
/**
 * Reads the scripted Lead makes before answering a held question. A scripted
 * answer otherwise lands inside one state-coalescing window, so no frame would
 * ever carry the held question and a card shown beside it would go unseen.
 */
const HOLD_READS = 30;

function leadScript(sinkDir: string): Record<string, unknown> {
  const task = (title: string) => ({
    tool: "create_task",
    args: {
      title,
      short: title,
      areas: [title.toLowerCase()],
      userMessageIds: ["${mid}"],
      goals: [{ title: `${title} done`, quote: `Plan ${title.toLowerCase()}`, userMessageId: "${mid}", expects: "The report says it is done.", proof: { kind: "report" } }],
    },
  });
  return {
    worker: {
      sinkDir,
      onPrompt: [{
        on: "Run the alpha migration",
        actions: [{ ask: { command: "bun run migrate:alpha", offerAlways: false } }],
        reply: "Waiting.",
      }, {
        on: "Run the beta migration",
        actions: [{ ask: { command: "bun run migrate:beta", offerAlways: false } }],
        reply: "Waiting.",
      }, {
        on: "Ask me a question",
        actions: [{ question: { prompt: QUESTION_PROMPT, kind: "single_select", options: ["Keep", "Remove"] } }],
        reply: "Waiting.",
      }, {
        on: "Ask me a settled question",
        actions: [{ question: { prompt: SETTLED_PROMPT, kind: "single_select", options: ["Keep the old endpoint", "Remove it"] } }],
        reply: "Settled.",
      }],
    },
    lead: [
      ...["Alpha", "Beta"].map((title) => ({
        on: `\\[Antgrid · message ([0-9a-f-]{36})[\\s\\S]*Plan ${title.toLowerCase()}`,
        capture: { mid: 1 },
        calls: [task(title)],
        reply: "Drafted.",
      })),
      { on: "Task \"Alpha\" started", ...startAskingWorker(0, "alpha") },
      { on: "Task \"Beta\" started", ...startAskingWorker(1, "beta") },
      { on: "\\[Antgrid · message ([0-9a-f-]{36})[\\s\\S]*Ask alpha again", ...askAbout(0, "Seed alpha?") },
      { on: "\\[Antgrid · message ([0-9a-f-]{36})[\\s\\S]*Ask beta again", ...askAbout(1, "Seed beta?") },
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})[\\s\\S]*Start a questioner",
        capture: { mid: 1 },
        calls: [{
          tool: "create_task",
          args: {
            title: "Gamma", short: "Gamma", areas: ["gamma"], userMessageIds: ["${mid}"],
            goals: [{ title: "Gamma done", quote: "Start a questioner", userMessageId: "${mid}", expects: "The report says it is done.", proof: { kind: "report" } }],
          },
        }],
        reply: "Drafted.",
      },
      {
        on: "Task \"Gamma\" started",
        calls: [
          { tool: "get_state", args: {}, save: { taskId: "tasks.2.id" } },
          { tool: "start_worker", args: { taskId: "${taskId}", tool: "claude-code", name: "gamma", instruction: "Ask me a question" } },
        ],
        reply: "Started.",
      },
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})[\\s\\S]*Start an answerer",
        capture: { mid: 1 },
        calls: [{
          tool: "create_task",
          args: {
            title: "Delta", short: "Delta", areas: ["delta"], userMessageIds: ["${mid}"],
            goals: [{ title: "Delta done", quote: "Start an answerer", userMessageId: "${mid}", expects: "The report says it is done.", proof: { kind: "report" } }],
          },
        }],
        reply: "Drafted.",
      },
      {
        on: "Task \"Delta\" started",
        calls: [
          { tool: "get_state", args: {}, save: { taskId: "tasks.3.id" } },
          { tool: "start_worker", args: { taskId: "${taskId}", tool: "claude-code", name: "delta", instruction: "Ask me a settled question" } },
        ],
        reply: "Started.",
      },
      {
        on: `\\(question ([0-9a-f-]{36})\\): its agent asked[\\s\\S]*${SETTLED_PROMPT}`,
        capture: { qid: 1 },
        calls: [
          ...Array.from({ length: HOLD_READS }, () => ({ tool: "get_state", args: {} })),
          { tool: "get_state", args: {}, save: { goalId: "tasks.3.goals.0.id" } },
          {
            tool: "answer_agent_question",
            args: { needsYouId: "${qid}", answer: { options: [1] }, reason: "The goal settles it", basis: { kind: "goal", goalId: "${goalId}" } },
          },
        ],
        reply: "Answered.",
      },
    ],
  };
}

describe("gate: lead pushes", () => {
  let env: TestEnv;
  let sink: string;
  let local: LocalTestClient | undefined;
  // One registration for the whole run: a sealed push opens only with the key it was registered under.
  const keys = generateEphemeralKeypair();

  beforeAll(async () => {
    sink = mkdtempSync(join(tmpdir(), "antgrid-lead-push-"));
    const scriptPath = join(sink, "script.json");
    writeFileSync(scriptPath, JSON.stringify(leadScript(sink)));
    env = await setupTestEnv({
      fixtureName: "basic",
      env: { ANTGRID_TEST_LEAD_SCRIPT: scriptPath, ANTGRID_EVAL_SINK: join(sink, "sink.txt") },
      prepareProject: initDevelopmentRepo,
    });
  }, 120_000);

  afterAll(async () => {
    local?.close();
    await env?.teardown();
    try { rmSync(sink, { recursive: true, force: true }); } catch { /* handles on Windows */ }
  });

  const waitCount = async (want: number, timeoutMs = 20_000) => {
    const deadline = Date.now() + timeoutMs;
    while (env.relay.pushDeliveries().length < want) {
      if (Date.now() >= deadline) throw new Error(`only ${env.relay.pushDeliveries().length} pushes, wanted ${want}`);
      await Bun.sleep(100);
    }
  };

  test("one push per needs-you event, quiet under a loopback view lease, and the next one lands after it is released", async () => {
    const pid = env.projectId;
    const streamId = await firstProjectStream(env.app, pid, 10_000);
    env.app.sendOnStream(streamId, createMessage("push:register", {
      pushToken: "EVAL_LEAD_PUSH", provider: "fcm", pushPubkey: keys.publicKey.toString("base64"),
    } as never));
    env.app.sendOnStream(streamId, createMessage("client:focus-state", { paused: true } as never));
    await Bun.sleep(500);

    const opened = await leadRequest(env.app, pid, { kind: "open", tool: "claude-code"});
    expect(JSON.stringify(opened)).toContain("\"ok\":true");
    // A message can source only one task, so each is planned in its own.
    expect((await leadRequest(env.app, pid, { kind: "say", text: "Plan alpha" })).ok).toBe(true);
    await waitLeadState(env.app, (s) => s.tasks.length === 1);
    expect((await leadRequest(env.app, pid, { kind: "say", text: "Plan beta" })).ok).toBe(true);
    const drafted = await waitLeadState(env.app, (s) => s.tasks.filter((t: any) => t.state === "draft").length === 2);
    const alphaId = drafted.tasks.find((t: any) => t.title === "Alpha").id as string;
    const betaId = drafted.tasks.find((t: any) => t.title === "Beta").id as string;
    // Started one at a time: two starts inside the Lead's settle window would reach it as one turn.
    expect((await leadRequest(env.app, pid, { kind: "start_task", taskId: alphaId })).ok).toBe(true);
    await waitLeadState(env.app, (s) => s.approvals.some((a: any) => a.command === "bun run migrate:alpha"), 40_000);
    expect((await leadRequest(env.app, pid, { kind: "start_task", taskId: betaId })).ok).toBe(true);

    // One push per event.
    await waitCount(2);
    const first = env.relay.pushDeliveries().map((d) => openSealedPush(d, keys.privateKey));
    expect(first.map((p) => p.kind)).toEqual(["lead", "lead"]);
    expect(first.map((p) => p.leadEvent)).toEqual(["needs_you", "needs_you"]);
    const byTask = new Map(first.map((p) => [p.taskId as string, p]));
    expect([...byTask.keys()].sort()).toEqual([alphaId, betaId].sort());
    expect(byTask.get(alphaId)!.title).toBe("Alpha needs you");
    expect(byTask.get(alphaId)!.body).toMatch(/Tap to open\.$/);
    expect(byTask.get(betaId)!.title).toBe("Beta needs you");
    expect(byTask.get(betaId)!.body).toMatch(/Tap to open\.$/);
    const leadSessionId = (await waitLeadState(env.app, (s) => s.lead?.sessionId !== undefined)).lead.sessionId;
    for (const p of first) expect(p.terminalId).toBe(leadSessionId);

    // Quiet while the machine's own app is looking.
    local = await connectLoopbackOwner(env.abDir, pid);
    expect((await localLeadRequest(local, { kind: "view", visible: true })).ok).toBe(true);
    await waitLeadState(env.app, (s) => s.quiet === true);
    expect((await leadRequest(env.app, pid, { kind: "say", text: "Ask alpha again" })).ok).toBe(true);
    await waitLeadState(env.app, (s) => s.needsYou.some((n: any) => n.kind === "lead_question" && n.taskId === alphaId && n.resolvedAt === undefined));
    await Bun.sleep(3_000);
    expect(env.relay.pushDeliveries()).toHaveLength(2);

    // Released: the next event pushes, and the suppressed one never does.
    expect((await localLeadRequest(local, { kind: "view", visible: false })).ok).toBe(true);
    // Releasing a lease pushes no state frame, so quiet is read again by the next event itself.
    expect((await leadRequest(env.app, pid, { kind: "say", text: "Ask beta again" })).ok).toBe(true);
    await waitCount(3);
    const third = openSealedPush(env.relay.pushDeliveries()[2]!, keys.privateKey);
    expect(third.taskId).toBe(betaId);
    expect(third.body).toBe("Seed beta? Tap to open.");
    await Bun.sleep(2_000);
    expect(env.relay.pushDeliveries()).toHaveLength(3);
  }, 180_000);

  test("a worker question pushes once, with its prompt as the body", async () => {
    const pid = env.projectId;
    const before = env.relay.pushDeliveries().length;

    expect((await leadRequest(env.app, pid, { kind: "say", text: "Start a questioner" })).ok).toBe(true);
    const drafted = await waitLeadState(env.app, (s) => s.tasks.some((t: any) => t.title === "Gamma" && t.state === "draft"));
    const gammaId = drafted.tasks.find((t: any) => t.title === "Gamma").id as string;
    expect((await leadRequest(env.app, pid, { kind: "start_task", taskId: gammaId })).ok).toBe(true);
    const raised = await waitLeadState(env.app, (s) => s.needsYou.some((n: any) => n.kind === "worker_question" && n.resolvedAt === undefined), 40_000);
    // The Lead saw it first and ended its turn without answering; only then does it reach the user.
    expect(raised.needsYou.find((n: any) => n.kind === "worker_question").handedReason).toBe("lead_passed");
    await waitCount(before + 1);
    await Bun.sleep(2_000);

    const fresh = env.relay.pushDeliveries().slice(before)
      .map((d) => openSealedPush(d, keys.privateKey))
      .filter((p) => p.taskId === gammaId);
    expect(fresh).toHaveLength(1);
    expect(fresh[0]!.kind).toBe("lead");
    expect(fresh[0]!.leadEvent).toBe("needs_you");
    expect(fresh[0]!.title).toBe("Gamma needs you");
    expect(fresh[0]!.body).toBe(`${QUESTION_PROMPT} Tap to open.`);
  }, 180_000);

  test("a question the lead answers never pushes", async () => {
    const pid = env.projectId;
    const before = env.relay.pushDeliveries().length;

    expect((await leadRequest(env.app, pid, { kind: "say", text: "Start an answerer" })).ok).toBe(true);
    const drafted = await waitLeadState(env.app, (s) => s.tasks.some((t: any) => t.title === "Delta" && t.state === "draft"));
    const deltaId = drafted.tasks.find((t: any) => t.title === "Delta").id as string;
    // The question is held only between the agent asking and the Lead answering, so every live
    // frame is read as it arrives; a sample taken after the answer would see it already resolved.
    let sawCard = false;
    let sawHeld = false;
    const look = (s: any) => {
      sawCard ||= s.needsYou.some((n: any) => n.taskId === deltaId && n.kind === "worker_question");
      sawHeld ||= s.tasks.some((t: any) => t.id === deltaId && t.questionWithLead);
    };
    // Never matches, so no frame is taken from the queue; it only reads each one as it is delivered.
    void env.app.waitFor((m: any) => {
      if (m.type === "lead:state" && m._streamId === pid) look(m);
      return false;
    }, 60_000).catch(() => {});
    expect((await leadRequest(env.app, pid, { kind: "start_task", taskId: deltaId })).ok).toBe(true);
    await waitSink<any[]>(
      sink,
      "lead-calls.jsonl",
      (calls) => calls.some((c) => c.tool === "answer_agent_question" && c.result?.ok === true),
      40_000,
    );
    look(await waitLeadState(env.app, () => true));
    await Bun.sleep(2_000);

    const fresh = env.relay.pushDeliveries().slice(before)
      .map((d) => openSealedPush(d, keys.privateKey))
      .filter((p) => p.taskId === deltaId);
    expect(fresh).toHaveLength(0);
    // The held question was on the wire while the Lead decided, so a card shown in that window would have been seen.
    expect(sawHeld).toBe(true);
    expect(sawCard).toBe(false);
  }, 180_000);
});
