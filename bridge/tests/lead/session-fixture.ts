import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { SessionManager, type SessionManagerOpts } from "../../src/session-manager";
import { CheckoutStore } from "../../src/worktrees/checkout-store";
import type { CheckoutRecord } from "../../src/worktrees/checkout-types";
import type { PrepareWorktreeArgs, WorktreeManager } from "../../src/worktrees/worktree-manager";
import { agentRuntime } from "../../src/agent-runtime";
import type { AgentRuntime } from "antgrid-agents/runtime";
import type { PreparedTerminalLaunch, TerminalLaunchRequest } from "antgrid-agents/contracts";

const rowsPath = (root: string): string => join(root, "agents", "p", "sessions.json");

export function persisted(root: string): Array<Record<string, any>> {
  return existsSync(rowsPath(root)) ? JSON.parse(readFileSync(rowsPath(root), "utf8")).sessions : [];
}

/** A SessionManager over a fake worktree manager that records what it was asked
 *  to prepare and writes real checkout records, so ownership checks see them.
 *  `saved` is what sessions.json holds before the manager reads it. */
export function sessionFixture(overrides: Partial<SessionManagerOpts> = {}, saved: readonly Record<string, unknown>[] = []) {
  const root = mkdtempSync(join(tmpdir(), "antgrid-lead-session-"));
  if (saved.length > 0) {
    mkdirSync(join(root, "agents", "p"), { recursive: true });
    writeFileSync(rowsPath(root), JSON.stringify({ version: 1, sessions: saved }));
  }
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

export interface ChatStart {
  sessionId: string;
  tool: string;
  resumeId?: string;
  config?: Record<string, string>;
  initialPrompt?: string;
  approvalPolicy: string;
  /** The session's saved row as this start began; undefined before its first save. */
  saved: Record<string, any> | undefined;
}

/** What a fake runtime does before the step it names finishes: a promise parks it, a throw fails it. */
export interface RuntimeHooks {
  stop?: () => unknown;
  checkout?: () => unknown;
  chatStart?: () => unknown;
}

/**
 * A SessionManager over fake terminals and chats, whose stop, checkout lookup and chat start can each be held or
 * made to fail. `conversations` is what the agent's store still holds; `realStore` asks the agent's own spec instead.
 */
export function runtimeFixture(
  o: { saved?: readonly Record<string, unknown>[]; realStore?: true; opts?: Partial<SessionManagerOpts> } = {},
) {
  const order: string[] = [];
  const chats: ChatStart[] = [];
  const conversations = new Set<string>();
  const hooks: RuntimeHooks = {};
  const terminals = new Set<string>();
  const chatting = new Set<string>();
  const stops = new Map<string, number>();
  let memoryWithheld = false;
  const launch = (request: TerminalLaunchRequest): PreparedTerminalLaunch => ({
    command: "agent", args: [], env: {}, invocationKind: "exec",
    resumed: request.conversation.kind === "resume", promptDelivery: "none",
    ...(memoryWithheld ? { memoryWithheld: true as const } : {}),
  });
  const runtime = {
    ...agentRuntime,
    get: (id: string) => {
      const spec = agentRuntime.get(id);
      return !spec || o.realStore ? spec : {
        ...spec,
        sessionStoreIsAuthoritative: true,
        resumable: ({ agentSessionId }: { agentSessionId: string }) => conversations.has(agentSessionId),
      };
    },
    prepareTerminal: launch,
  } as unknown as AgentRuntime;
  const f = sessionFixture({
    agentRuntime: runtime,
    terminalManager: {
      spawn: ({ terminalId }: { terminalId: string }) => {
        order.push(`terminal:${terminalId}`);
        terminals.add(terminalId);
        return terminalId;
      },
      kill: (id: string) => {
        order.push(`stop:${id}`);
        void (async () => {
          await hooks.stop?.();
          if (terminals.delete(id)) f.manager.noteExited(id);
        })();
      },
      has: (id: string) => terminals.has(id),
      forget: () => {}, submit: () => {}, write: () => {}, treeKilled: async () => {},
    } as never,
    onStartChat: async ({ sessionId: id, ...start }) => {
      order.push(`chat:${id}`);
      chats.push({ sessionId: id, ...start, saved: persisted(f.root).find((r) => r.id === id) });
      const stopped = stops.get(id);
      await hooks.chatStart?.();
      // A start whose run was stopped meanwhile returns quietly, with nothing running.
      if (stops.get(id) === stopped) chatting.add(id);
    },
    onStopChat: async (id) => {
      if (chatting.has(id)) order.push(`stop:${id}`);
      stops.set(id, (stops.get(id) ?? 0) + 1);
      await hooks.stop?.();
      chatting.delete(id);
    },
    resolveCheckout: async (id) => {
      await hooks.checkout?.();
      return f.store.get(id);
    },
    ...o.opts,
  }, o.saved);
  return {
    ...f, order, chats, conversations, hooks,
    /** Every runtime now alive for the session. */
    alive: (id: string): string[] => [
      ...(terminals.has(id) ? ["terminal"] : []),
      ...(chatting.has(id) ? ["chat"] : []),
    ],
    withholdMemory: (): void => { memoryWithheld = true; },
  };
}
