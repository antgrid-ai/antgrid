// Codex on Windows has no bracketed paste and takes fast input for a paste
// burst: measured on 0.167.1 to 0.176.0-alpha.29, an Enter 100 ms behind the
// text was swallowed on 0.174.0, 150 ms submitted, 200-300 ms always did.
import { expect, test } from "bun:test";
import { agentSpec } from "../src/agents/registry";

test("Codex's Windows submit waits out its paste-burst window", () => {
  expect(agentSpec("codex")?.submitGapMs?.win32).toBeGreaterThanOrEqual(200);
});

test("no gap is declared where none was measured", () => {
  expect(Object.keys(agentSpec("codex")?.submitGapMs ?? {})).toEqual(["win32"]);
});
