import { expect, test } from "bun:test";
import { AGENTS } from "../src/agents/registry";
import { ETX } from "../src/agents/types";

test("github-copilot asks to exit with three Ctrl-C presses", () => {
  // Leaving takes two: the first is answered with "ctrl+c again to exit" and
  // nothing more. Mid-turn, one more goes to cancelling the turn, so a two-press
  // ask ran out the grace whenever Copilot was working.
  expect(AGENTS["github-copilot"].gracefulExit?.keystrokes).toEqual([ETX, ETX, ETX]);
});
