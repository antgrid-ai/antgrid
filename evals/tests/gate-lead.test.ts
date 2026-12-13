import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createMessage } from "../../bridge/src/protocol";
import { setMobileAccess, setupTestEnv, type TestEnv } from "../helpers/harness";
import {
  busCallAs, initDevelopmentRepo, leadRequest, loopbackAs, postLeadToolAs, readSink, waitLeadState, waitSink,
} from "../support/lead";
import { SINK_SCRIPT, SINK_SCRIPT_NAME, sinkRunId } from "../support/session-bus";
import { TestApp } from "../helpers/test-app";

/**
 * Every Lead path through the real route, store and gate, with scripted
 * agents standing in for the models. The scripts are what the Lead "decides";
 * everything the bridge does with those decisions is real.
 */

const USER_TEXT = "Add a hello note to the project. You may run bun run check to check it.";
const ALLOWED = "bun run check";

interface Ask { command: string; exact?: boolean; offerAlways?: boolean }

function scriptFor(sinkDir: string, workerAsks: Ask[]): Record<string, unknown> {
  return {
    lead: [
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
            plan: [{ goal: 0, text: "Write the note" }],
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
          ...workerAsks.map((a) => ({ ask: { command: a.command, offerAlways: a.offerAlways ?? true, ...(a.exact === undefined ? {} : { exact: a.exact }) } })),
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

async function boot(workerAsks: Ask[] = [], prepare: (dir: string) => Promise<void> = initDevelopmentRepo): Promise<Rig> {
  const sink = mkdtempSync(join(tmpdir(), "antgrid-lead-sink-"));
  const scriptPath = join(sink, "script.json");
  writeFileSync(scriptPath, JSON.stringify(scriptFor(sink, workerAsks)));
  const env = await setupTestEnv({
    fixtureName: "basic",
    env: { ANTGRID_LEAD: "1", ANTGRID_TEST_LEAD_SCRIPT: scriptPath, ANTGRID_EVAL_SINK: join(sink, "sink.txt") },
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
async function startWorkerTask(r: Rig): Promise<string> {
  await openLead(r);
  const said = await leadRequest(r.env.app, r.projectId, { kind: "say", text: USER_TEXT });
  expect(said.ok).toBe(true);
  const drafted = await waitLeadState(r.env.app, (s) => s.tasks.some((t: any) => t.state === "draft"));
  const taskId = drafted.tasks.find((t: any) => t.state === "draft").id as string;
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
