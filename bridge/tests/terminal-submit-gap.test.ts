// A submit into an agent that guesses at pastes from input timing, the way
// Codex does on Windows: an Enter within 150 ms of the last typed text is taken
// as part of a paste and dropped, so a line with its CR 20 ms behind it is left
// unsent in the composer.
import { afterEach, expect, test } from "bun:test";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createConnState } from "../src/conn-state";
import { setLogLevel } from "../src/logger";
import { TerminalManager } from "../src/terminal-manager";

setLogLevel("error");

async function waitFor(what: string, ready: () => boolean, timeoutMs = 15_000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (ready()) return;
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  throw new Error(`timed out after ${timeoutMs}ms waiting for ${what}`);
}

const FAKE_AGENT = `
const { appendFileSync } = require("node:fs");
const log = process.argv[2];
let draft = "";
let lastText = 0;
process.stdin.setRawMode?.(true);
process.stdin.resume();
process.stdout.write("\\x1b[?2004h\\x1b[2J\\x1b[H > ask anything\\r\\n");
appendFileSync(log, "drawn\\n");
process.stdin.on("data", (data) => {
  for (const ch of data.toString()) {
    if (ch !== "\\r") { draft += ch; lastText = Date.now(); continue; }
    if (Date.now() - lastText < 150) { draft += "\\n"; appendFileSync(log, "swallowed\\n"); continue; }
    appendFileSync(log, "submitted:" + draft + "\\n");
    draft = "";
  }
});
`;

const dirs: string[] = [];
const managers: TerminalManager[] = [];
afterEach(() => {
  for (const manager of managers.splice(0)) manager.killAll();
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function startFakeAgent(submitGapMs?: number): { manager: TerminalManager; reads: () => string[] } {
  const dir = mkdtempSync(join(tmpdir(), "antgrid-submit-gap-"));
  dirs.push(dir);
  const script = join(dir, "agent.js");
  const log = join(dir, "reads.log");
  writeFileSync(script, FAKE_AGENT);
  writeFileSync(log, "");
  const manager = new TerminalManager(() => {}, undefined, createConnState());
  managers.push(manager);
  manager.spawn({
    terminalId: "t1",
    command: process.execPath,
    args: [script, log],
    type: "agent",
    submitGapMs,
  });
  const reads = () => readFileSync(log, "utf8").split("\n").filter(Boolean);
  return { manager, reads };
}

test("an agent's declared CR gap carries its submit past the paste guess", async () => {
  const { manager, reads } = startFakeAgent(250);
  await waitFor("the composer", () => reads().includes("drawn"));

  manager.submit("t1", "continue the task");

  await waitFor("the submit", () => reads().includes("submitted:continue the task"));
  expect(reads()).not.toContain("swallowed");
}, 30_000);

// The same run on the default gap is the defect itself.
test("on the default gap the CR is swallowed", async () => {
  const { manager, reads } = startFakeAgent();
  await waitFor("the composer", () => reads().includes("drawn"));

  manager.submit("t1", "continue the task");

  await waitFor("the swallowed CR", () => reads().includes("swallowed"));
}, 30_000);
