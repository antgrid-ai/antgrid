import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setupTestEnv, type TestEnv } from "../helpers/harness";
import { initDevelopmentRepo, leadRequest, readSink, waitLeadState, waitSink } from "../support/lead";

/**
 * A new branch for several tasks, from the cut to the pull request: the
 * bridge cuts the branch without touching the user's folder, merges each task
 * into it by moving the ref, offers Create PR once every task is done, and
 * lets exactly the push and the pull request the tap asked for through.
 */

const SAY =
  "Add a.txt and then add b.txt, all on a new branch feature/dark. Workers may run git ls-files --error-unmatch a.txt and git ls-files --error-unmatch b.txt to check them.";
const BRANCH = "feature/dark";
const PR_LINK = "https://github.com/antgrid/eval/pull/7";
const PR_TITLE = `Open pull request for ${BRANCH}`;
const PUSH = `git push origin ${BRANCH}`;
const PR_CREATE = `gh pr create --base development --head ${BRANCH} --fill`;
const PR_CREATE_TITLED = `gh pr create --base development --head ${BRANCH} --title x`;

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

const lines = (rows: Array<{ optionKind: string }>) => rows.map((r) => r.optionKind).filter((k) => k !== "pending");

function commitFile(path: string): Array<Record<string, unknown>> {
  return [
    { write: { path, content: "x\n" } },
    { git: ["add", path] },
    { git: ["commit", "-m", `Add ${path}`] },
  ];
}

/** One task per file, both landing on one new branch; each is proved, merged and finished by the scripted Lead. */
function taskRules(): Array<Record<string, unknown>> {
  const rule = (title: string, goal: string, index: number) => [
    {
      on: `Antgrid report for task "${title}", goal`,
      calls: [
        { tool: "get_state", args: {}, save: { goalId: `tasks.${index}.goals.0.id` } },
        { tool: "run_proof", args: { goalId: "${goalId}" } },
      ],
      reply: "Ran the proof.",
    },
    {
      on: `Proof for goal "${goal}".*Fresh\\.`,
      calls: [
        { tool: "get_state", args: {}, save: { taskId: `tasks.${index}.id`, workerId: `tasks.${index}.workers.0.workerId` } },
        { tool: "mark_goal_done", args: { taskTitle: title, goalTitle: goal, summary: `${goal} proven` } },
        { tool: "integrate", args: { taskId: "${taskId}", workerId: "${workerId}" } },
      ],
      reply: "Asked for the merge.",
    },
    {
      on: `Task "${title}" started`,
      calls: [{
        tool: "start_worker",
        args: { taskTitle: title, tool: "codex", name: title.toLowerCase().replace(" ", "-"), instruction: `add the file for ${title}` },
      }],
      reply: "Started an agent.",
    },
  ];
  return [...rule("Dark A", "File A tracked", 0), ...rule("Dark B", "File B tracked", 1)];
}

function landScript(sinkDir: string): Record<string, unknown> {
  const task = (title: string, file: string, quote: string, goal: string) => ({
    tool: "create_task",
    args: {
      title,
      short: title,
      areas: ["dark"],
      userMessageIds: ["${mid}"],
      newBranch: { name: BRANCH, userMessageId: "${mid}" },
      goals: [
        { title: goal, quote, userMessageId: "${mid}", proof: { kind: "commands", commands: [`git ls-files --error-unmatch ${file}`] } },
        { title: `Merged into ${BRANCH}`, quote, userMessageId: "${mid}", proof: { kind: "merge" } },
      ],
      allowedCommands: [{ command: `git ls-files --error-unmatch ${file}`, userMessageId: "${mid}" }],
    },
  });
  return {
    lead: [
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})",
        capture: { mid: 1 },
        calls: [task("Dark A", "a.txt", "Add a.txt", "File A tracked"), task("Dark B", "b.txt", "add b.txt", "File B tracked")],
        reply: "Proposed two tasks.",
      },
      ...taskRules(),
      {
        on: "pressed Create PR for",
        calls: [{
          tool: "start_worker",
          args: { taskTitle: PR_TITLE, tool: "codex", name: "publisher", instruction: "publish-step: push the branch and open the pull request" },
        }],
        reply: "Started the publisher.",
      },
      {
        // Titles are sanitised in what the Lead reads, so the slash is not literal there.
        on: "Antgrid report for task \"Open pull request for feature.dark\", goal",
        calls: [{
          tool: "mark_goal_done",
          args: { taskTitle: PR_TITLE, goalTitle: `The pull request for ${BRANCH} is open`, summary: "Pull request opened", quoteLastReport: true },
        }],
        reply: "Marked the pull request done.",
      },
    ],
    worker: {
      sinkDir,
      onPrompt: [
        { on: "add the file for Dark A", actions: commitFile("a.txt"), reply: "Committed a.txt." },
        { on: "add the file for Dark B", actions: commitFile("b.txt"), reply: "Committed b.txt." },
        {
          on: "publish-step",
          actions: [
            { ask: { command: PUSH, offerAlways: false } },
            { ask: { command: PR_CREATE, offerAlways: false } },
            { git: ["push", "origin", BRANCH] },
            { ask: { command: PR_CREATE_TITLED, offerAlways: false } },
          ],
          reply: `Opened the pull request: ${PR_LINK}`,
        },
      ],
    },
  };
}

