// An Enter less than 150 ms behind the text stayed in Kimi's composer on
// Windows (2.1.1, 2.9.1, 2.10.0): its editor took the line for a paste burst.
import { expect, test } from "bun:test";
import { agentSpec } from "../src/agents/registry";

test("Kimi's Windows submit waits out its paste-burst Enter window", () => {
  expect(agentSpec("kimi")?.submitGapMs?.win32).toBeGreaterThanOrEqual(200);
});
