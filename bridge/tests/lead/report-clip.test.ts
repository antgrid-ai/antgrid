import { afterEach, describe, expect, test } from "bun:test";
import { AGENT_HISTORY_TURN_CHARS, REPORT_HEAD_CHARS, REPORT_TAIL_CHARS } from "../../src/lead/contracts";
import { lastAssistantReport } from "../../src/lead/core-binding";
import { nowFromReport } from "../../src/lead/now-line";
import { clipReport, reportForCitation } from "../../src/lead/report-clip";
import { makeRig, provenTask, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const HEAD_LINE = "Committed 909e05a on feat/login and pushed it to origin.";
const middle = Array.from({ length: 400 }, (_, i) => `step ${i}: ran a check and it passed with details`).join("\n");
const LONG = `${HEAD_LINE}\n${middle}\nNot verified: the Windows build.\nNot done: none.\nNow: waiting for review`;

describe("clipping a worker's report", () => {
  test("a short report is untouched", () => {
    expect(clipReport("Fixed it.\nNow: done")).toBe("Fixed it.\nNow: done");
  });

  test("a long report keeps its first line and its last lines with a marker between", () => {
    expect(LONG.length).toBeGreaterThan(REPORT_HEAD_CHARS + REPORT_TAIL_CHARS);
    const out = clipReport(LONG);
    const lines = out.split("\n");
    expect(lines[0]).toBe(HEAD_LINE);
    expect(lines.slice(-3)).toEqual(["Not verified: the Windows build.", "Not done: none.", "Now: waiting for review"]);
    const marker = lines.filter((l) => l.startsWith("[... "));
    expect(marker).toHaveLength(1);
    expect(marker[0]).toMatch(/^\[\.\.\. \d+ characters left out of the middle of this report; ask the agent if you need them \.\.\.\]$/);
    expect(out.length).toBeLessThanOrEqual(REPORT_HEAD_CHARS + REPORT_TAIL_CHARS + 200);
    // Cut on line boundaries: every kept line is a whole original line.
    const original = new Set(LONG.split("\n"));
    for (const l of lines) if (!l.startsWith("[... ")) expect(original.has(l)).toBe(true);
    const left = Number(/\[\.\.\. (\d+) characters/.exec(out)![1]);
    expect(left).toBeGreaterThan(0);
    expect(out.length - marker[0]!.length - 1 + left).toBeLessThanOrEqual(LONG.length);
  });

  test("the Now line is still read from the end of a clipped report", () => {
    expect(nowFromReport(clipReport(LONG))).toBe("waiting for review");
  });

  test("a single enormous line is cut by characters, not dropped", () => {
    const out = clipReport(`${"x".repeat(20_000)}\nNow: tail`);
    expect(out).toContain("Now: tail");
    expect(out.startsWith("xxx")).toBe(true);
    expect(out.length).toBeLessThan(REPORT_HEAD_CHARS + REPORT_TAIL_CHARS + 200);
  });

  test("the marker does not send the Lead to read_agent_history, whose turns are capped below the report", () => {
    expect(AGENT_HISTORY_TURN_CHARS).toBeLessThan(REPORT_HEAD_CHARS + REPORT_TAIL_CHARS);
    expect(clipReport(LONG)).not.toContain("read_agent_history");
  });

  test("a CRLF report keeps its first and last lines and its marker still drops out of citations", () => {
    const crlf = LONG.replace(/\n/g, "\r\n");
    const out = clipReport(crlf);
    expect(out.startsWith(`${HEAD_LINE}\r\n`)).toBe(true);
    expect(out.endsWith("Now: waiting for review")).toBe(true);
    expect(nowFromReport(out)).toBe("waiting for review");
    expect(reportForCitation(out)).not.toContain("characters left out");
  });

  test("the whole last assistant message reaches the clip, so its opening survives", () => {
    const frame = { type: "agent:item-added", itemId: "m1", item: { kind: "message", role: "assistant", text: LONG } };
    const report = lastAssistantReport([frame as never]);
    expect(report).toBe(LONG);
    expect(clipReport(report).split("\n")[0]).toBe(HEAD_LINE);
  });

  test("what was said before the given time is not the report, also inside a replay", () => {
    const said = (text: string, timestamp: number) => ({ type: "agent:item-added", timestamp, itemId: text, item: { kind: "message", role: "assistant", text } });
    const old = said("old", 999);
    const replay = { type: "agent:transcript-replay", timestamp: 5000, frames: [old] };
    expect(lastAssistantReport([replay, old] as never, 1000)).toBe("");
    expect(lastAssistantReport([replay, old] as never)).toBe("old");
    expect(lastAssistantReport([said("new", 1000), old] as never, 1000)).toBe("new");
  });

  test("the marker is replaced by an elision before a citation is searched", () => {
    const text = reportForCitation(clipReport(LONG));
    expect(text).not.toContain("characters left out");
    expect(text).toContain(HEAD_LINE);
  });
});

describe("citing a clipped report", () => {

  async function clipped() {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    rig.svc.onWorkerTurnEnd(t.workerId, { stopReason: "end_turn", reportTail: LONG, at: Date.now() });
    await new Promise((r) => setTimeout(r, 150));
    return t;
  }

  test("a citation from the head is accepted", async () => {
    const t = await clipped();
    const r = await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "pushed", citation: "Committed 909e05a on feat/login and pushed it to origin." });
    expect(r.ok).toBe(true);
  });

  test("a citation from the end is accepted", async () => {
    const t = await clipped();
    const r = await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "pushed", citation: "Not verified: the Windows build." });
    expect(r.ok).toBe(true);
  });

  test("the marker cannot be cited as proof", async () => {
    const t = await clipped();
    const r = await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "x", citation: "characters left out of the middle of this report; ask the agent if you need them" });
    expect(r).toMatchObject({ ok: false, error: { code: "CITATION_NOT_FOUND" } });
  });
});
