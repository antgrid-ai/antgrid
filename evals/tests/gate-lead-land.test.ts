import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setupTestEnv, type TestEnv } from "../helpers/harness";
import { initDevelopmentRepo, leadRequest, readSink, waitLeadState, waitSink } from "../support/lead";

/**
 * A task on a new branch, from the user's words to a merge: the worker's own
 * copy is on the named branch, the finished task makes the Lead ask the user
 * how it ends, the answer becomes a merge goal on the same task, the worker
 * merges and reports, and the Lead proves the goal from the report and git.
 * Nothing but the worker touches a branch.
 */

const SAY = "Add a.txt on a new branch feature/dark.";
const BRANCH = "feature/dark";
const TARGET = "release";
const MERGE_ANSWER = `Merge locally into ${TARGET}`;
const TITLE = "Dark A";
const FILE_GOAL = "File A added";
const MERGE_GOAL = `Merged into ${TARGET}`;

const cleanups: Array<() => void | Promise<void>> = [];
afterEach(async () => {
  for (const c of cleanups.splice(0).reverse()) await c();
});

async function git(cwd: string, args: string[]): Promise<string> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
  const [out, err] = await Promise.all([new Response(proc.stdout).text(), new Response(proc.stderr).text()]);
  if ((await proc.exited) !== 0) throw new Error(`git ${args.join(" ")}: ${err}`);
  return out.trim();
}

function landScript(sinkDir: string): Record<string, unknown> {
  return {
    lead: [
      {
        on: `Task "${TITLE}" is done`,
        calls: [
          { tool: "get_state", args: {}, save: { taskId: "tasks.0.id" } },
          {
          tool: "ask_user",
          args: {
            taskId: "${taskId}",
            aboutMessageIds: [],
            questions: [{
              text: `How should ${TITLE} end?`,
              options: [{ label: MERGE_ANSWER, recommended: true }, { label: "Open a pull request into development" }, { label: "Leave it on its branch" }],
            }],
          },
          },
        ],
        reply: "Asked how it ends.",
      },
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nAdd a\\.txt",
        capture: { mid: 1 },
        calls: [{
          tool: "create_task",
          args: {
            title: TITLE,
            short: TITLE,
            areas: ["dark"],
            userMessageIds: ["${mid}"],
            newBranch: { name: BRANCH, userMessageId: "${mid}" },
            goals: [{
              title: FILE_GOAL,
              quote: "Add a.txt",
              userMessageId: "${mid}",
              expects: "The report says a.txt is committed on the branch.",
              proof: { kind: "report" },
            }],
          },
        }],
        reply: "Proposed the task.",
      },
      {
        on: `\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*answer to your question 1[^\\]]*\\]\\n${MERGE_ANSWER}`,
        capture: { aid: 1 },
        calls: [
          { tool: "get_state", args: {}, save: { taskId: "tasks.0.id" } },
          {
            tool: "add_goal",
            args: {
              taskId: "${taskId}",
              title: MERGE_GOAL,
              quote: MERGE_ANSWER,
              userMessageId: "${aid}",
              expects: `The report says the branch is merged into ${TARGET} and names the commit ${TARGET} points at.`,
              proof: { kind: "merge", into: TARGET },
            },
          },
        ],
        reply: "Added the merge goal.",
      },
      {
        on: `Task "${TITLE}" started`,
        calls: [{
          tool: "start_worker",
          args: { taskTitle: TITLE, tool: "codex", name: "dark-a", instruction: `add the file for ${TITLE}` },
        }],
        reply: "Started an agent.",
      },
      {
        on: `Antgrid report for task "${TITLE}", goal\\(s\\) .*${MERGE_GOAL}`,
        calls: [
          { tool: "read_git", args: { args: ["rev-parse", "--verify", TARGET] } },
          { tool: "mark_goal_done", args: { taskTitle: TITLE, goalTitle: MERGE_GOAL, summary: `Merged into ${TARGET}`, quoteLastReport: true } },
        ],
        reply: "Checked the merge and marked it done.",
      },
      {
        on: `Antgrid report for task "${TITLE}", goal`,
        calls: [{
          tool: "mark_goal_done",
          args: { taskTitle: TITLE, goalTitle: FILE_GOAL, summary: "a.txt committed", quoteLastReport: true },
        }],
        reply: "Marked the file goal done.",
      },
    ],
    worker: {
      sinkDir,
      onPrompt: [
        {
          on: `add the file for ${TITLE}`,
          actions: [
            { write: { path: "a.txt", content: "x\n" } },
            { git: ["add", "a.txt"] },
            { git: ["commit", "-m", "Add a.txt"] },
          ],
          reply: "Committed a.txt on the branch.",
        },
        {
          on: TARGET,
          actions: [{ git: ["push", ".", `HEAD:refs/heads/${TARGET}`] }],
          reply: `Merged ${BRANCH} into ${TARGET}.`,
        },
      ],
    },
  };
}

interface Rig {
  env: TestEnv;
  sink: string;
}

