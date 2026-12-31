import { expect, test } from "bun:test";
import { createDriver } from "../src/agents/claude-code/driver";
import { query } from "@anthropic-ai/claude-agent-sdk";
import { spawnClaude, type SpawnClaudeOpts } from "../src/agents/claude-code/spawn";
import { withAgentHost, type AgentHostServices } from "../src/host";
import type { DriverCtx } from "../src/agents/types";

async function run(extra: Partial<DriverCtx>, args: string[]) {
  const ctx = {
    sessionId: "s1", send: () => {}, projectPath: ".", projectId: "p", approvalPolicy: "bypass",
    chatAugment: () => ({ args, env: {} }),
    onAgentSession: () => {}, emitUpdateCheck: () => {},
    ...extra,
  } as unknown as DriverCtx;
  let captured: any;
  const driver = createDriver(ctx, ((o: any) => {
    captured = o;
    const q: any = Object.assign((async function* () {})(), {
      close() {}, supportedModels: async () => [], supportedCommands: async () => [], initializationResult: async () => ({}),
    });
    return { query: q, controller: { push: () => {}, end: () => {}, isEnded: () => false } };
  }) as any);
  await driver.start();
  await driver.dispose();
  return captured;
}

const worker = { checkoutPath: ".", gitRoots: { common: ".", worktreeId: "w", branchFamily: "b" } };
const aug = ["--plugin-dir", "plug", "--mcp-config=cfg", "--allowedTools=Bash(git commit:*),Bash,mcp__antgrid-memory__memory_search"];

test("a worker never bypasses", async () => {
  expect((await run({ worker }, aug)).approvalPolicy).toBe("default");
});

test("a worker's allowedTools carries no shell rule", async () => {
  expect((await run({ worker }, aug)).allowedTools).toEqual(["mcp__antgrid-memory__memory_search"]);
  const withPowerShell = ["--allowedTools=PowerShell,PowerShell(git status),Bash(git status),Read,mcp__antgrid-memory__memory_search"];
  expect((await run({ worker }, withPowerShell)).allowedTools).toEqual(["Read", "mcp__antgrid-memory__memory_search"]);
  expect((await run({}, withPowerShell)).allowedTools).toEqual(["PowerShell", "PowerShell(git status)", "Bash(git status)", "Read", "mcp__antgrid-memory__memory_search"]);
  const onlyBash = await run({ worker }, ["--allowedTools=Bash,Bash(ls:*)"]);
  expect(onlyBash.allowedTools).toBeUndefined();
});

test("a worker keeps its plugin dir and MCP config", async () => {
  expect((await run({ worker }, aug)).extraArgs).toEqual({ "plugin-dir": "plug", "mcp-config": "cfg" });
});

test("an ordinary session is unchanged", async () => {
  const c = await run({}, aug);
  expect(c.approvalPolicy).toBe("bypass");
  expect(c.allowedTools).toEqual(["Bash(git commit:*)", "Bash", "mcp__antgrid-memory__memory_search"]);
});

test("a worker spawn carries its mode, and a profile without one is default", async () => {
  expect((await run({ worker }, aug)).worker).toEqual({ mode: "default" });
  expect((await run({ worker: { ...worker, mode: "full" } }, aug)).worker).toEqual({ mode: "full" });
  expect((await run({}, aug)).worker).toBeUndefined();
});

// The argv the installed Agent SDK really builds, after our own spawn has edited it. The child is a
// Bun one-liner, so no Claude Code runs.
async function launchedArgv(opts: Partial<SpawnClaudeOpts>): Promise<string[]> {
  const host = { stripInheritedCertOverrides: (env: Record<string, string>) => env } as unknown as AgentHostServices;
  const abortController = new AbortController();
  let argv: string[] | undefined;
  const sdk = ((arg: any) => query({
    ...arg,
    options: {
      ...arg.options,
      spawnClaudeCodeProcess: (o: any) => {
        const child = arg.options.spawnClaudeCodeProcess({ ...o, command: process.execPath, args: ["-e", "0", ...o.args] });
        argv = child.spawnargs.slice(3);
        return child;
      },
    },
  })) as unknown as typeof query;
  const { query: q } = withAgentHost(host, () => spawnClaude({
    cwd: ".", binPath: process.execPath, canUseTool: (async () => ({ behavior: "deny", message: "" })) as any,
    onStderr: () => {}, abortController, ...opts,
  }, sdk));
  try { for await (const _ of q) { /* the child exits at once */ } } catch { /* and the SDK reports that */ }
  q.close();
  return argv!;
}

const modeFlags = (argv: string[]) => argv.filter((a) => a.startsWith("--permission-mode"));

// Measured on 2.1.353: with the flag stripped, a native permissions.defaultMode of acceptEdits, auto
// or bypassPermissions became the worker's mode, so tools ran without reaching the bridge.
test("a default-mode worker puts its mode on the CLI argv, and an ordinary session leaves it to the CLI", async () => {
  expect(modeFlags(await launchedArgv({ worker: { mode: "default" } }))).toEqual(["--permission-mode=default"]);
  expect(modeFlags(await launchedArgv({}))).toEqual([]);
});

// Over stdin, the SDK refuses a Claude Code older than 2.1.326.
test("a Lead's MCP servers and settings go on the CLI argv", async () => {
  const lead = { instructions: "x", mcp: { command: { binary: "B", preargs: [] }, toolNames: ["status"] }, onReadOnlyViolation: () => {} };
  const argv = await launchedArgv({ lead } as Partial<SpawnClaudeOpts>);
  expect(argv[argv.indexOf("--mcp-config") + 1]).toContain("antgrid_lead");
  expect(argv[argv.indexOf("--settings") + 1]).toContain("claudeMdExcludes");
});
