import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createMessage } from "../../bridge/src/protocol";
import { setupTestEnv } from "../helpers/harness";
import type { LocalTestClient } from "../helpers/local-client";
import { connectLoopbackOwner, initDevelopmentRepo, leadRequest, readSink, waitLeadState, waitSink } from "../support/lead";

/**
 * What the Lead can read back about its agents: the chat of an agent the
 * user wrote to or handed back, and the stored output of a failed proof.
 */

const PROOF_COMMAND = "git ls-files --error-unmatch missing.txt";
const SAY = `Check the repo. You may run ${PROOF_COMMAND} to check it.`;
const USER_LINE = "Please also check the logs";

const cleanups: Array<() => void | Promise<void>> = [];
afterEach(async () => {
  for (const c of cleanups.splice(0).reverse()) await c();
});

function script(sinkDir: string): Record<string, unknown> {
  return {
    lead: [
      {
        on: "the user wrote to agent .* \\(worker (\\S+)\\)",
        capture: { wid: 1 },
        calls: [{ tool: "read_agent_history", args: { workerId: "${wid}" } }],
        reply: "Read what the user told the agent.",
      },
      {
        on: "returned control of the agent[\\s\\S]*Call read_agent_history with worker (\\S+) to see",
        capture: { wid: 1 },
        calls: [{ tool: "read_agent_history", args: { workerId: "${wid}" } }],
        reply: "Read what happened.",
      },
      {
        on: "exited 1 \\(evidence (\\S+)\\)",
        capture: { eid: 1 },
        calls: [
          { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
          { tool: "read_proof_output", args: { evidenceId: "${eid}" } },
          { tool: "read_proof_output", args: { goalId: "${goalId}" } },
        ],
        reply: "Read the proof output.",
      },
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})",
        capture: { mid: 1 },
        calls: [{
          tool: "create_task",
          args: {
            title: "Check the repo",
            short: "Check",
            areas: ["repo"],
            userMessageIds: ["${mid}"],
            goals: [{ title: "Repo checked", quote: "Check the repo", userMessageId: "${mid}", proof: { kind: "commands", commands: [PROOF_COMMAND] } }],
            allowedCommands: [{ command: PROOF_COMMAND, userMessageId: "${mid}" }],
          },
        }],
        reply: "Proposed a task.",
      },
      {
        on: "Task \"Check the repo\" started",
        calls: [{
          tool: "start_worker",
          args: { taskTitle: "Check the repo", tool: "codex", name: "inspector", instruction: "inspect the repo and report" },
        }],
        reply: "Started an agent.",
      },
      {
        on: "Antgrid report for task \"Check the repo\", goal",
        calls: [
          { tool: "get_state", args: {}, save: { goalId: "tasks.0.goals.0.id" } },
          { tool: "run_proof", args: { goalId: "${goalId}" } },
        ],
        reply: "Ran the proof.",
      },
    ],
    worker: {
      sinkDir,
      onPrompt: [
        { on: "inspect the repo", actions: [], reply: "Inspected." },
        { on: USER_LINE, actions: [], reply: "Checked the logs." },
      ],
    },
  };
}