interface Rig {
  env: TestEnv;
  sink: string;
  origin: string;
}

async function boot(script: (sink: string) => Record<string, unknown>): Promise<Rig> {
  const sink = mkdtempSync(join(tmpdir(), "antgrid-lead-land-"));
  const origin = mkdtempSync(join(tmpdir(), "antgrid-lead-origin-")).replace(/\\/g, "/");
  await git(origin, ["init", "--bare"]);
  const scriptPath = join(sink, "script.json");
  writeFileSync(scriptPath, JSON.stringify(script(sink)));
  const env = await setupTestEnv({
    fixtureName: "basic",
    env: { ANTGRID_TEST_LEAD_SCRIPT: scriptPath, ANTGRID_EVAL_SINK: join(sink, "sink.txt") },
    prepareProject: async (dir) => {
      await initDevelopmentRepo(dir);
      await git(dir, ["remote", "add", "origin", origin]);
    },
  });
  cleanups.push(async () => {
    await env.teardown();
    for (const d of [sink, origin]) {
      try { rmSync(d, { recursive: true, force: true }); } catch { /* handles on Windows */ }
    }
  });
  return { env, sink, origin };
}

const calls = (r: Rig) => readSink(r.sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;
const refusals = (r: Rig) => JSON.stringify({
  calls: calls(r).map((c) => [c.tool, c.result?.ok === false ? c.result : "ok"]),
  prompts: (readSink(r.sink, "lead-prompts.log") as string).slice(-2500),
});
const taskNamed = (title: string) => (s: any) => s.tasks.find((t: any) => t.title === title);

async function startDraft(r: Rig, title: string): Promise<void> {
  const { app, projectId } = r.env;
  const drafted = await waitLeadState(app, (s) => taskNamed(title)(s)?.state === "draft");
  const started = await leadRequest(app, projectId, { kind: "start_task", taskId: taskNamed(title)(drafted).id });
  expect(started.ok).toBe(true);
}

async function waitDone(r: Rig, title: string): Promise<any> {
  return waitLeadState(r.env.app, (s) => taskNamed(title)(s)?.state === "done", 120_000)
    .catch((err) => { throw new Error(`${err.message}; refused lead calls: ${refusals(r)}`); });
}

describe("gate: lead new branch to pull request", () => {
  test("two tasks land on one new branch, the folder stays put, and Create PR pushes and opens through the gate", async () => {
    const r = await boot(landScript);
    const { env } = r;
    const { app, projectId, projectDir } = env;
    const initial = await git(projectDir, ["rev-parse", "development"]);

    expect((await leadRequest(app, projectId, { kind: "open", tool: "claude-code" })).ok).toBe(true);
    await waitLeadState(app, (s) => s.lead?.status === "running");
    expect((await leadRequest(app, projectId, { kind: "say", text: SAY })).ok).toBe(true);

    await startDraft(r, "Dark A");
    expect(await git(projectDir, ["rev-parse", BRANCH])).toBe(initial);
    expect(await git(projectDir, ["symbolic-ref", "--short", "HEAD"])).toBe("development");
    expect(await git(projectDir, ["status", "--porcelain=v1", "-uall"])).toBe("");

    await waitDone(r, "Dark A");
    await startDraft(r, "Dark B");
    const finished = await waitDone(r, "Dark B");

    // The branch moved by ref only: the folder keeps its branch, files and state.
    expect(await git(projectDir, ["rev-parse", "development"])).toBe(initial);
    expect(await git(projectDir, ["symbolic-ref", "--short", "HEAD"])).toBe("development");
    expect(existsSync(join(projectDir, "a.txt"))).toBe(false);
    expect(existsSync(join(projectDir, "b.txt"))).toBe(false);
    expect(await git(projectDir, ["status", "--porcelain=v1", "-uall"])).toBe("");
    expect(await git(projectDir, ["show", `${BRANCH}:a.txt`])).toBe("x");
    expect(await git(projectDir, ["show", `${BRANCH}:b.txt`])).toBe("x");
    for (const title of ["Dark A", "Dark B"]) {
      const got = await leadRequest(app, projectId, { kind: "get_task", taskId: taskNamed(title)(finished).id });
      expect(got.ok).toBe(true);
    }

    const ready = await waitLeadState(app, (s) => s.landings?.some((l: any) => l.branch === BRANCH && l.state === "ready"), 60_000);
    const landing = ready.landings.find((l: any) => l.branch === BRANCH);
    expect(landing.landedCount).toBe(2);
    await waitSink<string>(r.sink, "lead-prompts.log", (t) => t.includes(`landing on "${BRANCH}" is done`), 30_000);

    const created = await leadRequest(app, projectId, { kind: "create_pr", landingId: landing.id });
    expect(created.ok).toBe(true);
    const publishTaskId = created.result!.taskId as string;
    const withPublisher = await waitLeadState(app, (s) => s.workers.some((w: any) => w.taskId === publishTaskId), 60_000)
      .catch((err) => { throw new Error(`${err.message}; refused lead calls: ${refusals(r)}`); });
    const workerId = withPublisher.workers.find((w: any) => w.taskId === publishTaskId).sessionId as string;

    // The push and the pull request the tap asked for pass; a variant of the pull request is held.
    const held = await waitLeadState(app, (s) => s.approvals.some((a: any) => a.state === "open"), 60_000);
    const open = held.approvals.find((a: any) => a.state === "open");
    expect(open.command).toBe(PR_CREATE_TITLED);
    const permissions = () => readSink(r.sink, `worker-${workerId}-permissions.jsonl`) as Array<{ command: string; optionKind: string }>;
    expect(permissions().filter((p) => p.optionKind !== "pending")).toEqual([
      { command: PUSH, optionKind: "allow_once" },
      { command: PR_CREATE, optionKind: "allow_once" },
    ]);
    expect((await leadRequest(app, projectId, { kind: "answer_approval", approvalId: open.id, decision: "deny" })).ok).toBe(true);
    await waitSink(r.sink, `worker-${workerId}-permissions.jsonl`, (l: any[]) => lines(l).length === 3, 30_000);
    expect(lines(permissions())).toEqual(["allow_once", "allow_once", "reject"]);

    // The push went through the worker's own git action; the report's link is what the landing records.
    expect(await git(r.origin, ["rev-parse", `refs/heads/${BRANCH}`])).toBe(await git(projectDir, ["rev-parse", BRANCH]));
    const published = await waitLeadState(
      app,
      (s) => s.landings.some((l: any) => l.branch === BRANCH && l.state === "published" && l.publish?.prUrl === PR_LINK),
      90_000,
    ).catch((err) => { throw new Error(`${err.message}; refused lead calls: ${refusals(r)}`); });
    expect(published.landings.find((l: any) => l.branch === BRANCH).publish.taskId).toBe(publishTaskId);
    expect(calls(r).filter((c) => c.tool === "mark_goal_done" && c.result?.ok === true)).toHaveLength(3);
  }, 420_000);

  test("an ordinary task's worker asking to push development is held for the user", async () => {
    const r = await boot((sinkDir) => ({
      lead: [
        {
          on: "\\[Antgrid · message ([0-9a-f-]{36})",
          capture: { mid: 1 },
          calls: [{
            tool: "create_task",
            args: {
              title: "Plain",
              short: "Plain",
              areas: ["plain"],
              userMessageIds: ["${mid}"],
              goals: [{ title: "Plain done", quote: "Add a plain note", userMessageId: "${mid}", proof: { kind: "report" } }],
              allowedCommands: [],
            },
          }],
          reply: "Proposed a task.",
        },
        {
          on: "Task \"Plain\" started",
          calls: [{ tool: "start_worker", args: { taskTitle: "Plain", tool: "codex", name: "plain", instruction: "push-step: send the work" } }],
          reply: "Started an agent.",
        },
      ],
      worker: {
        sinkDir,
        onPrompt: [{ on: "push-step", actions: [{ ask: { command: "git push origin development", offerAlways: false } }], reply: "Pushed." }],
      },
    }));
    const { app, projectId } = r.env;
    expect((await leadRequest(app, projectId, { kind: "open", tool: "claude-code" })).ok).toBe(true);
    await waitLeadState(app, (s) => s.lead?.status === "running");
    expect((await leadRequest(app, projectId, { kind: "say", text: "Add a plain note to the project." })).ok).toBe(true);
    await startDraft(r, "Plain");
    const state = await waitLeadState(app, (s) => s.approvals.some((a: any) => a.state === "open"), 60_000)
      .catch((err) => { throw new Error(`${err.message}; refused lead calls: ${refusals(r)}`); });
    expect(state.approvals.find((a: any) => a.state === "open").command).toBe("git push origin development");
    const workerId = state.workers[0].sessionId as string;
    expect(lines(readSink(r.sink, `worker-${workerId}-permissions.jsonl`) as any[])).toEqual([]);
    expect(await git(r.origin, ["for-each-ref"])).toBe("");
  }, 180_000);
});
