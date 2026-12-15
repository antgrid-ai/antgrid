import { expect, test } from "bun:test";
import { MAX_CHAIN_PARTS, codexCommandText, commandsEqual, isSingleLineCommand, normalizeCommand, splitChain } from "../../src/lead/command-match";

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

test("splitChain splits on top-level && and ; only", () => {
  expect(splitChain("git status")).toEqual({ parts: ["git status"], separators: [] });
  const four = splitChain("git add a b && git commit -m 'x' && git merge development && git log");
  expect(four?.parts).toHaveLength(4);
  expect(four?.separators).toEqual(["&&", "&&", "&&"]);
  expect(splitChain("git log A; git log B")?.parts).toEqual(["git log A", "git log B"]);
  expect(splitChain("git commit -m 'a && b'")?.parts).toHaveLength(1);
  expect(splitChain('git commit -m "a; b"')?.parts).toHaveLength(1);
  expect(splitChain("git commit -m 'it''s; fine'")?.parts).toHaveLength(1);
  expect(splitChain("cd C:\\x\\y; bun run check", "powershell")?.parts).toEqual(["cd C:\\x\\y", "bun run check"]);
  expect(splitChain("cd 'C:\\x y' && bun test")?.parts).toEqual(["cd 'C:\\x y'", "bun test"]);
});

test.each([
  "a | b", "a || b", "a & b", "a > f", "a 2>&1", "a < f", "a $(b); c", "a `b`; c", "(a; b)", "{ a; }", "a;;b", "; a", "a &&",
  "a\nb", "a # c; d", "git log --% ; rm x", "a \u2018;\u2019 b", '"a $x"; b', "a 'b; c", "a;\u00e9", "a\r\nb",
])("splitChain refuses %p", (c) => {
  expect(splitChain(c)).toBeNull();
  expect(splitChain(c, "powershell")).toBeNull();
});

test("splitChain reads a backslash by shell", () => {
  expect(splitChain("cd C:\\x\\y; b")).toBeNull();
  expect(splitChain("cd C:\\x\\y; b", "posix")).toBeNull();
  expect(splitChain('a\\"b" ; c', "powershell")).toBeNull();
  expect(splitChain('"a\\b"; c', "powershell")).toBeNull();
});

test("splitChain caps the part count", () => {
  const n = (k: number) => Array.from({ length: k }, (_, i) => `a${i}`).join("; ");
  expect(splitChain(n(MAX_CHAIN_PARTS))?.parts).toHaveLength(MAX_CHAIN_PARTS);
  expect(splitChain(n(MAX_CHAIN_PARTS + 1))).toBeNull();
});

test("splitChain refuses a backslash outside quotes under bash", () => {
  expect(splitChain("a\\;b")).toBeNull();
  expect(splitChain("a\\;b", "posix")).toBeNull();
});
