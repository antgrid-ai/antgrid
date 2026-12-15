import { expect, test } from "bun:test";
import { leadWorkerProfile } from "../../src/lead/worker-profile";
import { LeadTaskSchema, type LeadTask } from "../../src/lead/contracts";
import { createDriver } from "../../../packages/antgrid-agents/src/agents/claude-code/driver";

function task(commands: string[]): LeadTask {
  return LeadTaskSchema.parse({
    id: "t1", title: "T", short: "T", slug: "t", areas: [], state: "working", order: 0, createdAt: 1,
    firstMessageId: "m1", goals: [],
    allowedCommands: commands.map((command) => ({ command, sourceMessageId: "m1", at: 1 })),
    approvedCommands: [], stall: { noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] },
    history: [], safeguards: [],
  });
}

const roots = { checkoutPath: "/w/copy", common: "/p/.git", worktreeId: "copy", branchFamily: "antgrid-lead/t" };

test("the profile carries the task's commands, the base and the git roots", () => {
  expect(leadWorkerProfile(task(["bun test", "flutter test -j 2"]), "development", roots)).toEqual({
    allowedCommands: ["bun test", "flutter test -j 2"],
    routineGitBase: "development",
    checkoutPath: "/w/copy",
    gitRoots: { common: "/p/.git", worktreeId: "copy", branchFamily: "antgrid-lead/t" },
  });
});

test("the profile has no allowedTools or Bash rule", () => {
  const p = leadWorkerProfile(task(["bun test"]), "development", roots);
  expect(Object.keys(p).sort()).toEqual(["allowedCommands", "checkoutPath", "gitRoots", "routineGitBase"]);
  expect(JSON.stringify(p)).not.toContain("Bash(");
  expect("allowedTools" in p).toBe(false);
  expect("writableRoots" in p).toBe(false);
});

test("no worker profile ever renders a Bash rule into allowedTools", async () => {
  const profile = leadWorkerProfile(task(["bun test"]), "development", roots);
  const seen: any[] = [];
  const fakeQuery = { [Symbol.asyncIterator]: () => ({ next: () => new Promise(() => {}) }), interrupt: async () => {}, close: () => {} };
  const driver = createDriver({
    sessionId: "s1", projectPath: roots.checkoutPath, approvalPolicy: "default", send: () => {},
    onAgentSession: () => {}, emitUpdateCheck: () => {}, worker: profile,
    // A launch augmentation that would grant standing shell rules.
    chatAugment: () => ({ args: ["--allowedTools=Bash(bun test),Bash,Read,mcp__antgrid-memory__memory_get"], env: {} }),
  } as any, ((o: any) => {
    seen.push(o);
    return { query: fakeQuery, controller: { push: () => {}, end: () => {}, isEnded: () => false } };
  }) as any);
  void driver.start();
  await new Promise((r) => setTimeout(r, 20));
  const tools: string[] = seen[0]?.allowedTools ?? [];
  expect(seen.length).toBe(1);
  expect(tools.some((t) => t === "Bash" || t.startsWith("Bash("))).toBe(false);
  expect(tools.some((t) => t === "PowerShell" || t.startsWith("PowerShell("))).toBe(false);
  expect(tools).toContain("Read");
});
