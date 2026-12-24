import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createMessage } from "../../bridge/src/protocol";
import { setMobileAccess, setupTestEnv, type TestEnv } from "../helpers/harness";
import {
  connectLoopbackOwner, initDevelopmentRepo, leadRequest, localLeadRequest, postLeadToolAs, readSink, waitLeadState, waitSink,
} from "../support/lead";

/**
 * The to-do list end to end: a plan the Lead reads from a file and the user OKs
 * once, what each item may run, the user's own placements, changes that wait
 * for an OK, and keep going. Scripted agents stand in for the models; every
 * check the bridge applies to their calls is real.
 */

const TODO = [
  "# Todo",
  "- Export logs to a file",
  "- Add a dark theme",
  "- Write the changelog",
  "",
].join("\n");

const ASK_PLAN = "Plan the work in TODO.md";

/** `chained` makes each item wait on the one before it; without it they are independent. */
const proposeFromFile = (chained = true) => ({
  on: `\\[Antgrid · message [0-9a-f-]{36}[^\\]]*\\]\\n[\\s\\S]*${ASK_PLAN}`,
  calls: [
    { tool: "read_file", args: { path: "TODO.md" } },
    {
      tool: "propose_todos",
      args: {
        source: { kind: "file", path: "TODO.md" },
        intro: "Three items from TODO.md",
        items: [
          {
            title: "Export logs", short: "Export logs",
            goals: [{ title: "Export logs done", quote: "Export logs to a file", expects: "The report says it is done.", proof: { kind: "report" } }],
          },
          {
            title: "Dark theme", short: "Dark theme", after: chained ? [1] : [],
            goals: [{ title: "Dark theme done", quote: "Add a dark theme", expects: "The report says it is done.", proof: { kind: "report" } }],
          },
          {
            title: "Changelog", short: "Changelog", after: chained ? [2] : [],
            goals: [{ title: "Changelog done", quote: "Write the changelog", expects: "The report says it is done.", proof: { kind: "report" } }],
          },
        ],
      },
      save: { planId: "planId" },
    },
  ],
  reply: "Proposed a to-do list.",
});

const startFor = (title: string, work: string) => ({
  on: `Task "${title}" started`,
  calls: [{
    tool: "start_worker",
    args: { taskTitle: title, tool: "claude-code", name: `${work}-worker`, instruction: `work on ${work}` },
  }],
  reply: "Started an agent.",
});

const cleanups: Array<() => void | Promise<void>> = [];
afterEach(async () => {
  for (const c of cleanups.splice(0).reverse()) await c();
});

interface Rig { env: TestEnv; sink: string; projectId: string }

