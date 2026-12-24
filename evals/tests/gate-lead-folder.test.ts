import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { leadRequest } from "../support/lead";
import { diagnostics, git, leadCalls, leadRigs, openLead, refusalOf, say, waitCall, waitState, workerLog } from "../support/lead-rig";

/**
 * A task that works in the user's own folder: no copy, no branch, an agent told
 * to change nothing, and a finished task that proposes its fix as a suggestion
 * instead of asking how it ends. Closing it leaves the folder as it was.
 */

const SAY = "Look into why the parser drops the last line. Change nothing.";
const TITLE = "Parser check";
const GOAL = "Cause found";
const REPORT = "The parser drops the last line when the file has no trailing newline.";

const rigs = leadRigs("lead-folder");
afterEach(() => rigs.teardown());

function script(sink: string): Record<string, unknown> {
  return {
    lead: [
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nLook into",
        capture: { mid: 1 },
        calls: [{
          tool: "create_task",
          args: {
            title: TITLE, short: TITLE, areas: ["parser"], userMessageIds: ["${mid}"], noBranch: true,
            goals: [{
              title: GOAL, quote: "Look into why the parser drops the last line", userMessageId: "${mid}",
              expects: "The report names the cause.", proof: { kind: "report" },
            }],
          },
        }],
        reply: "Proposed the task.",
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
        reply: `${REPORT}\nNot verified: none\nNot done: the fix, which I was told not to make\nNow: report written`,
      }],
    },
  };
}

describe("gate: lead task in the project folder", () => {
  test("it runs in the folder with no branch, the agent is told to change nothing, a finished task suggests its fix without asking how it ends, and closing leaves the folder", async () => {
    const r = await rigs.boot(script);
    const { app, projectId, projectDir } = r.env;
    const branches = await git(projectDir, ["branch", "--format=%(refname:short)"]);
    const head = await git(projectDir, ["rev-parse", "development"]);

    await openLead(r);
    await say(r, SAY);
    const drafted = await waitState(r, (s) => s.tasks.some((t: any) => t.title === TITLE && t.state === "draft"));
    const draft = drafted.tasks.find((t: any) => t.title === TITLE);
    expect(draft.noBranch).toBe(true);
    expect(draft.newBranch).toBeUndefined();
    const taskId = draft.id as string;

    expect((await leadRequest(app, projectId, { kind: "start_task", taskId })).ok).toBe(true);
    const withWorker = await waitState(r, (s) => s.workers.some((w: any) => w.taskId === taskId));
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
    expect(done.tasks.find((t: any) => t.id === taskId).goals[0].state).toBe("done");
    expect(done.needsYou.some((n: any) => n.kind === "lead_question" && n.resolvedAt === undefined)).toBe(false);

    // A fix found by a folder task reaches the user as a suggestion to OK, not as a started task.
    const suggested = await waitCall(r, (c) => c.tool === "update_todos");
    expect(refusalOf(suggested)).toBeUndefined();
    const withSuggestion = await waitState(r, (s) => s.todos.items.some((i: any) => i.suggested === true));
    const suggestion = withSuggestion.todos.items.find((i: any) => i.suggested === true);
    expect(suggestion.title).toBe("Keep the last line");
    expect(withSuggestion.workers.filter((w: any) => w.taskId !== taskId)).toHaveLength(0);
    expect(leadCalls(r).some((c) => c.tool === "add_goal")).toBe(false);

    // Nothing was cut, written or switched in the folder.
    expect(await git(projectDir, ["status", "--porcelain=v1", "-uall"])).toBe("");
    expect(await git(projectDir, ["branch", "--format=%(refname:short)"])).toBe(branches);
    expect(await git(projectDir, ["rev-parse", "development"])).toBe(head);
    expect((await git(projectDir, ["worktree", "list"])).split("\n")).toHaveLength(1);

    const closed = await leadRequest(app, projectId, { kind: "close_task", taskId });
    expect(closed.ok).toBe(true);
    await waitState(r, (s) => !s.tasks.some((t: any) => t.id === taskId && t.closedAt === undefined) && !s.workers.some((w: any) => w.taskId === taskId));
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
