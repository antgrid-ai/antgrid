import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setupTestEnv, type TestEnv } from "../helpers/harness";
import type { LocalTestClient } from "../helpers/local-client";
import {
  connectLoopbackOwner, initDevelopmentRepo, leadRequest, localLeadRequest, readSink, waitLeadState, waitSink,
} from "../support/lead";

/**
 * Stepping in on a lead's agent and returning it: only the computer steps in,
 * a phone can hand control back. While the user holds the agent the Lead's
 * messages are refused and never reach it, and once control is handed back
 * the Lead is told and its next message is delivered.
 */

function leadScript(sinkDir: string): Record<string, unknown> {
  return {
    worker: { sinkDir, onPrompt: [] },
    lead: [
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})[\\s\\S]*Start a helper",
        capture: { mid: 1 },
        calls: [{
          tool: "create_task",
          args: {
            title: "Helper",
            short: "Helper",
            areas: ["helper"],
            userMessageIds: ["${mid}"],
            goals: [{ title: "Helper done", quote: "Start a helper", userMessageId: "${mid}", proof: { kind: "report" } }],
            allowedCommands: [],
            plan: [{ goal: 0, text: "Help" }],
          },
        }],
        reply: "Drafted.",
      },
      {
        on: "Task \"Helper\" started",
        calls: [
          { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", goalId: "tasks.0.goals.0.id" } },
          {
            tool: "start_worker",
            args: {
              taskId: "${taskId}",
              goalIds: ["${goalId}"],
              tool: "claude-code",
              name: "helper",
              instruction: "Wait for instructions.",
            },
          },
        ],
        reply: "Started.",
      },
      {
        on: "took control of the agent on task \"Helper\"",
        calls: [
          { tool: "get_state", args: {}, save: { workerId: "tasks.0.workers.0.workerId" } },
          { tool: "send_to_worker", args: { workerId: "${workerId}", text: "Line while you hold it." } },
        ],
        reply: "Waiting.",
      },
      {
        on: "returned control of the agent on task \"Helper\"",
        calls: [
          { tool: "get_state", args: {}, save: { workerId: "tasks.0.workers.0.workerId" } },
          { tool: "send_to_worker", args: { workerId: "${workerId}", text: "Line after return." } },
        ],
        reply: "Continuing.",
      },
    ],
  };
}

describe("gate: step in and return", () => {
  let env: TestEnv;
  let sink: string;
  let local: LocalTestClient | undefined;

  beforeAll(async () => {
    sink = mkdtempSync(join(tmpdir(), "antgrid-lead-step-in-"));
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

  test("only the computer steps in; the lead's messages wait it out and flow again after a phone hands control back", async () => {
    const { app, projectId } = env;
    expect((await leadRequest(app, projectId, { kind: "open", tool: "claude-code" })).ok).toBe(true);
    await waitLeadState(app, (s) => s.lead?.status === "running");
    expect((await leadRequest(app, projectId, { kind: "say", text: "Start a helper" })).ok).toBe(true);
    const drafted = await waitLeadState(app, (s) => s.tasks.some((t: any) => t.state === "draft"));
    const taskId = drafted.tasks.find((t: any) => t.state === "draft").id as string;
    expect((await leadRequest(app, projectId, { kind: "start_task", taskId })).ok).toBe(true);
    const started = await waitLeadState(app, (s) => s.workers.some((w: any) => w.running === true), 40_000);
    const sessionId = started.workers.find((w: any) => w.running === true).sessionId as string;
    const workerLog = `worker-${sessionId}.log`;

    const remoteStepIn = await leadRequest(app, projectId, { kind: "step_in", sessionId });
    expect(remoteStepIn.ok).toBe(false);
    expect(remoteStepIn.error?.code).toBe("LEAD_ROW_LOCKED");
    const afterRefusal = await waitLeadState(app, () => true);
    expect(afterRefusal.workers.find((w: any) => w.sessionId === sessionId).inControl).toBe(false);

    local = await connectLoopbackOwner(env.abDir, projectId);
    expect((await localLeadRequest(local, { kind: "step_in", sessionId })).ok).toBe(true);
    await waitLeadState(app, (s) => s.workers.find((w: any) => w.sessionId === sessionId)?.inControl === true);

    const refused = await waitSink<any[]>(
      sink,
      "lead-calls.jsonl",
      (calls) => calls.some((c) => c.tool === "send_to_worker" && c.result?.error?.code === "WORKER_BUSY_USER"),
      40_000,
    );
    expect(refused.some((c) => c.args?.text === "Line while you hold it.")).toBe(true);
    expect(readSink(sink, workerLog)).not.toContain("Line while you hold it.");

    // Over the remote peer path, so it passes the same attach and remote-access checks as a phone.
    expect((await leadRequest(app, projectId, { kind: "return_to_lead", sessionId })).ok).toBe(true);
    await waitLeadState(app, (s) => s.workers.find((w: any) => w.sessionId === sessionId)?.inControl === false);

    await waitSink<string>(sink, workerLog, (log) => log.includes("Line after return."), 40_000);
  }, 180_000);
});
