import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { ANSWERS_DROPPED, ANSWER_CUT, ANSWER_FILE_MAX_BYTES, addAnswer, answerPath, readAnswer } from "../../src/lead/answers";
import { withoutClosingNow } from "../../src/lead/now-line";

let dir: string;
beforeEach(() => { dir = mkdtempSync(join(tmpdir(), "antgrid-answers-")); });
afterEach(() => rmSync(dir, { recursive: true, force: true }));

const TITLES = ["Find the cause", "Name the fix", "Check A · B"];
const add = (title: string, report: string, taskId = "t1") => addAnswer(dir, "p", taskId, { title, report, titles: TITLES });
const read = (taskId = "t1") => readAnswer(dir, "p", taskId);

describe("the answer file", () => {
  test("lies in the project's own data folder, which goes with the project", () => {
    expect(answerPath(dir, "p", "t1")).toBe(join(dir, "agents", "p", "lead-answers", "t1.md"));
    add("Find the cause", "The clock.");
    expect(existsSync(answerPath(dir, "p", "t1")!)).toBe(true);
    if (process.platform !== "win32") expect(statSync(answerPath(dir, "p", "t1")!).mode & 0o777).toBe(0o600);
  });

  test("an id that is not a plain name reaches no file", () => {
    for (const id of ["../lead", "a/b", "a\\b", "..", "a.b", ""]) {
      expect(answerPath(dir, "p", id)).toBeUndefined();
      expect(read(id)).toBeUndefined();
      expect(add("Find the cause", "x", id)).toBeUndefined();
    }
  });

  test("nothing is kept until a report is added, and one with nothing in it is not", () => {
    expect(read()).toBeUndefined();
    expect(add("Find the cause", " \n\nNow: looking\n")).toBeUndefined();
    expect(read()).toBeUndefined();
  });

  test("one section per answer, oldest first, without the closing Now line", () => {
    add("Find the cause", "The clock.\n\nNot verified: none\nNot done: none\nNow: reading the test\n");
    add("Name  the\nfix", "Freeze it.\r\nNow: an early line stays\r\nDone.");
    expect(read()).toBe(
      "## Find the cause\n\nThe clock.\n\nNot verified: none\nNot done: none\n\n## Name the fix\n\nFreeze it.\nNow: an early line stays\nDone.\n",
    );
  });

  test("the same report for a second goal adds the goal to the heading, once", () => {
    add("Find the cause", "Both here.");
    add("Name the fix", "Both here.");
    add("Name the fix", "Both here.");
    expect(read()).toBe("## Find the cause · Name the fix\n\nBoth here.\n");
    add("Find the cause", "Something new.");
    expect(read()).toBe("## Find the cause · Name the fix\n\nBoth here.\n\n## Find the cause\n\nSomething new.\n");
  });

  test("a report's own headings do not split it, so the same report is still known", () => {
    const report = "Two causes.\n\n## The clock\n\nIt drifts.\n\n## The cache\n\nIt lies.";
    add("Find the cause", report);
    add("Name the fix", report);
    expect(read()).toBe(`## Find the cause · Name the fix\n\n${report}\n`);
  });

  test("a report that uses the goal titles as its headings is kept once for all of them", () => {
    const report = "## Find the cause\n\nIt drifts.\n\n## Name the fix\n\nFreeze it.";
    for (const t of ["Find the cause", "Name the fix", "Name the fix"]) add(t, report);
    expect(read()).toBe(`## Find the cause · Name the fix\n\n${report}\n`);
    add("Name the fix", "Something new.");
    expect(read()).toBe(`## Find the cause · Name the fix\n\n${report}\n\n## Name the fix\n\nSomething new.\n`);
  });

  test("a report is known again with another one after it", () => {
    add("Find the cause", "A.");
    add("Name the fix", "B.");
    add("Check A · B", "A.");
    expect(read()).toBe("## Find the cause · Check A · B\n\nA.\n\n## Name the fix\n\nB.\n");
  });

  test("a report that only starts like a kept one is a new answer", () => {
    add("Find the cause", "It drifts.\n\nBy an hour.");
    add("Name the fix", "It drifts.");
    expect(read()).toBe("## Find the cause\n\nIt drifts.\n\nBy an hour.\n\n## Name the fix\n\nIt drifts.\n");
  });

  test("a full file does not drop an answer to name one more goal", () => {
    const a = "a".repeat(100_000);
    add("Find the cause", a);
    add("Name the fix", "b".repeat(ANSWER_FILE_MAX_BYTES - Buffer.byteLength(read()!) - 25));
    const before = read()!;
    expect(before).toContain(a);
    add("Check A · B", a);
    expect(read()).toBe(before);
  });

  test("a full file never drops into the newest report, whatever headings it has", () => {
    add("Find the cause", "a".repeat(210_000));
    const report = `Both.\n\n## Find the cause\n\n${"b".repeat(60_000)}\n\n## Name the fix\n\nFreeze it.`;
    add("Name the fix", report);
    expect(read()).toBe(`${ANSWERS_DROPPED}\n\n## Name the fix\n\n${report}\n`);
  });

  test("a goal title holding the separator is still one title", () => {
    add("Check A · B", "x");
    add("Check A · B", "x");
    add("Find the cause", "x");
    expect(read()).toBe("## Check A · B · Find the cause\n\nx\n");
  });

  test("a full file drops whole answers from the oldest and says so once", () => {
    const big = (c: string) => `## Own heading\n\n${c.repeat(100_000)}`;
    for (const c of ["a", "b", "c", "d"]) add("Find the cause", big(c));
    const text = read()!;
    expect(Buffer.byteLength(text)).toBeLessThan(ANSWER_FILE_MAX_BYTES);
    expect(text.startsWith(`${ANSWERS_DROPPED}\n\n## Find the cause\n\n## Own heading\n\nccc`)).toBe(true);
    expect(text.split(ANSWERS_DROPPED)).toHaveLength(2);
    expect(text).toContain("ddd");
    expect(text).not.toMatch(/aaa|bbb/);
  });

  test("one report over the size is cut at the end and says so, between characters", () => {
    const report = "é".repeat(200_000);
    add("Find the cause", report);
    const text = read()!;
    expect(Buffer.byteLength(text)).toBeLessThan(ANSWER_FILE_MAX_BYTES);
    expect(Buffer.byteLength(text)).toBeGreaterThan(ANSWER_FILE_MAX_BYTES - 10);
    expect(text).not.toContain("\ufffd");
    expect(text.endsWith(`é\n\n${ANSWER_CUT}\n`)).toBe(true);
    // Longer by a title, so the kept text has to give way again.
    add("Name the fix", report);
    const again = read()!;
    expect(again.startsWith("## Find the cause · Name the fix\n\né")).toBe(true);
    expect(Buffer.byteLength(again)).toBeLessThan(ANSWER_FILE_MAX_BYTES);
    expect(again.split(ANSWER_CUT)).toHaveLength(2);
    expect(again).not.toContain(ANSWERS_DROPPED);
  });

  test("undo puts back what was there, and leaves a file that has moved on", () => {
    const first = add("Find the cause", "One.")!;
    const second = add("Name the fix", "Two.")!;
    first();
    expect(read()).toContain("Two.");
    second();
    expect(read()).toBe("## Find the cause\n\nOne.\n");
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
