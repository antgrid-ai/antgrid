import { test, expect } from "bun:test";
import { stripAnsi } from "../src/ansi";

test("stripAnsi removes escape sequences", () => {
  expect(stripAnsi("\x1b[31mred\x1b[0m")).toBe("red");
});
