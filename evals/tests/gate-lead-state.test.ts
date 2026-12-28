import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setupTestEnv, type TestEnv } from "../helpers/harness";
import {
  getLeadToolResult, initDevelopmentRepo, leadPrompts, leadRequest, waitLeadState, waitSink,
} from "../support/lead";

/**
 * What the Lead is handed: a report and an event carry Antgrid's record of the
 * task they name, and the user's own message never does.
 */

const USER_TEXT = "Write the hello note into the project.";
// The goal expects "it is done." too, and a report's state block carries that text.
const isDoneEvent = (p: string) => p.includes("Task \"Write the hello note\" is done.") && p.includes("----- BEGIN STATE");

function leadScript(sinkDir: string): Record<string, unknown> {
  return {
    worker: {
      sinkDir,
      onPrompt: [{
        on: "write the hello note",
        actions: [
          { write: { path: "hello.txt", content: "hello\n" } },
          { git: ["add", "hello.txt"] },
          { git: ["commit", "-m", "Add hello note"] },
        ],
        reply: "Wrote and committed the note.",
      }],
    },
    lead: [
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})",
        capture: { mid: 1 },
        calls: [{
          tool: "create_task",
          args: {
            title: "Write the hello note",
            short: "Hello note",
            areas: ["docs"],
            userMessageIds: ["${mid}"],
            goals: [{
              title: "Hello note",
              quote: "Write the hello note into the project",
              userMessageId: "${mid}",
              expects: "The report says it is done.", proof: { kind: "report" },
            }],
          },
        }],
        reply: "Proposed a task.",
      },
      {
        on: "Task \"[^\"]*\" started",
        calls: [
          { tool: "get_state", args: {}, save: { taskId: "tasks.0.id", goalId: "tasks.0.goals.0.id" } },
          {
            tool: "start_worker",
            args: { taskId: "${taskId}", tool: "claude-code", name: "hello-worker", instruction: "write the hello note" },
          },
        ],
        reply: "Started an agent.",
      },
      // Matches only a report that carries its state block, so a missing block fails the test.
      {
        on: "END REPORT -----\\n\\n[^\\n]*\\n----- BEGIN STATE[\\s\\S]*Goals:\\n- goal [^ ]+ \\([^)]*\\): Hello note",
        calls: [
          { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
          { tool: "mark_goal_done", args: { goalId: "${goalId}", summary: "Hello note written", citation: "committed the note" } },
        ],
        reply: "Marked the goal done.",
      },
    ],
  };
}

describe("gate: lead state block", () => {
  let env: TestEnv;
  let sink: string;

  beforeAll(async () => {
    sink = mkdtempSync(join(tmpdir(), "antgrid-lead-state-"));
    const scriptPath = join(sink, "script.json");
    writeFileSync(scriptPath, JSON.stringify(leadScript(sink)));
    env = await setupTestEnv({
      fixtureName: "basic",
      env: { ANTGRID_TEST_LEAD_SCRIPT: scriptPath, ANTGRID_EVAL_SINK: join(sink, "sink.txt") },
      prepareProject: initDevelopmentRepo,
    });
  }, 120_000);

  afterAll(async () => {
    await env?.teardown();
    try { rmSync(sink, { recursive: true, force: true }); } catch { /* handles on Windows */ }
  });

  test("a report and the done event carry the task's state, and the user's message does not", async () => {
    const { app, projectId } = env;
    expect((await leadRequest(app, projectId, { kind: "open", tool: "claude-code" })).ok).toBe(true);
    await waitLeadState(app, (s) => s.lead?.status === "running");
    expect((await leadRequest(app, projectId, { kind: "say", text: USER_TEXT })).ok).toBe(true);
    const drafted = await waitLeadState(app, (s) => s.tasks.some((t: any) => t.state === "draft"));
    const taskId = drafted.tasks.find((t: any) => t.state === "draft").id as string;
    expect((await leadRequest(app, projectId, { kind: "start_task", taskId })).ok).toBe(true);
    await waitLeadState(app, (s) => s.tasks[0]?.goals?.[0]?.state === "done", 60_000);
    expect(getLeadToolResult(sink, "mark_goal_done")!.result.ok).toBe(true);

    const done = await waitSink<string>(
      sink,
      "lead-prompts.log",
      (log) => log.split("\n---\n").some(isDoneEvent),
      40_000,
    );
    expect(done.length).toBeGreaterThan(0);

    const prompts = leadPrompts(sink);
    const report = prompts.find((p) => p.startsWith("Antgrid report for task \""))!;
    expect(report).toBeDefined();
    const block = report.slice(report.indexOf("----- BEGIN STATE"));
    expect(block).toContain(`(task ${taskId})`);
    expect(block).toContain("base development");

    const user = prompts.filter((p) => p.startsWith("[Antgrid · message"));
    expect(user.length).toBeGreaterThan(0);
    for (const p of user) expect(p).not.toContain("BEGIN STATE");

    const finished = prompts.find(isDoneEvent)!;
    const head = finished.slice(finished.indexOf("----- BEGIN STATE")).split("\n").find((l) => l.includes("(task "))!;
    expect(head).toContain(`(task ${taskId}) · Ready for review`);
  }, 180_000);
});
