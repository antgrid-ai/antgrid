import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spyOn } from "bun:test";
import { buildAgentCore, type AgentCore } from "../../src/agent-core";
import { agentRuntime } from "../../src/agent-runtime";
import { MessageBus } from "../../src/message-bus";
import { computeProjectId } from "../../src/project-id";
import { createMessage, type AbMessage } from "../../src/protocol";
import { ProjectCore } from "../../src/project-core";
import { SessionManager } from "../../src/session-manager";
import { setLogLevel } from "../../src/logger";
import { LeadStoreStateSchema, LeadTaskSchema, type LeadStoreState } from "../../src/lead/contracts";
import { emptyLeadState, leadStorePath } from "../../src/lead/store";
import { claudeProjectSlug } from "../../../packages/antgrid-agents/src/agents/claude-code/transcript-read";
import type { StructuredDriver } from "antgrid-agents/contracts";

setLogLevel("error");

export interface SeedRow {
  id: string;
  tool?: string;
  role?: "lead";
  leadTaskId?: string;
  /** The user's own session, running as the agent of `leadTaskId`. */
  leadHandedOver?: true;
  mode?: "chat" | "terminal";
  agentSessionId?: string;
  config?: Record<string, string>;
  approvalPolicy?: "default" | "bypass";
  /** A worker row normally gets a store record, since an agent without a recorded profile cannot start. */
  unrecorded?: boolean;
}

export interface FakeChat {
  send: (m: AbMessage) => void;
  prompts: string[];
  resolved: Array<[string, string]>;
  questions: Array<[string, string | string[]]>;
  snapshot: AbMessage[];
  augment: () => { args: string[]; env: Record<string, string> };
  /** The limits the core gave this run; absent for a session of the user's own. */
  worker?: { checkoutPath: string };
  /** The driver's report that its process ended, as the core handed it to the driver. */
  exited?: (exit: { exitCode: number | null }) => void;
}

export interface CoreRig {
  core: AgentCore;
  bus: MessageBus;
  sent: AbMessage[];
  folder: string;
  chats: Map<string, FakeChat>;
  /** The real manager, so a test can start a row the way the lead service does, past the app-facing guards. */
  manager(): SessionManager;
  dispatch(msg: AbMessage, source?: "loopback" | "relay", peerId?: string): void;
  waitFor(pred: () => boolean, what: string, timeoutMs?: number): Promise<void>;
  startChat(id: string): Promise<FakeChat>;
  cleanup(): Promise<void>;
}

/** A real core over a temp project, with rows seeded straight into sessions.json
 *  and every chat driver replaced by a fake that records what the core resolves. */
