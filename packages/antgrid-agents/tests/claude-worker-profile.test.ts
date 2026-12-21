import { expect, test } from "bun:test";
import { createDriver } from "../src/agents/claude-code/driver";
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

// The argv Agent SDK 0.3.201 hands to spawnClaudeCodeProcess, both for an unset mode and for an
// explicit permissionMode "default" with allowDangerouslySkipPermissions.
const SDK_ARGV = [
  "--output-format", "stream-json", "--verbose", "--input-format", "stream-json",
  "--setting-sources=user,project,local", "--permission-mode", "default", "--allow-dangerously-skip-permissions",
];

function launchedArgv(opts: Partial<SpawnClaudeOpts>): string[] {
  const host = { stripInheritedCertOverrides: (env: Record<string, string>) => env } as unknown as AgentHostServices;
  let options: any;
  withAgentHost(host, () => spawnClaude({
    cwd: ".", canUseTool: (async () => ({ behavior: "deny", message: "" })) as any, onStderr: () => {},
    abortController: new AbortController(), ...opts,
  }, ((arg: any) => { options = arg.options; return {} as any; }) as any));
  const child = options.spawnClaudeCodeProcess({
    command: process.execPath, args: ["-e", "0", ...SDK_ARGV], cwd: ".", env: process.env, signal: new AbortController().signal,
  });
  child.kill();
  return child.spawnargs.slice(3);
}

// Measured on 2.1.353: with the flag stripped, a native permissions.defaultMode of acceptEdits, auto
// or bypassPermissions became the worker's mode, so tools ran without reaching the bridge.
test("a default-mode worker keeps --permission-mode default on the CLI argv", () => {
  expect(launchedArgv({ worker: { mode: "default" } })).toEqual(SDK_ARGV);
  expect(launchedArgv({})).not.toContain("--permission-mode");
});
