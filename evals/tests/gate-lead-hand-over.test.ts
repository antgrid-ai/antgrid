import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { claudeProjectSlug } from "../../packages/antgrid-agents/src/agents/claude-code/transcript-read";
import { computeProjectId } from "../../bridge/src/project-id";
import { initDevelopmentRepo, leadRequest, waitSink } from "../support/lead";
import { git, leadPromptLog, leadRigs, openLead, refusalOf, waitCall, waitState, workerLog, type LeadRig } from "../support/lead-rig";
import { persistedSessions } from "../support/session-bus";

/**
 * Handing a session of the user's over from a phone. The same session goes on in
 * chat, in its own folder and beside its uncommitted changes, and is the user's
 * again when the task is closed or they take it back.
 */

const SESSION = "11111111-2222-4333-8444-555555555555";
const CONVERSATION = "99999999-8888-4777-8666-555555555555";
const SAY = "Finish the parser from this session.";
const TITLE = "Finish the parser";
const GOAL = "Parser finished";
const REPORT = "The parser is finished and its tests pass.\nNot verified: none\nNot done: none";

const rigs = leadRigs("lead-hand-over");
const homes: string[] = [];
afterEach(async () => {
  await rigs.teardown();
  for (const home of homes.splice(0)) {
    try { rmSync(home, { recursive: true, force: true }); } catch { /* handles on Windows */ }
  }
});

function script(reply: string) {
  return (sink: string): Record<string, unknown> => ({
    lead: [
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36}) · hands over session \"[^\"]*\" \\(([0-9a-f-]{36})\\)[^\\]]*\\]\\nFinish",
        capture: { mid: 1, session: 2 },
        calls: [
          {
            tool: "create_task",
            args: {
              title: TITLE, short: "Parser", areas: ["parser"], userMessageIds: ["${mid}"], sessionId: "${session}",
              goals: [{
                title: GOAL, quote: "Finish the parser", userMessageId: "${mid}",
                expects: "The report says the parser is finished.", proof: { kind: "report" },
              }],
            },
            save: { taskId: "taskId" },
          },
          { tool: "start_task", args: { taskId: "${taskId}", userMessageId: "${mid}", quote: "Finish the parser" } },
        ],
        reply: "Started the task.",
      },
      {
        on: `Task "${TITLE}" started`,
        calls: [{ tool: "start_worker", args: { taskTitle: TITLE, tool: "claude-code", name: "parser", instruction: "go on with the parser" } }],
        reply: "Asked for the session.",
      },
      {
        on: `Antgrid report for task "${TITLE}"[\\s\\S]*The parser is finished`,
        calls: [{ tool: "mark_goal_done", args: { taskTitle: TITLE, goalTitle: GOAL, summary: "Parser finished", quoteLastReport: true } }],
        reply: "Marked the goal done.",
      },
    ],
    worker: {
      sinkDir: sink,
      onPrompt: [{
        on: "go on with the parser",
        actions: [{ write: { path: "from-agent.txt", content: "agent\n" } }],
        reply,
      }],
    },
  });
}

/** Boots a bridge that finds a stopped terminal session with a saved conversation and an uncommitted file in its folder. */
async function bootWithSession(reply: string): Promise<{ r: LeadRig; transcript: string }> {
  const claudeHome = mkdtempSync(join(tmpdir(), "antgrid-lead-hand-over-claude-"));
  homes.push(claudeHome);
  let transcript = "";
  const r = await rigs.boot(script(reply), async (dir, abDir) => {
    await initDevelopmentRepo(dir);
    writeFileSync(join(dir, "from-user.txt"), "user\n");
    const kept = join(claudeHome, "projects", claudeProjectSlug(dir));
    mkdirSync(kept, { recursive: true });
    transcript = join(kept, `${CONVERSATION}.jsonl`);
    writeFileSync(transcript, "");
    const state = join(abDir, "agents", computeProjectId(dir));
    mkdirSync(state, { recursive: true });
    writeFileSync(join(state, "sessions.json"), JSON.stringify({
      version: 1,
      sessions: [{ id: SESSION, name: "Parser", archived: false, tool: "claude-code", mode: "terminal", agentSessionId: CONVERSATION }],
    }));
  }, { CLAUDE_CONFIG_DIR: claudeHome });
  return { r, transcript };
}

