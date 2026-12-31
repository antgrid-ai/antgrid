import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spyOn } from "bun:test";
import { buildAgentCore, type AgentCore } from "../../src/agent-core";
import { agentRuntime } from "../../src/agent-runtime";
import { MessageBus } from "../../src/message-bus";
import { computeProjectId } from "../../src/project-id";
import { createMessage, type AbMessage } from "../../src/protocol";
import { SessionManager } from "../../src/session-manager";
import { setLogLevel } from "../../src/logger";
import { LeadStoreStateSchema, LeadTaskSchema } from "../../src/lead/contracts";
import { emptyLeadState, leadStorePath } from "../../src/lead/store";
import type { StructuredDriver } from "antgrid-agents/contracts";

setLogLevel("error");

export interface SeedRow {
  id: string;
  tool?: string;
  role?: "lead";
  leadTaskId?: string;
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
        id: r.id, name: r.id, archived: false, tool: r.tool ?? "claude-code", mode: "chat",
        ...(r.role ? { role: r.role } : {}),
        ...(r.leadTaskId ? { leadTaskId: r.leadTaskId } : {}),
      })),
    }));
  }
  const workerRows = (o.rows ?? []).filter((r) => r.leadTaskId && !r.unrecorded);
  if (workerRows.length > 0) {
    const state = emptyLeadState(projectId);
    for (const taskId of new Set(workerRows.map((r) => r.leadTaskId!))) {
      state.tasks.push(LeadTaskSchema.parse({
        id: taskId, title: taskId, short: taskId, slug: taskId, areas: [], state: "working", order: state.tasks.length, createdAt: 1,
        firstMessageId: "m1", goals: [],
        stall: { noProgressTurnEnds: 0, recentProgressKeys: [] }, history: [], safeguards: [],
      }));
    }
    for (const r of workerRows) {
      state.workers.push({
        sessionId: r.id, taskId: r.leadTaskId!, tool: r.tool ?? "claude-code", name: r.id, branch: null,
        checkoutKind: "managed-worktree", startedAt: 1, wantRunning: true,
        profile: {
          checkoutPath: folder,
          gitRoots: { common: join(folder, ".git"), worktreeId: r.id, branchFamily: "orchestrator/x" },
        },
      } as never);
    }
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
  const driverSpy = spyOn(agentRuntime, "createDriver").mockImplementation(((_tool: string, ctx: { sessionId: string; send: (m: AbMessage) => void; chatAugment: FakeChat["augment"]; onExited?: FakeChat["exited"] }) => {
    const chat: FakeChat = { send: ctx.send, prompts: [], resolved: [], questions: [], snapshot: [], augment: ctx.chatAugment, exited: ctx.onExited };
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

  const core = await buildAgentCore({
    folder,
    mode: o.remote ? "remote" : "local",
    identity: { deviceId: "lead-core", deviceName: "lead-core", createdAt: new Date().toISOString() },
    env: o.env ?? {},
    ...(o.leadPushSend ? { leadPushSend: o.leadPushSend as never } : {}),
    ...(o.remote ? { machineId: () => "m1", remoteAccessEnabled: o.remoteAccessEnabled ?? (() => true) } : {}),
  });
  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (m) => sent.push(m) });
  core.attachTransport(bus);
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
      try { await core.shutdown(); } catch { /* teardown only */ }
      onChangeSpy.mockRestore();
      driverSpy.mockRestore();
      if (prevAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = prevAbDir;
      for (const p of [abDir, folder]) {
        try { rmSync(p, { recursive: true, force: true }); } catch { /* a watcher handle on Windows */ }
      }
    },
  };
}

export { createMessage };
