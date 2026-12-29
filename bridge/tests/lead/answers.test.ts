import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ANSWER_FILE_MAX_BYTES, addAnswer, answerPath, holdsReport, readAnswers } from "../../src/lead/answers";
import { withoutClosingNow } from "../../src/lead/now-line";

let dir: string;
beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "antgrid-answers-")); });
afterEach(() => rmSync(dir, { recursive: true, force: true }));

const CAUSE = { id: "g1", title: "Find the cause" };
const FIX = { id: "g2", title: "Name the fix" };
const CHECK = { id: "g3", title: "Check it" };
type Goal = typeof CAUSE;

const AT = 1_000;
const add = (goal: Goal, report: string, taskId = "t1", at = AT) => addAnswer(dir, "p", taskId, { goal, report, at });
const read = (taskId = "t1") => readAnswers(dir, "p", taskId);
const size = () => statSync(answerPath(dir, "p", "t1")!).size;

describe("the answer file", () => {
  test("lies in the project's own data folder, which goes with the project", () => {
    expect(answerPath(dir, "p", "t1")).toBe(join(dir, "agents", "p", "lead-answers", "t1.json"));
    add(CAUSE, "The clock.");
    expect(existsSync(answerPath(dir, "p", "t1")!)).toBe(true);
    if (process.platform !== "win32") expect(statSync(answerPath(dir, "p", "t1")!).mode & 0o777).toBe(0o600);
  });

  test("an id that is not a plain name reaches no file", () => {
    for (const id of ["../lead", "a/b", "a\\b", "..", "a.b", ""]) {
      expect(answerPath(dir, "p", id)).toBeUndefined();
      expect(read(id)).toBeUndefined();
      expect(add(CAUSE, "x", id)).toBeUndefined();
    }
  });

  test("nothing is kept until a report is added, and one with nothing in it is not", () => {
    expect(read()).toBeUndefined();
    expect(add(CAUSE, " \n\nNow: looking\n")).toBeUndefined();
    expect(read()).toBeUndefined();
  });

  test("a file that holds no answers is as good as none, and the next report replaces it", () => {
    add(CAUSE, "One.");
    for (const junk of ["", "{", "{}", '{"answers":[]}']) {
      writeFileSync(answerPath(dir, "p", "t1")!, junk);
      expect(read()).toBeUndefined();
    }
    add(FIX, "Two.");
    expect(read()).toEqual({ answers: [{ goals: [FIX], text: "Two.", at: AT }] });
  });

  test("one entry per report, oldest first, without the closing Now line", () => {
    add(CAUSE, "\n\nThe clock.\n\nNot verified: none\nNot done: none\nNow: reading the test\n");
    add(FIX, "Freeze it.\r\nNow: an early line stays\r\nDone.");
    expect(read()).toEqual({
      answers: [
        { goals: [CAUSE], text: "The clock.\n\nNot verified: none\nNot done: none", at: AT },
        { goals: [FIX], text: "Freeze it.\nNow: an early line stays\nDone.", at: AT },
      ],
    });
  });

  test("the same report for a second goal adds the goal, once, also with another report after it", () => {
    add(CAUSE, "Both here.");
    add(FIX, "Both here.");
    add(FIX, "Both here.");
    expect(read()).toEqual({ answers: [{ goals: [CAUSE, FIX], text: "Both here.", at: AT }] });
    add(CAUSE, "Something new.");
    add(CHECK, "Both here.");
    expect(read()).toEqual({
      answers: [{ goals: [CAUSE, FIX, CHECK], text: "Both here.", at: AT }, { goals: [CAUSE], text: "Something new.", at: AT }],
    });
  });

  test("a goal proved late by an earlier report keeps that report's own time", () => {
    add(FIX, "Second report.", "t1", 2_000);
    add(CAUSE, "First report.", "t1", 1_000);
    expect(read()!.answers.map((a) => [a.text, a.at])).toEqual([["Second report.", 2_000], ["First report.", 1_000]]);
  });

  test("goals with one title stay apart, and a report's own headings mean nothing", () => {
    const twin = { ...FIX, title: CAUSE.title };
    const report = `## ${CAUSE.title}\n\nIt drifts.\n\n## ${CHECK.title}\n\nIt passes.`;
    add(CAUSE, report);
    add(twin, "Freeze it.");
    expect(read()).toEqual({ answers: [{ goals: [CAUSE], text: report, at: AT }, { goals: [twin], text: "Freeze it.", at: AT }] });
  });

  test("a report that only starts like a kept one is a new answer", () => {
    add(CAUSE, "It drifts.\n\nBy an hour.");
    add(FIX, "It drifts.");
    expect(read()!.answers.map((a) => a.text)).toEqual(["It drifts.\n\nBy an hour.", "It drifts."]);
  });

  test("a full file does not drop an answer to name one more goal", () => {
    const a = "a".repeat(100_000);
    add(CAUSE, a);
    add(FIX, "b");
    add(CHECK, "c".repeat(ANSWER_FILE_MAX_BYTES - size() - 80));
    const before = read()!;
    expect(before.answers).toHaveLength(3);
    add({ id: "g4", title: "One more ".repeat(6) }, a);
    expect(read()).toEqual(before);
  });

  test("a full file drops whole answers from the oldest and says so", () => {
    for (const c of ["a", "b", "c", "d"]) add(CAUSE, c.repeat(100_000));
    expect(size()).toBeLessThanOrEqual(ANSWER_FILE_MAX_BYTES);
    const kept = read()!;
    expect(kept.olderDropped).toBe(true);
    expect(kept.answers.map((a) => [a.text[0], a.text.length, a.endCut])).toEqual([["c", 100_000, undefined], ["d", 100_000, undefined]]);
  });

  test("one report over the size is cut at the end and says so, between characters", () => {
    // Odd bytes in front, so the size falls inside a character on one of the two.
    for (const [taskId, report] of [["t1", "é".repeat(200_000)], ["t2", `a${"é".repeat(200_000)}`]] as const) {
      add(CAUSE, report, taskId);
      const bytes = statSync(answerPath(dir, "p", taskId)!).size;
      expect(bytes).toBeLessThanOrEqual(ANSWER_FILE_MAX_BYTES);
      expect(bytes).toBeGreaterThan(ANSWER_FILE_MAX_BYTES - 10);
      const [answer] = read(taskId)!.answers;
      expect(answer!.endCut).toBe(true);
      expect(report.startsWith(answer!.text)).toBe(true);
      expect(read(taskId)!.olderDropped).toBeUndefined();
      expect(holdsReport(read(taskId)!, report)).toBe(false);
      // Longer by a goal, so the kept text has to give way again.
      add(FIX, report, taskId);
      const again = read(taskId)!;
      expect(again.answers).toHaveLength(1);
      expect(again.answers[0]).toMatchObject({ goals: [CAUSE, FIX], endCut: true });
      expect(statSync(answerPath(dir, "p", taskId)!).size).toBeLessThanOrEqual(ANSWER_FILE_MAX_BYTES);
    }
  });

  test("a report that JSON writes much longer still fits", () => {
    add(CAUSE, `x${"\n\"".repeat(100_000)}x`);
    expect(size()).toBeLessThanOrEqual(ANSWER_FILE_MAX_BYTES);
    expect(read()!.answers[0]!.endCut).toBe(true);
  });

  test("a report is held whole or not at all", () => {
    add(CAUSE, "The clock drifts.\nNow: done");
    expect(holdsReport(read()!, "The clock drifts.\r\nNow: something else")).toBe(true);
    expect(holdsReport(read()!, "The clock")).toBe(false);
  });

  test("undo puts back what was there, and leaves a file that has moved on", () => {
    const first = add(CAUSE, "One.")!;
    const second = add(FIX, "Two.")!;
    first();
    expect(read()!.answers).toHaveLength(2);
    second();
    expect(read()).toEqual({ answers: [{ goals: [CAUSE], text: "One.", at: AT }] });
    first();
    expect(read()).toBeUndefined();
  });
});

test("only a Now line that closes the report is dropped", () => {
  expect(withoutClosingNow("A\nNow: b")).toBe("A\n");
  expect(withoutClosingNow("A\n**Now:** b\n\n")).toBe("A\n");
  expect(withoutClosingNow("Now: b\nA\n")).toBe("Now: b\nA\n");
  expect(withoutClosingNow("A\nKnown: b")).toBe("A\nKnown: b");
});
