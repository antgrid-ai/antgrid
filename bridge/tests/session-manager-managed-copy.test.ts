import { afterEach, expect, it } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import type { TerminalLaunchRequest } from "antgrid-agents/contracts";
import { createAgentRegistry } from "antgrid-agents/registry";
import { createAgentRuntime } from "antgrid-agents/runtime";
import { AGENTS } from "../../packages/antgrid-agents/src/agents/registry";
import { agentHostServices } from "../src/agent-host";
import { SessionManager } from "../src/session-manager";
import type { CheckoutKind, CheckoutRecord } from "../src/worktrees/checkout-types";
import type { WorktreeManager } from "../src/worktrees/worktree-manager";

const dirs: string[] = [];
afterEach(() => { for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true }); });

/** What the agent adapter is told about the folder it launches in. */
async function launchRequest(kind: CheckoutKind, workingDir?: string, linkedTo?: string) {
  const project = mkdtempSync(join(tmpdir(), "antgrid-managed-copy-"));
  dirs.push(project);
  const copy = join(project, "wt", "p", "copy");
  if (linkedTo) {
    mkdirSync(join(project, "wt", "p"), { recursive: true });
    symlinkSync(linkedTo, copy, "junction");
  }
  mkdirSync(join(copy, workingDir ?? ""), { recursive: true });
  const requests: TerminalLaunchRequest[] = [];
  const running = new Set<string>();
  const record: CheckoutRecord = {
    id: "co1", projectId: "p", kind, path: copy, branch: "b", baseRef: null,
    managed: kind === "managed-worktree", sessionId: null, createdAt: 1,
  };
  const spec = { command: "agy", name: "antigravity", workingDir };
  const sm = new SessionManager({
    agentRuntime: createAgentRuntime({ host: agentHostServices, registry: createAgentRegistry([["antigravity", {
      apiVersion: 1, hookName: "antigravity",
      create: () => ({ ...AGENTS.antigravity, prepareTerminal: (request: TerminalLaunchRequest) => {
        requests.push(request);
        return { command: "agy", invocationKind: "exec" as const, args: [], env: {}, resumed: false, promptDelivery: "none" as const };
      } }),
    }]]) }),
    projectId: "p", storeDir: project, projectPath: project, agentSpec: spec, sendMessage: () => {},
    terminalManager: {
      spawn: (cfg: { terminalId: string }) => { running.add(cfg.terminalId); },
      has: (id: string) => running.has(id), kill: (id: string) => running.delete(id),
      treeKilled: () => Promise.resolve(), getScrollback: () => null,
    } as any,
    worktreeSessionsSupported: true, isGitRepository: async () => true,
    worktreeManager: { prepareForSession: async () => record, rollbackPrepared: async () => {} } as unknown as WorktreeManager,
    prepareCheckoutRuntime: async () => {}, resolveCheckout: async () => record, resolveAgentSpec: async () => spec,
  });
  const entry = kind === "main"
    ? sm.create("own folder", { tool: "antigravity" })
    : await sm.create("own copy", { tool: "antigravity", isolation: "worktree" });
  await sm.start(entry.id);
  sm.flushNow();
  return { project, copy, request: requests[0]! };
}

it("names the copy Antgrid created, and launches inside it", async () => {
  const { project, copy, request } = await launchRequest("managed-worktree", "app");
  expect(request.managedCopy).toEqual({ path: copy, projectPath: project });
  expect(request.cwd).toBe(join(copy, "app"));
});

it("names no copy when a link to another folder stands where the copy was", async () => {
  const own = mkdtempSync(join(tmpdir(), "antgrid-own-folder-"));
  dirs.push(own);
  const { copy, request } = await launchRequest("managed-worktree", undefined, own);
  expect(request.cwd).toBe(copy);
  expect(request.managedCopy).toBeUndefined();
});

it("names no copy for a session in the user's own folder", async () => {
  const { project, request } = await launchRequest("main");
  expect(request.cwd).toBe(project);
  expect(request.managedCopy).toBeUndefined();
});

it("names no copy for a worktree the user made", async () => {
  const { copy, request } = await launchRequest("external-worktree");
  expect(request.cwd).toBe(copy);
  expect(request.managedCopy).toBeUndefined();
});