async function boot(script: (sink: string) => Record<string, unknown>): Promise<Rig> {
  const sink = mkdtempSync(join(tmpdir(), "antgrid-lead-land-"));
  const scriptPath = join(sink, "script.json");
  writeFileSync(scriptPath, JSON.stringify(script(sink)));
  const env = await setupTestEnv({
    fixtureName: "basic",
    env: { ANTGRID_TEST_LEAD_SCRIPT: scriptPath, ANTGRID_EVAL_SINK: join(sink, "sink.txt") },
    prepareProject: initDevelopmentRepo,
  });
  cleanups.push(async () => {
    await env.teardown();
    try { rmSync(sink, { recursive: true, force: true }); } catch { /* handles on Windows */ }
  });
  return { env, sink };
}

const calls = (r: Rig) => readSink(r.sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
const refusals = (r: Rig) => JSON.stringify({
  calls: calls(r).map((c) => [c.tool, c.result?.ok === false ? c.result : "ok"]),
  prompts: (readSink(r.sink, "lead-prompts.log") as string).slice(-2500),
});

describe("gate: lead new branch to a local merge", () => {
  test("a new-branch task's agent works on the named branch, a done task asks how it ends, and the agent's merge is proved from its report and git", async () => {
    const r = await boot(landScript);
    const { app, projectId, projectDir } = r.env;
    const initial = await git(projectDir, ["rev-parse", "development"]);

    expect((await leadRequest(app, projectId, { kind: "open", tool: "claude-code" })).ok).toBe(true);
    await waitLeadState(app, (s) => s.lead?.status === "running");
    expect((await leadRequest(app, projectId, { kind: "say", text: SAY })).ok).toBe(true);

    const drafted = await waitLeadState(app, (s) => s.tasks.some((t: any) => t.title === TITLE && t.state === "draft"));
    const draft = drafted.tasks.find((t: any) => t.title === TITLE);
    expect(draft.newBranch.name).toBe(BRANCH);
    expect(draft.goals[0].expects).toContain("a.txt");
    const taskId = draft.id as string;
    expect((await leadRequest(app, projectId, { kind: "start_task", taskId })).ok).toBe(true);

    // The agent's own copy carries the user's branch name; the bridge cut nothing in the folder.
    const withWorker = await waitLeadState(app, (s) => s.workers.some((w: any) => w.taskId === taskId), 60_000);
    expect(withWorker.workers.find((w: any) => w.taskId === taskId).branch).toBe(BRANCH);
    expect(withWorker.landings).toBeUndefined();

    const asked = await waitLeadState(
      app,
      (s) => s.needsYou.some((n: any) => n.kind === "lead_question" && n.taskId === taskId && n.resolvedAt === undefined),
      120_000,
    ).catch((err) => { throw new Error(`${err.message}; refused lead calls: ${refusals(r)}`); });
    const card = asked.needsYou.find((n: any) => n.kind === "lead_question" && n.taskId === taskId);
    expect(asked.tasks.find((t: any) => t.id === taskId).state).toBe("done");
    expect(await git(projectDir, ["show", `${BRANCH}:a.txt`])).toBe("x");
    expect(await git(projectDir, ["rev-parse", "development"])).toBe(initial);
    expect(existsSync(join(projectDir, "a.txt"))).toBe(false);
    expect(await git(projectDir, ["status", "--porcelain=v1", "-uall"])).toBe("");
    // An ending happens on the user's answer only.
    expect(calls(r).some((c) => c.tool === "add_goal")).toBe(false);

    expect((await leadRequest(app, projectId, {
      kind: "answer_needs_you", needsYouId: card.id, choice: "answer", answers: [{ questionId: "q1", optionId: "a" }],
    })).ok).toBe(true);

    const finished = await waitLeadState(
      app,
      (s) => {
        const t = s.tasks.find((x: any) => x.id === taskId);
        return t?.state === "done" && t.goals.length === 2 && t.goals.every((g: any) => g.state === "done");
      },
      180_000,
    ).catch((err) => { throw new Error(`${err.message}; refused lead calls: ${refusals(r)}`); });
    const merge = finished.tasks.find((t: any) => t.id === taskId).goals.find((g: any) => g.proofKind === "merge");
    expect(merge.title).toBe(MERGE_GOAL);

    // The worker moved the branch; the bridge only fetched facts for the Lead.
    const tip = await git(projectDir, ["rev-parse", BRANCH]);
    expect(await git(projectDir, ["rev-parse", TARGET])).toBe(tip);
    expect(await git(projectDir, ["rev-parse", "development"])).toBe(initial);
    const read = calls(r).find((c) => c.tool === "read_git")!;
    expect(read.result.ok).toBe(true);
    expect(read.result.result.stdout.trim()).toBe(tip);
    expect(calls(r).find((c) => c.tool === "add_goal")!.result.ok).toBe(true);
    expect(calls(r).filter((c) => c.tool === "mark_goal_done" && c.result?.ok === true)).toHaveLength(2);
    expect(calls(r).filter((c) => c.tool === "start_worker")).toHaveLength(1);
    await waitSink<string>(r.sink, "lead-prompts.log", (t) => t.includes(`Task "${TITLE}" is done`), 10_000);
  }, 420_000);
});