describe("gate: lead reads agent history and proof output", () => {
  test("a direct prompt reports once, a return points at the history, and a failed proof's output is readable", async () => {
    const sink = mkdtempSync(join(tmpdir(), "antgrid-lead-history-"));
    const scriptPath = join(sink, "script.json");
    writeFileSync(scriptPath, JSON.stringify(script(sink)));
    const env = await setupTestEnv({
      fixtureName: "basic",
      env: { ANTGRID_TEST_LEAD_SCRIPT: scriptPath, ANTGRID_EVAL_SINK: join(sink, "sink.txt") },
      prepareProject: initDevelopmentRepo,
    });
    let local: LocalTestClient | undefined;
    cleanups.push(async () => {
      local?.close();
      await env.teardown();
      try { rmSync(sink, { recursive: true, force: true }); } catch { /* handles on Windows */ }
    });
    const { app, projectId } = env;
    const calls = () => readSink(sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
    const named = (tool: string) => calls().filter((c) => c.tool === tool);
    const userWroteReports = () => ((readSink(sink, "lead-prompts.log") as string).match(/the user wrote to agent \S+ \(worker /g) ?? []).length;
    const context = () => JSON.stringify({
      calls: calls().map((c) => [c.tool, c.result?.ok === false ? c.result : "ok"]),
      prompts: (readSink(sink, "lead-prompts.log") as string).slice(-3000),
    });

    expect((await leadRequest(app, projectId, { kind: "open", tool: "claude-code" })).ok).toBe(true);
    await waitLeadState(app, (s) => s.lead?.status === "running");
    expect((await leadRequest(app, projectId, { kind: "say", text: SAY })).ok).toBe(true);
    const drafted = await waitLeadState(app, (s) => s.tasks.some((t: any) => t.state === "draft"));
    const taskId = drafted.tasks.find((t: any) => t.state === "draft").id as string;
    expect((await leadRequest(app, projectId, { kind: "start_task", taskId })).ok).toBe(true);
    const started = await waitLeadState(app, (s) => s.workers.some((w: any) => w.running === true), 60_000);
    const sessionId = started.workers.find((w: any) => w.running === true).sessionId as string;

    // The proof fails on purpose: its output is what the Lead reads back.
    await waitSink<any[]>(sink, "lead-calls.jsonl", (l) => l.filter((c) => c.tool === "read_proof_output").length === 2, 90_000)
      .catch((err) => { throw new Error(`${err.message}; ${context()}`); });
    const [byEvidence, byGoal] = named("read_proof_output");
    expect(byEvidence!.result.ok).toBe(true);
    expect(byEvidence!.result.result.exitCode).toBe(1);
    expect(byEvidence!.result.result.text).toContain("did not match any file");
    expect(byGoal!.result.result.evidenceId).toBe(byEvidence!.result.result.evidenceId);

    const worktrees = await Bun.spawn(["git", "worktree", "list", "--porcelain"], { cwd: env.projectDir, stdout: "pipe" });
    const listing = await new Response(worktrees.stdout).text();
    const checkout = listing.split(/\r?\n\r?\n/).find((b) => b.includes("branch refs/heads/lead/"))?.split(/\r?\n/)[0]?.replace(/^worktree /, "");
    expect(checkout).toBeDefined();

    // A phone cannot type to an agent, and nothing was reported to the Lead for it.
    const refused = app.waitFor((m: any) => m.type === "agent:error" && m.sessionId === sessionId, 10_000);
    app.sendOnStream(projectId, createMessage("agent:prompt", { sessionId, requestId: crypto.randomUUID(), text: "from the phone" }));
    expect(((await refused) as any).error.raw.code).toBe("LEAD_REMOTE_PROMPT");
    expect(named("read_agent_history")).toHaveLength(0);

    local = await connectLoopbackOwner(env.abDir, projectId);
    local.send(createMessage("agent:prompt", { sessionId, requestId: crypto.randomUUID(), text: USER_LINE }));
    await waitSink<any[]>(sink, "lead-calls.jsonl", (l) => l.some((c) => c.tool === "read_agent_history"), 40_000)
      .catch((err) => { throw new Error(`${err.message.slice(0, 80)}; ${context()}`); });
    const first = named("read_agent_history")[0]!;
    expect(first.result.ok).toBe(true);
    const text = first.result.result.text as string;
    expect(first.args.workerId).toBe(sessionId);
    expect(text).toMatch(new RegExp(`^user: ${USER_LINE}`, "m"));
    expect(text).toMatch(/^lead: /m);
    expect(text).not.toContain("from the phone");
    // The agent was told its folder, so the history had a path to hide.
    const pathVariants = [checkout!, checkout!.replaceAll("\\", "/"), checkout!.replaceAll("/", "\\")];
    const workerLog = readSink(sink, `worker-${sessionId}.log`) as string;
    expect(pathVariants.some((v) => workerLog.includes(v))).toBe(true);
    for (const variant of pathVariants) expect(text).not.toContain(variant);
    expect(text).not.toContain("truncated by the bridge");
    expect(named("read_agent_history")).toHaveLength(1);
    expect(workerLog).not.toContain("from the phone");
    expect(userWroteReports()).toBe(1);

    // Handing the agent back tells the Lead where to look.
    await waitLeadState(app, (s) => s.workers.find((w: any) => w.sessionId === sessionId)?.inControl === true);
    expect((await leadRequest(app, projectId, { kind: "return_to_lead", sessionId })).ok).toBe(true);
    await waitSink<any[]>(sink, "lead-calls.jsonl", (l) => l.filter((c) => c.tool === "read_agent_history").length === 2, 40_000)
      .catch((err) => { throw new Error(`${err.message.slice(0, 80)}; ${context()}`); });
    const second = named("read_agent_history")[1]!;
    expect(second.args.workerId).toBe(sessionId);
    expect(second.result.ok).toBe(true);
    expect(userWroteReports()).toBe(1);
  }, 240_000);
});
