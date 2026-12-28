// Vibe 3.x on Windows gets no bracketed paste and coalesces keys less than 60 ms
// apart into one paste, so an Enter that close to the text becomes a newline:
// measured on 3.2.9, 20 and 30 ms never submitted, 60 ms and up always did.
import { expect, test } from "bun:test";
import { agentSpec } from "../src/agents/registry";

test("Vibe's Windows submit waits out its key-burst window", () => {
  expect(agentSpec("mistral-vibe")?.submitGapMs?.win32).toBeGreaterThanOrEqual(150);
});

test("no gap is declared for the platforms Vibe does not coalesce on", () => {
  expect(Object.keys(agentSpec("mistral-vibe")?.submitGapMs ?? {})).toEqual(["win32"]);
});
