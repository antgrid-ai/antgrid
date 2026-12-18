import { describe, expect, test } from "bun:test";
import { NOW_TEXT_MAX } from "../../src/lead/contracts";
import { nowFromPlan, nowFromReport, workerNowText } from "../../src/lead/now-line";

describe("nowFromReport", () => {
  test("accepts the marker in its usual dressings", () => {
    expect(nowFromReport("Now: wiring the form")).toBe("wiring the form");
    expect(nowFromReport("**Now:** wiring the form")).toBe("wiring the form");
    expect(nowFromReport("- Now: wiring the form")).toBe("wiring the form");
    expect(nowFromReport("> now: wiring the form")).toBe("wiring the form");
  });

  test("takes the last match", () => {
    expect(nowFromReport("Now: first\nsome text\nNow: second\ntrailing")).toBe("second");
  });

  test("rejects look-alikes", () => {
    expect(nowFromReport("Nowhere: x")).toBeUndefined();
    expect(nowFromReport("Now that x")).toBeUndefined();
  });

  test("returns undefined with no marker or an empty capture", () => {
    expect(nowFromReport("nothing here")).toBeUndefined();
    expect(nowFromReport("Now: **")).toBeUndefined();
    expect(nowFromReport("Now:   ")).toBeUndefined();
  });

  test("an empty marker does not take the next line", () => {
    expect(nowFromReport("Now:\nrewrote the parser")).toBeUndefined();
    expect(nowFromReport("Now:  \r\n\r\nrewrote the parser")).toBeUndefined();
  });

  test("strips ANSI, control and bidi characters and markdown marks", () => {
    expect(nowFromReport("Now: \u001b[31mred\u001b[0m `code` _it_\u0007 x\u202e y\u2066")).toBe("red code it x y");
    expect(nowFromReport("Now: a\u0085b\u200fc")).toBe("abc");
  });

  test("works with CRLF input", () => {
    expect(nowFromReport("a\r\nNow: crlf line\r\nb\r\n")).toBe("crlf line");
  });
});

describe("nowFromPlan", () => {
  test("picks the first running entry", () => {
    expect(
      nowFromPlan([
        { text: "done one", status: "completed" },
        { text: "doing *this*", status: "running" },
        { text: "doing that", status: "running" },
      ]),
    ).toBe("doing this");
  });

  test("returns undefined with none running", () => {
    expect(nowFromPlan([])).toBeUndefined();
    expect(nowFromPlan([{ text: "a", status: "completed" }, { text: "b", status: "pending" }])).toBeUndefined();
  });
});

describe("workerNowText", () => {
  test("prefixes only when a name is passed", () => {
    expect(workerNowText("fixing tests", "Ada")).toBe("Ada: fixing tests");
    expect(workerNowText("fixing tests")).toBe("fixing tests");
  });

  test("cuts a long line at a word with an ellipsis", () => {
    const out = workerNowText("alpha beta gamma delta ".repeat(10), "Ada")!;
    expect(out.length).toBeLessThanOrEqual(NOW_TEXT_MAX);
    expect(out.endsWith("…")).toBe(true);
    expect(out.slice(0, -1).endsWith(" ")).toBe(false);
    expect(/(alpha|beta|gamma|delta)…$/.test(out)).toBe(true);
  });

  test("empty gives undefined", () => {
    expect(workerNowText("  ** ", "Ada")).toBeUndefined();
  });
});
