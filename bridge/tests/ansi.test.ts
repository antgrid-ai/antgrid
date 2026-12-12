// bridge/tests/ansi.test.ts
import { test, expect } from "bun:test";
import { stripAnsi } from "../src/ansi";

test("stripAnsi removes escape sequences", () => {
  expect(stripAnsi("\x1b[31mred\x1b[0m \x1b]0;title\x07text")).toBe("red text");
});
