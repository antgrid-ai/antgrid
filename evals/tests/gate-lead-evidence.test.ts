import { afterEach, describe, expect, test } from "bun:test";
import { leadRequest } from "../support/lead";
import { leadCalls, leadRigs, openLead, refusalOf, say, waitCall, waitState, type RecordedCall } from "../support/lead-rig";

/**
 * A goal that asks for a file as proof: the Lead's mark-done is refused with no
 * path and with a path the agent's report never wrote, and accepted for a file
 * the report names. The bridge copies the file, and the user reads it back by
 * the id the bridge issued, never by a path.
 */

const TITLE = "Export log";
const GOAL = "Log exported";
const CONTENT = "export finished\nrows: 3\n";

const rigs = leadRigs("lead-evidence");
afterEach(() => rigs.teardown());

function script(sink: string): Record<string, unknown> {
  const done = (extra: Record<string, unknown>) => ({
    tool: "mark_goal_done",
    args: { taskTitle: TITLE, goalTitle: GOAL, summary: "Log exported", quoteLastReport: true, ...extra },
  });
  return {
    lead: [
      {
        on: "\\[Antgrid · message ([0-9a-f-]{36})[^\\]]*\\]\\nExport",
        capture: { mid: 1 },
        calls: [{
          tool: "create_task",
          args: {
            title: TITLE, short: TITLE, areas: ["export"], userMessageIds: ["${mid}"],
            goals: [{
              title: GOAL, quote: "show me the log as a file", userMessageId: "${mid}",
              expects: "The report names the log file by its full path.", proof: { kind: "report" }, needsEvidence: true,
            }],
          },
        }],
        reply: "Proposed the task.",
      },
      {
        on: `Task "${TITLE}" started`,
        calls: [{ tool: "start_worker", args: { taskTitle: TITLE, tool: "claude-code", name: "exporter", instruction: "export the log" } }],
        reply: "Started an agent.",
      },
      {
        on: `Antgrid report for task "${TITLE}"[\\s\\S]*Log saved at (\\S+)`,
        capture: { path: 1 },
        calls: [
          done({}),
          done({ evidence: ["/nowhere/other.log"] }),
          done({ evidence: ["${path}"] }),
        ],
        reply: "Marked the goal done with its file.",
      },
    ],
    worker: {
      sinkDir: sink,
      onPrompt: [{
        on: "export the log",
        actions: [{ saveEvidence: { name: "export.log", content: CONTENT } }],
        reply: "Exported.\nLog saved at ${evidenceFile}\nNot verified: none\nNot done: none\nNow: done",
      }],
    },
  };
}

describe("gate: lead evidence files", () => {
  test("a goal that needs a file is refused without one and for a path the report never wrote, accepted for a cited file, and the user fetches it back by id", async () => {
    const r = await rigs.boot(script);
    const { app, projectId } = r.env;

    await openLead(r);
    await say(r, "Export the log. When it is done, show me the log as a file.");
    const drafted = await waitState(r, (s) => s.tasks.some((t: any) => t.title === TITLE && t.state === "draft"));
    const draft = drafted.tasks.find((t: any) => t.title === TITLE);
    const taskId = draft.id as string;
    expect((await leadRequest(app, projectId, { kind: "get_task", taskId })).result!.goals[0].needsEvidence).toBe(true);
    expect((await leadRequest(app, projectId, { kind: "start_task", taskId })).ok).toBe(true);

    await waitCall(r, (c) => c.tool === "mark_goal_done" && c.result.ok === true, 60_000);
    const marks = leadCalls(r).filter((c: RecordedCall) => c.tool === "mark_goal_done");
    expect(marks.map(refusalOf)).toEqual(["EVIDENCE_REQUIRED", "EVIDENCE_NOT_IN_REPORT", undefined]);

    const finished = await waitState(r, (s) => s.tasks.find((t: any) => t.id === taskId)?.state === "done");
    const goalWire = finished.tasks.find((t: any) => t.id === taskId).goals[0];
    expect(goalWire.state).toBe("done");
    expect(goalWire.evidenceCount).toBe(1);

    const detail = (await leadRequest(app, projectId, { kind: "get_task", taskId })).result!;
    const evidence = detail.goals[0].evidence as Array<{ id: string; name: string; cited: string; bytes: number }>;
    expect(evidence).toHaveLength(1);
    expect(evidence[0]!.name).toBe("export.log");
    expect(evidence[0]!.bytes).toBe(CONTENT.length);
    expect(evidence[0]!.cited).toBe(marks[2]!.args.evidence[0]);

    const fetched = await leadRequest(app, projectId, { kind: "get_evidence", taskId, goalId: detail.goals[0].id, evidenceId: evidence[0]!.id });
    expect(fetched.ok).toBe(true);
    expect(fetched.result!.eof).toBe(true);
    expect(Buffer.from(fetched.result!.data as string, "base64").toString("utf8")).toBe(CONTENT);

    // The id is the only handle: a name the bridge never issued finds nothing.
    const unknown = await leadRequest(app, projectId, { kind: "get_evidence", taskId, goalId: detail.goals[0].id, evidenceId: "0123456789abcdef" });
    expect(unknown.ok).toBe(false);
    expect(unknown.error!.code).toBe("EVIDENCE_NOT_FOUND");
  }, 240_000);
});