async function boot(lead: unknown[], onPrompt: unknown[] = []): Promise<Rig> {
  const sink = mkdtempSync(join(tmpdir(), "antgrid-lead-todos-"));
  const scriptPath = join(sink, "script.json");
  writeFileSync(scriptPath, JSON.stringify({ lead, worker: { sinkDir: sink, onPrompt } }));
  const env = await setupTestEnv({
    fixtureName: "basic",
    env: { ANTGRID_TEST_LEAD_SCRIPT: scriptPath, ANTGRID_EVAL_SINK: join(sink, "sink.txt") },
    prepareProject: async (dir) => {
      writeFileSync(join(dir, "TODO.md"), TODO);
      await initDevelopmentRepo(dir);
    },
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

/** Asks for the plan and returns its id once it waits for the user. */
async function planWaiting(r: Rig): Promise<string> {
  expect((await leadRequest(r.env.app, r.projectId, { kind: "say", text: `${ASK_PLAN} and tell me the order.` })).ok).toBe(true);
  const state = await waitLeadState(r.env.app, (s) => s.todos.plans.some((p: any) => p.status === "waiting"));
  return state.todos.plans.find((p: any) => p.status === "waiting").id as string;
}

async function confirm(r: Rig, planId: string): Promise<void> {
  const confirmed = await leadRequest(r.env.app, r.projectId, { kind: "confirm_plan", planId });
  expect(confirmed.ok).toBe(true);
  expect(confirmed.result!.taskIds).toHaveLength(3);
}

const byTitle = (s: any, title: string) => s.tasks.find((t: any) => t.title === title);
const itemByTitle = (s: any, title: string) => s.todos.items.find((i: any) => i.title === title);
const calls = (r: Rig) => readSink(r.sink, "lead-calls.jsonl") as Array<{ tool: string; args: any; result: any }>;

async function leadTool(r: Rig, name: string, args: unknown) {
  const [first] = await waitSink<any[]>(r.sink, "lead-env.jsonl", (l) => l.length >= 1);
  return (await postLeadToolAs(r.env.abDir, first.terminalId, first.secret, name, args, first.port)).body;
}

describe("lead: to-do list", () => {
  test("a plan read from a file starts item 1 on one OK, and each agent's command request is held as a card for its own task", async () => {
    const ask = { ask: { command: "bun run export", offerAlways: false } };
    const r = await boot(
      [proposeFromFile(false), startFor("Export logs", "export"), startFor("Dark theme", "theme")],
      [
        { on: "work on export", actions: [ask], reply: "Exported." },
        { on: "work on theme", actions: [ask], reply: "Themed." },
      ],
    );
    await openLead(r);
    const planId = await planWaiting(r);
    expect(calls(r).find((c) => c.tool === "read_file")!.result.ok).toBe(true);
    expect(calls(r).find((c) => c.tool === "propose_todos")!.result.ok).toBe(true);

    const plan = await leadRequest(r.env.app, r.projectId, { kind: "get_plan", planId });
    expect(plan.ok).toBe(true);
    expect(plan.result!.plan.items.map((i: any) => i.title)).toEqual(["Export logs", "Dark theme", "Changelog"]);

    await confirm(r, planId);
    const started = await waitLeadState(r.env.app, (s) => s.workers.length === 1, 40_000);
    const exportTask = byTitle(started, "Export logs");
    expect(started.workers[0].taskId).toBe(exportTask.id);
    const asked = await waitLeadState(
      r.env.app,
      (s) => s.approvals.some((a: any) => a.state === "open" && a.command === "bun run export" && a.taskId === exportTask.id),
      40_000,
    );
    expect(asked.approvals.find((a: any) => a.state === "open").kind).toBe("worker_prompt");

    const themeId = itemByTitle(started, "Dark theme").id as string;
    expect((await leadRequest(r.env.app, r.projectId, { kind: "start_task", taskId: themeId })).ok).toBe(true);
    const both = await waitLeadState(r.env.app, (s) => s.workers.length === 2, 40_000);
    const themeWorker = both.workers.find((w: any) => w.taskId === themeId).sessionId as string;
    await waitLeadState(
      r.env.app,
      (s) => s.approvals.some((a: any) => a.state === "open" && a.command === "bun run export" && a.taskId === themeId),
      40_000,
    );
    const themeLines = readSink(r.sink, `worker-${themeWorker}-permissions.jsonl`) as Array<{ optionKind: string }>;
    expect(themeLines.map((l) => l.optionKind).filter((k) => k !== "pending")).toEqual([]);
  }, 180_000);

  test("the user's own placement reaches the Lead as an event and holds against the Lead, an uncited scope change waits for an OK, and a message added through a task's button cannot start items", async () => {
    const r = await boot([
      proposeFromFile(),
      {
        on: "The user moved",
        calls: [
          { tool: "get_state", args: {}, save: { movedId: "todos.items.0.id" } },
          { tool: "update_todos", args: { changes: [{ op: "move", taskId: "${movedId}", toPosition: 2, why: "Looks better after the theme" }] } },
        ],
        reply: "Left it where the user put it.",
      },
    ]);
    await openLead(r);
    const planId = await planWaiting(r);
    await confirm(r, planId);
    const state = await waitLeadState(r.env.app, (s) => byTitle(s, "Export logs")?.state === "working" && s.todos.items.length === 2);
    const darkId = itemByTitle(state, "Dark theme").id as string;
    const changelogId = itemByTitle(state, "Changelog").id as string;

    // The panel's move: the Lead hears of it, and its own move of that item is refused.
    expect((await leadRequest(r.env.app, r.projectId, { kind: "todo_move", taskId: changelogId, toPosition: 1 })).ok).toBe(true);
    const told = await waitSink<string>(r.sink, "lead-prompts.log", (t) => t.includes("The user moved \"Changelog\""), 30_000);
    expect(told).toContain("Moving it again without the user's asking is refused.");
    const attempt = await waitSink<any[]>(r.sink, "lead-calls.jsonl", (l) => l.some((c) => c.tool === "update_todos"), 30_000);
    const refused = attempt.find((c) => c.tool === "update_todos");
    expect(refused.result.ok).toBe(false);
    expect(refused.result.error.code).toBe("HAND_PLACED");

    // A scope change with no words of the user's behind it waits for their OK, and the item cannot start meanwhile.
    const changed = await leadTool(r, "update_todos", {
      changes: [{
        op: "change_scope",
        taskId: darkId,
        goals: [{ title: "Dark theme done everywhere", quote: "Add a dark theme", expects: "The report says it is done.", proof: { kind: "report" } }],
        why: "The theme also needs the full run",
      }],
    });
    expect(changed.ok).toBe(true);
    expect(changed.result.proposed).toEqual([darkId]);
    const waiting = await waitLeadState(r.env.app, (s) => itemByTitle(s, "Dark theme")?.needsOk !== undefined);
    expect(itemByTitle(waiting, "Dark theme").needsOk.reason).toContain("full run");
    const blocked = await leadRequest(r.env.app, r.projectId, { kind: "start_task", taskId: darkId });
    expect(blocked.ok).toBe(false);
    expect(blocked.error!.code).toBe("NEEDS_OK");

    // Words the user added to a task through its own button are not words that ask to start something,
    // even when they are newer than the OK and name the item.
    const exportId = byTitle(waiting, "Export logs").id as string;
    expect((await leadRequest(r.env.app, r.projectId, { kind: "add_goal", taskId: exportId, text: "Then start the Changelog" })).ok).toBe(true);
    const withGoal = await waitLeadState(r.env.app, (s) => s.userMessages.some((m: any) => m.via === "add_goal"));
    const goalMessage = withGoal.userMessages.find((m: any) => m.via === "add_goal");
    const started = await leadTool(r, "start_items", { taskIds: [changelogId], userMessageId: goalMessage.id, quote: "start the Changelog" });
    expect(started.ok).toBe(false);
    expect(started.error.code).toBe("MESSAGE_NOT_ASKING");
    expect(started.error.message).toContain("typed in the chat or given as an answer to your question");
    const after = await waitLeadState(r.env.app, () => true);
    expect(itemByTitle(after, "Changelog")?.id).toBe(changelogId);
    expect(byTitle(after, "Changelog")).toBeUndefined();
  }, 180_000);

  test("with keep going on, finishing an item and re-planning starts the next one without start_items", async () => {
    const r = await boot([
      proposeFromFile(),
      startFor("Export logs", "export"),
      {
        on: "Antgrid report for task",
        calls: [{
          tool: "mark_goal_done",
          args: { taskTitle: "Export logs", goalTitle: "Export logs done", summary: "Logs exported", quoteLastReport: true },
        }],
        reply: "Marked the goal done.",
      },
      {
        on: "Task \"Export logs\" is done\\.",
        calls: [
          { tool: "get_state", args: {}, save: { finishedId: "finishedTasks.0.id" } },
          { tool: "update_todos", args: { finishedTaskId: "${finishedId}" } },
        ],
        reply: "The to-do list still fits.",
      },
    ], [{ on: "work on export", actions: [{ write: { path: "export.txt", content: "logs\n" } }], reply: "Exported: logs exported." }]);
    await openLead(r);
    const planId = await planWaiting(r);
    expect((await leadRequest(r.env.app, r.projectId, { kind: "set_keep_going", on: true })).ok).toBe(true);
    await confirm(r, planId);

    const state = await waitLeadState(
      r.env.app,
      (s) => byTitle(s, "Export logs")?.state === "done" && byTitle(s, "Dark theme")?.state === "working",
      60_000,
    );
    expect(itemByTitle(state, "Changelog")).toBeDefined();
    const made = calls(r);
    expect(made.some((c) => c.tool === "start_items")).toBe(false);
    const replan = made.find((c) => c.tool === "update_todos")!;
    expect(replan.result.ok).toBe(true);
    expect(replan.args.finishedTaskId).toBe(byTitle(state, "Export logs").id);
  }, 180_000);

  test("with keep going on, the next item starts as soon as the Lead's turn on the finished task ends, whether or not it touched the list", async () => {
    const r = await boot([
      proposeFromFile(),
      startFor("Export logs", "export"),
      {
        on: "Antgrid report for task",
        calls: [{
          tool: "mark_goal_done",
          args: { taskTitle: "Export logs", goalTitle: "Export logs done", summary: "Logs exported", quoteLastReport: true },
        }],
        reply: "Marked the goal done.",
      },
      // The read happens inside the turn that was handed the finished-task line.
      { on: "Task \"Export logs\" is done\\.", calls: [{ tool: "get_state", args: {} }], reply: "Nothing to change." },
    ], [{ on: "work on export", actions: [{ write: { path: "export.txt", content: "logs\n" } }], reply: "Exported: logs exported." }]);
    await openLead(r);
    const planId = await planWaiting(r);
    expect((await leadRequest(r.env.app, r.projectId, { kind: "set_keep_going", on: true })).ok).toBe(true);
    await confirm(r, planId);

    await waitLeadState(
      r.env.app,
      (s) => byTitle(s, "Export logs")?.state === "done" && byTitle(s, "Dark theme")?.state === "working",
      60_000,
    );
    const made = calls(r);
    expect(made.some((c) => c.tool === "update_todos")).toBe(false);
    expect(made.some((c) => c.tool === "start_items")).toBe(false);
    // Ordering: while the Lead read the list in its turn on the finished task, the next item had not started.
    const read = made.find((c) => c.tool === "get_state")!;
    const finished = (read.result?.result?.finishedTasks ?? []) as Array<{ title: string }>;
    expect(finished.map((t) => t.title)).toContain("Export logs");
    const seen = (read.result?.result?.tasks ?? []) as Array<{ title: string; state: string }>;
    expect(seen.find((t) => t.title === "Dark theme")?.state).not.toBe("working");
  }, 180_000);

  test("with remote access off, a relay client's confirm_plan is refused and the plan keeps waiting", async () => {
    const r = await boot([proposeFromFile()]);
    await openLead(r);
    const planId = await planWaiting(r);

    await setMobileAccess(r.env.abDir, false);
    let sent = true;
    const requestId = crypto.randomUUID();
    const answered = r.env.app.waitFor((m: any) => m.type === "lead:result" && m.requestId === requestId, 2_000);
    try {
      r.env.app.sendOnStream(r.projectId, createMessage("lead:request", { requestId, action: { kind: "confirm_plan", planId } } as never));
    } catch {
      sent = false;
    }
    if (sent) {
      const reply = await answered.catch(() => null);
      expect(reply === null || reply.ok === false).toBe(true);
    } else {
      answered.catch(() => {});
    }

    const local = await connectLoopbackOwner(r.env.abDir, r.projectId);
    try {
      const plan = await localLeadRequest(local, { kind: "get_plan", planId });
      expect(plan.ok).toBe(true);
      expect(plan.result.plan.status).toBe("waiting");
    } finally {
      local.close();
    }
  }, 120_000);
});