const row = (r: LeadRig): any => persistedSessions(r.env.abDir, r.projectId).find((s) => s.id === SESSION);
const taskIn = (s: any): any => s.tasks.find((t: any) => t.title === TITLE);

/** Hands the session over as the phone does and waits until it works as the task's agent. */
async function handOver(r: LeadRig): Promise<string> {
  await openLead(r);
  const said = await leadRequest(r.env.app, r.projectId, { kind: "say", text: SAY, handOverSessionId: SESSION });
  expect(said.error).toBeUndefined();
  expect(refusalOf(await waitCall(r, (c) => c.tool === "create_task"))).toBeUndefined();
  expect(refusalOf(await waitCall(r, (c) => c.tool === "start_worker"))).toBeUndefined();
  const taken = await waitState(r, (s) => taskIn(s)?.handOver?.step === "running");
  // The user's own session, not a new one beside it.
  expect(taken.workers.map((w: any) => [w.sessionId, w.handedOver])).toEqual([[SESSION, true]]);
  expect(row(r)).toMatchObject({ mode: "chat", leadHandedOver: true, agentSessionId: CONVERSATION });
  return taskIn(taken).id as string;
}

/** What must hold however the task ended: the session, its conversation and every file in its folder are still there. */
async function expectGivenBack(r: LeadRig, transcript: string): Promise<void> {
  expect(row(r)).toMatchObject({ archived: false, mode: "chat", agentSessionId: CONVERSATION });
  expect([row(r).leadHandedOver, row(r).leadTaskId]).toEqual([undefined, undefined]);
  expect(existsSync(transcript)).toBe(true);
  const { projectDir } = r.env;
  expect(readFileSync(join(projectDir, "from-user.txt"), "utf8")).toBe("user\n");
  expect(readFileSync(join(projectDir, "from-agent.txt"), "utf8")).toBe("agent\n");
  expect(await git(projectDir, ["rev-parse", "--abbrev-ref", "HEAD"])).toBe("development");
  expect((await git(projectDir, ["worktree", "list"])).split("\n")).toHaveLength(1);
}

describe("gate: a session of the user's handed over", () => {
  test("it goes on in its own folder until its task is done, and closing the task gives it back with its conversation and files", async () => {
    const { r, transcript } = await bootWithSession(`${REPORT}\nNow: finished`);
    const taskId = await handOver(r);
    // The Lead learns the folder's state from the message itself.
    expect(leadPromptLog(r)).toContain("branch development, 1 uncommitted");

    const done = await waitState(r, (s) => taskIn(s)?.state === "done", 60_000);
    expect(taskIn(done).goals[0].state).toBe("done");
    expect(workerLog(r, SESSION)).toContain("they handed it over with its conversation");

    expect((await leadRequest(r.env.app, r.projectId, { kind: "close_task", taskId })).error).toBeUndefined();
    await waitState(r, (s) => !s.workers.some((w: any) => w.sessionId === SESSION));
    await expectGivenBack(r, transcript);
  }, 180_000);

  test("a phone takes it back while its task is unfinished, which ends the task and leaves the session", async () => {
    const { r, transcript } = await bootWithSession("Still working on it.\nNow: working");
    await handOver(r);
    // The "Now:" line of the agent's report, so its turn has ended.
    await waitState(r, (s) => taskIn(s)?.now?.text === "working");

    expect((await leadRequest(r.env.app, r.projectId, { kind: "take_back", sessionId: SESSION })).error).toBeUndefined();
    const back = await waitState(r, (s) => taskIn(s)?.handOver?.step === "released");
    expect(taskIn(back)).toMatchObject({ state: "cancelled", handOver: { takenBack: true } });
    await expectGivenBack(r, transcript);
    // Nobody is left to run the task, so the Lead is told instead of finding out from a refusal.
    await waitSink<string>(r.sink, "lead-prompts.log", (log) => log.includes(`took their session "Parser" back`));
  }, 180_000);
});
