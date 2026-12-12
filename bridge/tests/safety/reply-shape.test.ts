// bridge/tests/safety/reply-shape.test.ts
import { describe, expect, it } from "bun:test";
import { MAX_LINE_CHARS, checkLineShape } from "../../src/safety/reply-shape";

describe("checkLineShape", () => {
  it("accepts a single line and trims trailing whitespace only", () => {
    expect(checkLineShape("  ls -la \n\n")).toEqual({ ok: true, text: "  ls -la" });
  });

  it("rejects an empty or whitespace-only line", () => {
    expect(checkLineShape("")).toEqual({ ok: false, reason: "empty" });
    expect(checkLineShape(" \n\t ")).toEqual({ ok: false, reason: "empty" });
  });

  it("rejects a line over 4096 characters", () => {
    expect(MAX_LINE_CHARS).toBe(4096);
    expect(checkLineShape("a".repeat(4097))).toEqual({ ok: false, reason: "too_long" });
    expect(checkLineShape("a".repeat(4096)).ok).toBe(true);
  });

  it("allows newlines and tabs inside the line", () => {
    expect(checkLineShape("a\n\tb").ok).toBe(true);
  });

  it("rejects other control characters", () => {
    for (const text of ["\x00", "a\rb", "a\x1bb", "a\x7fb"]) {
      expect(checkLineShape(text)).toEqual({ ok: false, reason: "control_chars" });
    }
  });

  it("measures length after the trailing trim", () => {
    expect(checkLineShape("a".repeat(4096) + "   ").ok).toBe(true);
  });
});
