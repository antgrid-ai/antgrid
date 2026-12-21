import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startApiServer } from "../src/api-server";
import { HookAliveProbe } from "../src/hook-alive-probe";
import { runHookInvocation } from "../src/hook-runner";

const DEADLINE_MS = 60;
const PAST_DEADLINE_MS = DEADLINE_MS * 3;
const TERM = "term-1";

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

let directory: string;
let previousDir: string | undefined;
beforeEach(() => {
  previousDir = process.env.ANTGRID_DIR;
  directory = mkdtempSync(join(tmpdir(), "hook-alive-probe-"));
  process.env.ANTGRID_DIR = directory;
});
afterEach(() => {
  if (previousDir === undefined) delete process.env.ANTGRID_DIR;
  else process.env.ANTGRID_DIR = previousDir;
  rmSync(directory, { recursive: true, force: true });
});

/** A probe wired to a real API server, the way agent-core wires it. */
function rig(opts: { startupPrompt?: () => boolean } = {}) {
  const silent: string[] = [];
  const probe = new HookAliveProbe({
    probeAgent: () => "codex",
    startupPromptShowing: () => opts.startupPrompt?.() ?? false,
    onSilent: (terminalId) => { silent.push(terminalId); },
    timeoutMs: DEADLINE_MS,
  });
  const server = startApiServer({
    manager: () => null,
    config: () => ({}) as any,
    project: () => ({ id: "p1", path: directory, name: "p" }) as any,
    sendAb: () => {},
    onHookAlive: (terminalId: string) => probe.pinged(terminalId),
  } as any);
  /** Runs one injected codex hook through the real runner, posting to the server. */
  const hook = (event: string, stdin: string) => runHookInvocation({ agent: "codex", event }, {
    env: { ANTGRID_API_PORT: String(server.port), ANTGRID_TERMINAL_ID: TERM },
    readStdin: async () => stdin,
    readFile: () => "",
    post: async (post) => {
      await fetch(`http://127.0.0.1:${post.port}${post.path}`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(post.body),
      });
    },
    request: async () => null,
    writeStdout: () => {},
  });
  return { probe, server, silent, hook };
}

describe("codex /hook-alive probe", () => {
  test("a session whose prompt and stop hooks run, and whose SessionStart never does, is not written off", async () => {
    const { probe, server, silent, hook } = rig();
    try {
      probe.arm(TERM);
      await hook("user-prompt", JSON.stringify({ session_id: "s1", prompt: "fix the parser" }));
      await hook("stop", JSON.stringify({ session_id: "s1", last_assistant_message: "done" }));
      await sleep(PAST_DEADLINE_MS);
      expect(silent).toEqual([]);
    } finally {
      server.stop();
    }
  });

  test("the stop hook alone is enough", async () => {
    const { probe, server, silent, hook } = rig();
    try {
      probe.arm(TERM);
      await hook("stop", JSON.stringify({ last_assistant_message: null }));
      await sleep(PAST_DEADLINE_MS);
      expect(silent).toEqual([]);
    } finally {
      server.stop();
    }
  });

  test("a session whose hooks never run is still written off", async () => {
    const { probe, server, silent, hook } = rig();
    try {
      probe.arm(TERM);
      // The notify channel is not a hook: codex runs it whatever the hooks' trust.
      await hook("after-agent", "");
      await sleep(PAST_DEADLINE_MS);
      expect(silent).toEqual([TERM]);
    } finally {
      server.stop();
    }
  });

  test("an Enter that answers a startup prompt does not start the deadline; the next submit does", async () => {
    let promptShowing = true;
    const { probe, server, silent } = rig({ startupPrompt: () => promptShowing });
    try {
      probe.arm(TERM);
      await sleep(PAST_DEADLINE_MS);
      expect(silent).toEqual([]);
      promptShowing = false;
      probe.arm(TERM);
      await sleep(PAST_DEADLINE_MS);
      expect(silent).toEqual([TERM]);
    } finally {
      server.stop();
    }
  });

  test("a respawn inside the window is not judged by the previous run's deadline", async () => {
    const { probe, server, silent } = rig();
    try {
      probe.arm(TERM);
      await sleep(DEADLINE_MS / 2);
      probe.reset(TERM);
      probe.arm(TERM);
      probe.pinged(TERM);
      await sleep(PAST_DEADLINE_MS);
      expect(silent).toEqual([]);
    } finally {
      server.stop();
    }
  });
});
