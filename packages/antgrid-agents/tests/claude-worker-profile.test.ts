import { expect, test } from "bun:test";
import { createDriver } from "../src/agents/claude-code/driver";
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

const worker = { allowedCommands: [], routineGitBase: "main", checkoutPath: ".", gitRoots: { common: ".", worktreeId: "w", branchFamily: "b" } };
const aug = ["--plugin-dir", "plug", "--mcp-config=cfg", "--allowedTools=Bash(git commit:*),Bash,mcp__antgrid-memory__memory_search"];

test("a worker never bypasses", async () => {
  expect((await run({ worker }, aug)).approvalPolicy).toBe("default");
});

test("a worker's allowedTools carries no Bash rule", async () => {
  expect((await run({ worker }, aug)).allowedTools).toEqual(["mcp__antgrid-memory__memory_search"]);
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

test("a worker spawn is flagged so its mode and Bash prompts stay with the bridge", async () => {
  expect((await run({ worker }, aug)).worker).toBe(true);
  expect((await run({}, aug)).worker).toBeUndefined();
});
