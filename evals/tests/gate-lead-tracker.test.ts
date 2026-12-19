import { afterEach, describe, expect, test } from "bun:test";
import { leadRequest, waitSink } from "../support/lead";
import { leadCalls, leadRigs, openLead, refusalOf, say, waitCall, waitState } from "../support/lead-rig";

/**
 * Issues from a tracker reach the to-do list only when the user's own words ask
 * for the import, show their links on the plan the user confirms, put the link
 * in the agent's first message, and are never imported twice.
 */

const ISSUE = "https://linear.app/acme/issue/ACME-12";
const ASK = "Import the open issues from Linear into my to-do list.";

const rigs = leadRigs("lead-tracker");
afterEach(() => rigs.teardown());

const plan = (extra: Record<string, unknown>) => ({
  tool: "propose_todos",
  args: {
    source: { kind: "tracker", name: "Linear" },
    intro: "One open issue from Linear",
    items: [{
      title: "Parser drops a line", short: "Parser line", link: { url: ISSUE, label: "ACME-12" },
      goals: [{ title: "Parser keeps the last line", quote: "The parser drops the last line", expects: "The report says the last line is kept.", proof: { kind: "report" } }],
    }],
    ...extra,
  },
});

function script(sink: string): Record<string, unknown> {
  return {
    lead: [
      {
        // Nothing here asks for an import: no ask at all, then an ask whose words are not the user's.
        on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nWhat is open in Linear",
        capture: { mid: 1 },
        calls: [
          plan({}),
          plan({ askedBy: "${mid}", askedQuote: "Import everything from the tracker" }),
        ],
        reply: "Tried to import.",
      },
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nImport the open issues from Linear again",
        capture: { mid: 1 },
        calls: [plan({ askedBy: "${mid}", askedQuote: "Import the open issues from Linear again" })],
        reply: "Tried again.",
      },
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nImport the open issues from Linear into",
        capture: { mid: 1 },
        calls: [plan({ askedBy: "${mid}", askedQuote: "Import the open issues from Linear" })],
        reply: "Proposed the import.",
      },
      {
        on: "Task \"Parser drops a line\" started",
        calls: [{ tool: "start_worker", args: { taskTitle: "Parser drops a line", tool: "claude-code", name: "issue-worker", instruction: "look at the issue" } }],
        reply: "Started an agent.",
      },
    ],
    worker: { sinkDir: sink, onPrompt: [{ on: "look at the issue", actions: [], reply: "Looking." }] },
  };
}

describe("gate: lead tracker links", () => {
  test("an import needs the user's ask, the link reaches the plan and the agent's first message, and the same issue is not imported twice", async () => {
    const r = await rigs.boot(script);
    const { app, projectId } = r.env;
    await openLead(r);

    await say(r, "What is open in Linear right now?");
    await waitSink<unknown[]>(r.sink, "lead-calls.jsonl", (l) => l.filter((c: any) => c.tool === "propose_todos").length === 2);
    const first = leadCalls(r).filter((c) => c.tool === "propose_todos");
    expect(first.map(refusalOf)).toEqual(["NOT_ASKED", "NOT_ASKED"]);
    expect((await waitState(r, () => true)).todos.plans).toHaveLength(0);

    await say(r, ASK);
    const waiting = await waitState(r, (s) => s.todos.plans.some((p: any) => p.status === "waiting"));
    const proposed = waiting.todos.plans.find((p: any) => p.status === "waiting");
    expect(proposed.sourceKind).toBe("tracker");
    const detail = await leadRequest(app, projectId, { kind: "get_plan", planId: proposed.id });
    expect(detail.result!.plan.items[0].link.url).toBe(ISSUE);

    expect((await leadRequest(app, projectId, { kind: "confirm_plan", planId: proposed.id })).ok).toBe(true);
    const started = await waitState(r, (s) => s.workers.length === 1, 60_000);
    const task = started.tasks.find((t: any) => t.title === "Parser drops a line");
    expect(task.link.url).toBe(ISSUE);
    const told = await waitSink<string>(r.sink, `worker-${started.workers[0].sessionId}.log`, (t) => t.includes("look at the issue"), 40_000);
    expect(told).toContain(`Issue: ${ISSUE}. Do not change the issue or the tracker unless a goal asks.`);

    // The issue is on the list now, so asking again, in the user's own words, still does not import it twice.
    await say(r, "Import the open issues from Linear again.");
    await waitCall(r, (c) => c.tool === "propose_todos" && c.args.askedQuote === "Import the open issues from Linear again");
    const again = leadCalls(r).filter((c) => c.tool === "propose_todos").at(-1);
    expect(refusalOf(again)).toBe("ALREADY_IMPORTED");
    expect((await waitState(r, () => true)).todos.plans.filter((p: any) => p.status === "waiting")).toHaveLength(0);
  }, 240_000);
});
