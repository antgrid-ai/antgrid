import { expect, test } from "bun:test";
import { codexCommandText, commandsEqual, isSingleLineCommand, normalizeCommand } from "../../src/lead/command-match";

test("whitespace-only differences are equal", () => {
  expect(commandsEqual("  bun   test\t-j 2 ", "bun test -j 2")).toBe(true);
  expect(normalizeCommand("a \t b")).toBe("a b");
  expect(commandsEqual("bun test", "bun Test")).toBe(false);
});

test("a prefix is not equal", () => {
  expect(commandsEqual("bun test", "bun test --watch")).toBe(false);
  expect(commandsEqual("bun test --watch", "bun test")).toBe(false);
});

test("a newline makes a command not single-line", () => {
  expect(isSingleLineCommand("git merge\ndevelopment")).toBe(false);
  expect(isSingleLineCommand("git merge\tdevelopment")).toBe(true);
  expect(commandsEqual("git merge\ndevelopment", "git merge development")).toBe(false);
  expect(commandsEqual("git merge development\r", "git merge development")).toBe(false);
});

test("codex argv with a quoted element is not exact", () => {
  expect(codexCommandText(["echo", "a b"]).exact).toBe(false);
  expect(codexCommandText(["echo", "$(id)"]).exact).toBe(false);
  expect(codexCommandText([]).exact).toBe(false);
});

test("codex argv of safe tokens joins with spaces and is exact", () => {
  expect(codexCommandText(["bun", "test", "--watch=false"])).toEqual({ command: "bun test --watch=false", exact: true });
});
