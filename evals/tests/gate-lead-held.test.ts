import { afterEach, describe, expect, test } from "bun:test";
import { leadRequest, waitSink } from "../support/lead";
import { leadRigs, leadTool, openLead, say, waitState } from "../support/lead-rig";

/**
 * Two things the user does to a task that the Lead only hears about: cancelling
 * the Lead's pending wake, and pausing a task with a reason. The Lead gets the
 * facts as data and an event; the bridge adds no rule about what it does next.
 */

const TITLE = "Slow export";
const NOTE = "check whether the export finished";
const REASON = "the design review on Friday";

const rigs = leadRigs("lead-held");
afterEach(() => rigs.teardown());

function script(sink: string): Record<string, unknown> {
  return {
    lead: [
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nRun the slow export",
        capture: { mid: 1 },
        calls: [{
          tool: "create_task",
          args: {
            title: TITLE, short: TITLE, areas: ["export"], userMessageIds: ["${mid}"],
            goals: [{ title: "Export run", quote: "Run the slow export", userMessageId: "${mid}", expects: "The report says it ran.", proof: { kind: "report" } }],
          },
        }],
        reply: "Proposed the task.",
      },
      {
        on: `Task "${TITLE}" started`,
        calls: [
          { tool: "start_worker", args: { taskTitle: TITLE, tool: "claude-code", name: "exporter", instruction: "start the export" } },
          { tool: "get_state", args: {}, save: { taskId: "tasks.0.id" } },
          { tool: "wake_me", args: { op: "set", taskId: "${taskId}", afterMinutes: 5, note: NOTE } },
        ],
        reply: "Started an agent and set a wake.",
      },
    ],
    worker: { sinkDir: sink, onPrompt: [{ on: "start the export", actions: [], reply: "Started." }] },
  };
}

describe("gate: lead held tasks and wakes", () => {
  test("the user cancels a pending wake, and pauses a task with a reason the Lead is told and can read, with nothing suppressed", async () => {
    const r = await rigs.boot(script);
    const { app, projectId } = r.env;
    await openLead(r);
    await say(r, "Run the slow export.");
    const drafted = await waitState(r, (s) => s.tasks.some((t: any) => t.title === TITLE && t.state === "draft"));
    const taskId = drafted.tasks.find((t: any) => t.title === TITLE).id as string;
    expect((await leadRequest(app, projectId, { kind: "start_task", taskId })).ok).toBe(true);
    const waking = await waitState(r, (s) => s.tasks.find((t: any) => t.id === taskId)?.wake !== undefined, 60_000);
    expect(waking.tasks.find((t: any) => t.id === taskId).wake.note).toBe(NOTE);

    // Only the user cancels a wake this way: the Lead's own clear is `wake_me`, and no tool of the same name exists for it.
    const asLead = await leadTool(r, "cancel_wake", { taskId });
    expect(asLead.ok).toBe(false);
    expect((await waitState(r, () => true)).tasks.find((t: any) => t.id === taskId).wake).toBeDefined();

    const cancelled = await leadRequest(app, projectId, { kind: "cancel_wake", taskId });
    expect(cancelled.ok).toBe(true);
    expect(cancelled.result!.cleared).toBe(true);
    await waitState(r, (s) => s.tasks.find((t: any) => t.id === taskId)?.wake === undefined);
    // The Lead is told as a fact that the user removed its wake, so a missing wake is not read as lost.
    const wakeNote = await waitSink<string>(r.sink, "lead-prompts.log", (x) => x.includes("The user cancelled your wake"), 30_000);
    expect(wakeNote).toContain(`task "${TITLE}"`);
    // Idempotent: a second cancel finds nothing and says so.
    const again = await leadRequest(app, projectId, { kind: "cancel_wake", taskId });
    expect(again.ok).toBe(true);
    expect(again.result!.cleared).toBe(false);

    // A pause carries the user's reason onto the wire, into the Lead's event, and into its own read of the state.
    expect((await leadRequest(app, projectId, { kind: "pause_task", taskId, waitingOn: `  ${REASON}  ` })).ok).toBe(true);
    const paused = await waitState(r, (s) => s.tasks.find((t: any) => t.id === taskId)?.state === "paused");
    expect(paused.tasks.find((t: any) => t.id === taskId).waitingOn).toBe(REASON);
    const told = await waitSink<string>(r.sink, "lead-prompts.log", (t) => t.includes(`Waiting on: ${REASON}`), 30_000);
    expect(told).toContain(`The user paused task "${TITLE}"`);

    const seen = await leadTool(r, "get_state", {});
    expect(seen.ok).toBe(true);
    const row = seen.result.tasks.find((t: any) => t.id === taskId);
    expect(row.waitingOn).toBe(REASON);

    // The reason suppresses nothing: the Lead may still act on the task, and what it may do is the usual set.
    const renamed = await leadTool(r, "change_task", { taskId, op: "rename", title: "Slow export (held)" });
    expect(renamed.ok).toBe(true);

    expect((await leadRequest(app, projectId, { kind: "resume_task", taskId })).ok).toBe(true);
    const resumed = await waitState(r, (s) => s.tasks.find((t: any) => t.id === taskId)?.state === "working");
    expect(resumed.tasks.find((t: any) => t.id === taskId).waitingOn).toBeUndefined();

    // A pause without a reason stores none.
    expect((await leadRequest(app, projectId, { kind: "pause_task", taskId })).ok).toBe(true);
    const bare = await waitState(r, (s) => s.tasks.find((t: any) => t.id === taskId)?.state === "paused");
    expect(bare.tasks.find((t: any) => t.id === taskId).waitingOn).toBeUndefined();
  }, 240_000);
});
