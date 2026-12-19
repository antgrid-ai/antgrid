import { mkdirSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { SessionManager, type SessionManagerOpts } from "../../src/session-manager";
import { CheckoutStore } from "../../src/worktrees/checkout-store";
import type { CheckoutRecord } from "../../src/worktrees/checkout-types";
import type { PrepareWorktreeArgs, WorktreeManager } from "../../src/worktrees/worktree-manager";

/** A SessionManager over a fake worktree manager that records what it was asked
 *  to prepare and writes real checkout records, so ownership checks see them. */
export function sessionFixture(overrides: Partial<SessionManagerOpts> = {}) {
  const root = mkdtempSync(join(tmpdir(), "antgrid-lead-session-"));
  const store = new CheckoutStore(root, "p");
  const prepared: PrepareWorktreeArgs[] = [];
  const managers: SessionManager[] = [];
  const worktrees = {
    prepareForSession: async (args: PrepareWorktreeArgs): Promise<CheckoutRecord> => {
      prepared.push(args);
      const id = `checkout-${prepared.length}`;
      const path = join(root, "wt", id);
      mkdirSync(path, { recursive: true });
      const record: CheckoutRecord = {
        id, projectId: "p", kind: "managed-worktree", path, managed: true,
        branch: args.branch ?? "antgrid/generated", baseRef: args.baseBranch ?? null,
        sessionId: args.sessionId, scheduleOwnerId: args.scheduleOwnerId,
        leadOwnerTaskId: args.leadOwnerTaskId, createdAt: 1,
      };
      await store.put(record);
      return record;
    },
    rollbackPrepared: async () => {},
    recordFor: async (_projectId: string, checkoutId: string) => store.get(checkoutId),
    inspect: async () => ({ exists: true, registered: true, dirty: false, unpushedCommits: false, locked: false }),
    remove: async () => {},
  } as unknown as WorktreeManager;
  const terminal = {
    spawn: (config: { terminalId: string }) => config.terminalId,
    kill: () => {}, forget: () => {}, has: () => false, treeKilled: async () => {},
  };
  const manager = new SessionManager({
    projectId: "p", projectPath: root, storeDir: root, terminalManager: terminal as never,
    agentSpec: { command: "claude", name: "claude-code" }, sendMessage: () => {},
    worktreeManager: worktrees, worktreeSessionsSupported: true, isGitRepository: async () => true,
    prepareCheckoutRuntime: async () => {}, resolveCheckout: (id) => store.get(id),
    checkoutSetupPolicy: () => ({ declares: false, startAgent: "afterSetup" }),
    ...overrides,
  });
  managers.push(manager);
  return {
    root, store, prepared, manager,
    cleanup: () => {
      for (const m of managers) m.flushNow();
      rmSync(root, { recursive: true, force: true });
    },
  };
}
