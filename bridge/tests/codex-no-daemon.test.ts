import { afterAll, afterEach, beforeAll, describe, expect, it } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createAgentRunScope } from "antgrid-agents/contracts";
import { agentRuntime } from "../src/agent-host";
import type { TerminalConversation } from "../../packages/antgrid-agents/src/agents/terminal-launch";
import { overrideCodexHelp, codexNoDaemonArgs } from "../../packages/antgrid-agents/src/agents/codex/help";

// Stand-ins for `codex --help`: 0.155.1 lists no --no-daemon, 0.156.0 does.
const HELP_0_155 = "Options:\n  -c, --config <key=value>\n  --search";
const HELP_0_156 = `${HELP_0_155}\n      --no-daemon  Run without the shared background server`;

const dirs: string[] = [];
afterEach(() => { for (const d of dirs.splice(0)) try { rmSync(d, { recursive: true, force: true }); } catch {} });
afterAll(() => overrideCodexHelp(undefined));
beforeAll(() => overrideCodexHelp(undefined));

async function codexArgs(conversation: TerminalConversation): Promise<string[]> {
  const dir = mkdtempSync(join(tmpdir(), "ab-nodaemon-"));
  dirs.push(dir);
  const scope = createAgentRunScope({ runId: "run", isCurrent: () => true, emit: () => {} });
  const prepared = await agentRuntime.prepareTerminal({
    tool: "codex", configured: { name: "codex", command: "codex" }, conversation,
    approvalPolicy: "default", storeDir: dir, cwd: dir, signal: scope.signal, scope,
  });
  return prepared.args;
}

describe("codex --no-daemon", () => {
  it("is on the interactive, resume and fork argv ahead of the subcommand when codex lists it", async () => {
    overrideCodexHelp(HELP_0_156);
    const fresh = await codexArgs({ kind: "fresh" });
    const resume = await codexArgs({ kind: "resume", sessionId: "sess-1" });
    const fork = await codexArgs({ kind: "fork", sourceSessionId: "sess-1" });
    for (const args of [fresh, resume, fork]) expect(args.filter((a) => a === "--no-daemon")).toHaveLength(1);
    expect(fresh).not.toContain("resume");
    expect(resume.indexOf("--no-daemon")).toBeLessThan(resume.indexOf("resume"));
    expect(resume.slice(-2)).toEqual(["resume", "sess-1"]);
    expect(fork.indexOf("--no-daemon")).toBeLessThan(fork.indexOf("fork"));
    expect(fork.slice(-2)).toEqual(["fork", "sess-1"]);
  });

  it("is withheld from a CLI whose --help does not list it, on all three argv", async () => {
    overrideCodexHelp(HELP_0_155);
    for (const conversation of [
      { kind: "fresh" }, { kind: "resume", sessionId: "s" }, { kind: "fork", sourceSessionId: "s" },
    ] as TerminalConversation[]) {
      expect(await codexArgs(conversation)).not.toContain("--no-daemon");
    }
  });

  it("is withheld when the probe is inconclusive, since a rejected flag would kill the spawn", () => {
    overrideCodexHelp(null);
    expect(codexNoDaemonArgs()).toEqual([]);
  });
});
