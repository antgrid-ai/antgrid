import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";

// Worktree errors and refusals reach the user's toasts verbatim, and the
// product calls these sessions "own worktree", never "isolated".
const FILES = [
  "host-server.ts",
  "session-manager.ts",
  "mcp/server.ts",
  "worktrees/worktree-manager.ts",
];

test("no user-visible string in the worktree error paths says isolated", () => {
  const offenders: string[] = [];
  for (const file of FILES) {
    const lines = readFileSync(join(import.meta.dir, "..", "src", file), "utf8").split(/\r?\n/);
    lines.forEach((line, index) => {
      if (/^\s*(\/\/|\*|\/\*)/.test(line)) return;
      if (/["'`][^"'`]*isolat(e|ed)\b/i.test(line)) offenders.push(`${file}:${index + 1}: ${line.trim()}`);
    });
  }
  expect(offenders).toEqual([]);
});
