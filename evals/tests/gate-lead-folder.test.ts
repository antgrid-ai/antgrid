import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { TestApp } from "../helpers/test-app";
import { leadRequest } from "../support/lead";
import { diagnostics, git, leadCalls, leadPromptLog, leadRigs, openLead, refusalOf, say, waitCall, waitState, workerLog } from "../support/lead-rig";

/**
 * A task that works in the user's own folder, started by the Lead on the user's
 * words: no copy, no branch, an agent told to change nothing, and a finished task
 * that keeps its answer and proposes its fix as a suggestion instead of asking how
 * it ends. Closing it leaves the folder as it was and the answer readable.
 */

const SAY = "Look into why the parser drops the last line. Change nothing.";
const TITLE = "Parser check";
const GOAL = "Cause found";
const QUOTE = "Look into why the parser drops the last line";
const CAUSE = "The parser drops the last line when the file has no trailing newline.";
/** The middle of a report this long does not reach the Lead, so only the kept answer can hold it. */
const MIDDLE = "The split happens in readLines.";
const FILLER = "The other callers were read and are not affected.\n".repeat(200);
const REPORT = `${CAUSE}\n${FILLER}${MIDDLE}\n${FILLER}Not verified: none\nNot done: the fix, which I was told not to make`;

const rigs = leadRigs("lead-folder");
afterEach(() => rigs.teardown());

function script(sink: string): Record<string, unknown> {
  return {
    lead: [
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nLook into",
        capture: { mid: 1 },
        calls: [
          {
            tool: "create_task",
            args: {
              title: TITLE, short: TITLE, areas: ["parser"], userMessageIds: ["${mid}"], noBranch: true,
              goals: [{
                title: GOAL, quote: QUOTE, userMessageId: "${mid}",
                expects: "The report names the cause.", proof: { kind: "report" },
              }],
            },
            save: { taskId: "taskId" },
          },
          { tool: "start_task", args: { taskId: "${taskId}", userMessageId: "${mid}", quote: QUOTE } },
        ],
        reply: "Started the task.",
      },
      {
        on: `Task "${TITLE}" started`,
        calls: [{ tool: "start_worker", args: { taskTitle: TITLE, tool: "claude-code", name: "parser-reader", instruction: "read the parser and say why it drops a line" } }],
        reply: "Started an agent.",
      },
      {
        on: `Antgrid report for task "${TITLE}"`,
        calls: [{ tool: "mark_goal_done", args: { taskTitle: TITLE, goalTitle: GOAL, summary: "Cause found", quoteLastReport: true } }],
        reply: "Marked the goal done.",
      },
      {
        on: `Task "${TITLE}" is done`,
        calls: [
          { tool: "get_state", args: {}, save: { taskId: "finishedTasks.0.id" } },
          {
            tool: "update_todos",
            args: {
              changes: [{
                op: "suggest", title: "Keep the last line", short: "Last line", why: "The parser check found the cause",
                goals: [{ title: "Last line kept", text: "Keep the last line when the file has no trailing newline" }],
                foundInTaskId: "${taskId}",
              }],
            },
          },
        ],
        reply: "Proposed the fix as a suggestion.",
      },
    ],
    worker: {
      sinkDir: sink,
      onPrompt: [{
        on: "read the parser",
        actions: [],
        reply: `${REPORT}\nNow: report written`,
      }],
    },
  };
}