export async function bootCore(o: {
  env?: Record<string, string | undefined>;
  rows?: SeedRow[];
  remote?: boolean;
  remoteAccessEnabled?: () => boolean;
  seedFiles?: (abDir: string, projectId: string) => void;
  /** Changes the seeded lead store before it is written, for a test that needs a running Lead. */
  seedStore?: (state: LeadStoreState) => void;
  /** Runs the core inside its real ProjectCore, whose work status decides when a session is free. */
  projectCore?: boolean;
  leadPushSend?: (composed: unknown, suffix: string) => void;
} = {}): Promise<CoreRig> {
  const prevAbDir = process.env.ANTGRID_DIR;
  const abDir = mkdtempSync(join(tmpdir(), "antgrid-lead-core-"));
  process.env.ANTGRID_DIR = abDir;
  const folder = mkdtempSync(join(tmpdir(), "antgrid-lead-core-proj-"));
  writeFileSync(join(folder, "antgrid.yaml"), "name: lead-core\nagent:\n  tool: claude-code\n");
  const projectId = computeProjectId(folder);
  const dir = join(abDir, "agents", projectId);
  mkdirSync(dir, { recursive: true });
  if (o.rows?.length) {
    writeFileSync(join(dir, "sessions.json"), JSON.stringify({
      version: 1,
      sessions: o.rows.map((r) => ({
        id: r.id, name: r.id, archived: false, tool: r.tool ?? "claude-code", mode: r.mode ?? "chat",
        role: r.role, leadTaskId: r.leadTaskId, leadHandedOver: r.leadHandedOver,
        agentSessionId: r.agentSessionId, config: r.config, approvalPolicy: r.approvalPolicy,
      })),
    }));
  }
  // Claude's own record of a conversation: without it there is nothing to continue.
  const prevClaudeDir = process.env.CLAUDE_CONFIG_DIR;
  const conversations = (o.rows ?? []).flatMap((r) => (r.agentSessionId ? [r.agentSessionId] : []));
  if (conversations.length > 0) {
    process.env.CLAUDE_CONFIG_DIR = join(abDir, "claude");
    const kept = join(abDir, "claude", "projects", claudeProjectSlug(folder));
    mkdirSync(kept, { recursive: true });
    for (const id of conversations) writeFileSync(join(kept, `${id}.jsonl`), "");
  }
  const workerRows = (o.rows ?? []).filter((r) => r.leadTaskId && !r.unrecorded);
  if (workerRows.length > 0 || o.seedStore) {
    const state = emptyLeadState(projectId);
    for (const taskId of new Set(workerRows.map((r) => r.leadTaskId!))) {
      const mine = workerRows.find((r) => r.leadTaskId === taskId && r.leadHandedOver);
      state.tasks.push(LeadTaskSchema.parse({
        id: taskId, title: taskId, short: taskId, slug: taskId, areas: [], state: "working", order: state.tasks.length, createdAt: 1,
        firstMessageId: "m1", goals: [],
        stall: { noProgressTurnEnds: 0, recentProgressKeys: [] }, history: [], safeguards: [],
        ...(mine ? { handOver: { sessionId: mine.id, name: mine.id, tool: mine.tool ?? "claude-code", step: "running", since: 1 } } : {}),
      }));
    }
    for (const r of workerRows) {
      state.workers.push({
        sessionId: r.id, taskId: r.leadTaskId!, tool: r.tool ?? "claude-code", name: r.id, branch: null,
        startedAt: 1, wantRunning: true,
        // A seeded row has no copy, so a session of the user's is one in the project folder.
        ...(r.leadHandedOver
          ? { handedOver: true, checkoutKind: "project", profile: { checkoutPath: folder } }
          : {
              checkoutKind: "managed-worktree",
              profile: {
                checkoutPath: folder,
                gitRoots: { common: join(folder, ".git"), worktreeId: r.id, branchFamily: "orchestrator/x" },
              },
            }),
      } as never);
    }
    o.seedStore?.(state);
    writeFileSync(leadStorePath(abDir, projectId), JSON.stringify(LeadStoreStateSchema.parse(state)));
  }
  o.seedFiles?.(abDir, projectId);

  let captured: SessionManager | null = null;
  const originalOnChange = SessionManager.prototype.onChange;
  const onChangeSpy = spyOn(SessionManager.prototype, "onChange").mockImplementation(function (this: SessionManager, fn) {
    captured = this;
    return originalOnChange.call(this, fn);
  });
  const chats = new Map<string, FakeChat>();
  const driverSpy = spyOn(agentRuntime, "createDriver").mockImplementation(((_tool: string, ctx: { sessionId: string; send: (m: AbMessage) => void; chatAugment: FakeChat["augment"]; worker?: FakeChat["worker"]; onExited?: FakeChat["exited"] }) => {
    const chat: FakeChat = { send: ctx.send, prompts: [], resolved: [], questions: [], snapshot: [], augment: ctx.chatAugment, worker: ctx.worker, exited: ctx.onExited };
    chats.set(ctx.sessionId, chat);
    const driver: StructuredDriver = {
      start: async () => {},
      prompt: async (text: string) => { chat.prompts.push(text); },
      cancel: async () => false,
      setConfig: () => {},
      resolvePermission: (permissionId, optionId) => { chat.resolved.push([permissionId, optionId]); },
      resolveQuestion: (qid: string, answer: string | string[]) => { chat.questions.push([qid, answer]); },
      getTranscriptSnapshot: async () => chat.snapshot,
      dispose: () => {},
    } as StructuredDriver;
    return driver;
  }) as never);

  // The vendor CLIs need not be installed where these tests run.
  const discoverSpy = o.seedStore
    ? spyOn(agentRuntime, "discover").mockResolvedValue({ status: "available", executable: "agent" } as never)
    : undefined;

  const identity = { deviceId: "lead-core", deviceName: "lead-core", createdAt: new Date().toISOString() };
  const project = o.projectCore ? new ProjectCore({ folder, mode: "local", identity }) : undefined;
  await project?.start();
  const whole = project as unknown as { core: AgentCore; bus: MessageBus } | undefined;
  const core = whole?.core ?? await buildAgentCore({
    folder,
    mode: o.remote ? "remote" : "local",
    identity,
    env: o.env ?? {},
    ...(o.leadPushSend ? { leadPushSend: o.leadPushSend as never } : {}),
    ...(o.remote ? { machineId: () => "m1", remoteAccessEnabled: o.remoteAccessEnabled ?? (() => true) } : {}),
  });
  const bus = whole?.bus ?? new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (m) => sent.push(m) });
  if (!whole) core.attachTransport(bus);
  core.onHandshakeComplete();

  const waitFor = async (pred: () => boolean, what: string, timeoutMs = 8000) => {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      if (pred()) return;
      await new Promise((r) => setTimeout(r, 15));
    }
    throw new Error(`timed out waiting for ${what}`);
  };
  await waitFor(() => sent.some((m) => m.type === "agent:status") && captured !== null, "the first agent:status");

  return {
    core, bus, sent, folder, chats,
    manager: () => captured!,
    dispatch: (msg, source = "loopback", peerId) => bus.dispatchInbound(msg, "control", source, peerId),
    waitFor,
    async startChat(id) {
      await captured!.start(id);
      await waitFor(() => chats.has(id), `a driver for ${id}`);
      return chats.get(id)!;
    },
    async cleanup() {
      try { await (project ?? core).shutdown(); } catch { /* teardown only */ }
      onChangeSpy.mockRestore();
      driverSpy.mockRestore();
      discoverSpy?.mockRestore();
      if (prevClaudeDir === undefined) delete process.env.CLAUDE_CONFIG_DIR; else process.env.CLAUDE_CONFIG_DIR = prevClaudeDir;
      if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
      for (const p of [abDir, folder]) {
        try { rmSync(p, { recursive: true, force: true }); } catch { /* a watcher handle on Windows */ }
      }
    },
  };
}

export { createMessage };