describe("gate: lead task in the project folder", () => {
  test("it starts on the user's words and runs in the folder with no branch, the agent is told to change nothing, a finished task keeps its answer and suggests its fix without asking how it ends, and closing leaves the folder and the answer", async () => {
    const r = await rigs.boot(script);
    const { app, projectId, projectDir } = r.env;
    const branches = await git(projectDir, ["branch", "--format=%(refname:short)"]);
    const head = await git(projectDir, ["rev-parse", "development"]);

    await openLead(r);
    await say(r, SAY);
    // The user taps nothing: their message is what starts it.
    expect(refusalOf(await waitCall(r, (c) => c.tool === "start_task"))).toBeUndefined();
    const withWorker = await waitState(r, (s) => s.workers.length > 0);
    const started = withWorker.tasks.find((t: any) => t.title === TITLE);
    expect(started.noBranch).toBe(true);
    expect(started.newBranch).toBeUndefined();
    const taskId = started.id as string;
    const worker = withWorker.workers.find((w: any) => w.taskId === taskId);
    // No copy and no branch: the row sits in the user's folder.
    expect(worker.branch).toBeNull();
    expect(worker.checkoutKind).toBe("project");

    const told = await waitFor(() => workerLog(r, worker.sessionId), (t) => t.includes("read the parser"));
    expect(told).toContain("Change no files, commit nothing, switch no branches");
    expect(told).toContain("Not verified:");

    // The task ends on its report; the bridge asks nothing about an ending.
    const done = await waitState(r, (s) => s.tasks.find((t: any) => t.id === taskId)?.state === "done", 60_000)
      .catch((err) => { throw new Error(`${err.message}; ${diagnostics(r)}`); });
    const finished = done.tasks.find((t: any) => t.id === taskId);
    expect(finished.goals[0].state).toBe("done");
    expect(finished.answeredAt).toBeGreaterThan(0);
    const readAnswer = async () => {
      const answer = await leadRequest(app, projectId, { kind: "get_answer", taskId });
      if (!answer.ok) throw new Error(JSON.stringify(answer.error));
      return answer.result;
    };
    const kept = { answers: [{ goals: [{ id: finished.goals[0].id, title: GOAL }], text: REPORT, at: expect.any(Number) }] };
    expect(await readAnswer()).toEqual(kept);
    expect(done.needsYou.some((n: any) => n.kind === "lead_question" && n.resolvedAt === undefined)).toBe(false);

    // A fix found by a folder task reaches the user as a suggestion to OK, not as a started task.
    const suggested = await waitCall(r, (c) => c.tool === "update_todos");
    expect(refusalOf(suggested)).toBeUndefined();
    const withSuggestion = await waitState(r, (s) => s.todos.items.some((i: any) => i.suggested === true));
    const suggestion = withSuggestion.todos.items.find((i: any) => i.suggested === true);
    expect(suggestion.title).toBe("Keep the last line");
    expect(withSuggestion.workers.filter((w: any) => w.taskId !== taskId)).toHaveLength(0);
    expect(leadCalls(r).some((c) => c.tool === "add_goal")).toBe(false);
    const leadTold = leadPromptLog(r);
    expect(leadTold).toContain("Its answer is kept, and the user sees the task as Answered");
    expect(leadTold).toContain(CAUSE);
    expect(leadTold).not.toContain(MIDDLE);

    // Nothing was cut, written or switched in the folder.
    expect(await git(projectDir, ["status", "--porcelain=v1", "-uall"])).toBe("");
    expect(await git(projectDir, ["branch", "--format=%(refname:short)"])).toBe(branches);
    expect(await git(projectDir, ["rev-parse", "development"])).toBe(head);
    expect((await git(projectDir, ["worktree", "list"])).split("\n")).toHaveLength(1);

    await r.env.agent.restart();
    await (await TestApp.connect(r.env)).recoverStateSnapshot({ timeoutMs: 30_000 });
    // Opening the project's stream is what starts its core after a restart.
    await app.openProjectStream(projectId, 20_000);
    const back = await waitState(r, (s) => s.tasks.some((t: any) => t.id === taskId), 60_000);
    expect(back.tasks.find((t: any) => t.id === taskId)).toMatchObject({ state: "done", answeredAt: finished.answeredAt });
    expect(await readAnswer()).toEqual(kept);

    const closed = await leadRequest(app, projectId, { kind: "close_task", taskId });
    expect(closed.ok).toBe(true);
    await waitState(r, (s) => !s.tasks.some((t: any) => t.id === taskId && t.closedAt === undefined) && !s.workers.some((w: any) => w.taskId === taskId));
    const listed = await leadRequest(app, projectId, { kind: "list_done", offset: 0, limit: 10 });
    expect(listed.result?.rows).toMatchObject([{ id: taskId, answer: true }]);
    expect(await readAnswer()).toEqual(kept);
    expect(existsSync(projectDir)).toBe(true);
    expect(readFileSync(join(projectDir, "antgrid.yaml"), "utf8").length).toBeGreaterThan(0);
    expect(await git(projectDir, ["status", "--porcelain=v1", "-uall"])).toBe("");
    expect((await git(projectDir, ["worktree", "list"])).split("\n")).toHaveLength(1);
  }, 240_000);
});

async function waitFor<T>(read: () => T, pred: (v: T) => boolean, timeoutMs = 40_000): Promise<T> {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    const v = read();
    if (pred(v)) return v;
    if (Date.now() >= deadline) throw new Error(`never satisfied; last: ${JSON.stringify(v).slice(0, 400)}`);
    await Bun.sleep(100);
  }
}
