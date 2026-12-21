// Claude Code treats a user message with no `origin` as unattributed, and its
// strict isHuman() gates fail closed on that. Only text a person typed into the
// app may be stamped {kind:"human"}; everything the bridge writes into a chat
// session itself — an injected reply, a session-bus line, a scheduled or bus
// session's opening prompt — must reach the CLI without one.
//
// The real ClaudeDriver sits behind the real manager here, so each case reads
// what was actually pushed onto the SDK prompt stream.
import { describe, it, expect } from "bun:test";
import { ClaudeDriver } from "../../packages/antgrid-agents/src/agents/claude-code/chat-backend";
import type { ClaudeQueryLike, PromptStreamController } from "../../packages/antgrid-agents/src/agents/claude-code/spawn";
import { StructuredAgentManager } from "../src/structured/structured-manager";
import { createStructuredAdapter } from "../src/session-inject/structured-adapter";
import { createDispatchAdapter, type SessionAdapter } from "../src/session-inject/session-adapter";
import { createMessage } from "../src/protocol";

function fakeQuery(): ClaudeQueryLike {
  async function* gen() {
    yield { type: "system", subtype: "init", session_id: "native-1", model: "claude-opus-4-8", slash_commands: [], skills: [] };
    await new Promise<void>(() => {});
  }
  return Object.assign(gen(), {
    interrupt: async () => {},
    setModel: async () => {},
    setPermissionMode: async () => {},
    applyFlagSettings: async () => {},
    stopTask: async () => {},
    supportedCommands: async () => [],
    supportedModels: async () => [],
    initializationResult: async () => ({}),
    close: () => {},
  }) as ClaudeQueryLike;
}

const unusedPty: SessionAdapter = {
  injectReply: () => { throw new Error("a chat session must never reach the PTY adapter"); },
  recentOutput: async () => "",
  outputKind: () => "pty",
  transcriptPath: () => undefined,
  commandCatalog: () => undefined,
};

async function rig(initialPrompt?: string) {
  const pushed: any[] = [];
  const controller: PromptStreamController = { push: (m) => pushed.push(m), end: () => {}, isEnded: () => false };
  const mgr = new StructuredAgentManager({
    driverFactory: (sessionId, _tool, sendMessage) => new ClaudeDriver({
      sessionId, sendMessage, spawn: () => ({ query: fakeQuery(), controller }),
    }),
    sendMessage: () => {},
    onAgentSession: () => {},
  });
  await mgr.startChat({ sessionId: "s1", tool: "claude-code", ...(initialPrompt ? { initialPrompt } : {}) });
  // Built the way agent-core builds its bus adapter: every injected line goes
  // through it, and a chat session routes to the structured adapter.
  const adapter = createDispatchAdapter({
    isChat: () => true,
    pty: unusedPty,
    chat: createStructuredAdapter({
      prompt: (id, text, commandId) => { void mgr.injectPrompt(id, text, commandId); },
      getTranscriptPath: () => undefined,
      getSnapshot: async () => [],
      commandCatalog: () => undefined,
    }),
  });
  return { mgr, adapter, pushed };
}

const userPushes = (pushed: any[]) => pushed.filter((m) => m.type === "user");
const settle = () => new Promise((r) => setTimeout(r, 0));

describe("prompt origin reaching Claude Code", () => {
  it("stamps a prompt typed in the app human", async () => {
    const { mgr, pushed } = await rig();
    await mgr.handleAgentMessage(createMessage("agent:prompt", { sessionId: "s1", requestId: "r1", text: "fix the flaky test" }));
    expect(userPushes(pushed)).toHaveLength(1);
    expect(userPushes(pushed)[0].message.content).toBe("fix the flaky test");
    expect(userPushes(pushed)[0].origin).toEqual({ kind: "human" });
  });

  it("stamps a slash command picked in the app human", async () => {
    const { mgr, pushed } = await rig();
    await mgr.handleAgentMessage(createMessage("agent:prompt", { sessionId: "s1", requestId: "r1", text: "--all", commandId: "cmd:review" }));
    expect(userPushes(pushed)[0].message.content).toBe("/review --all");
    expect(userPushes(pushed)[0].origin).toEqual({ kind: "human" });
  });

  it("leaves an injected reply unattributed", async () => {
    const { adapter, pushed } = await rig();
    adapter.injectReply("s1", "continue");
    await settle();
    expect(userPushes(pushed)).toHaveLength(1);
    expect(userPushes(pushed)[0].message.content).toBe("continue");
    expect("origin" in userPushes(pushed)[0]).toBe(false);
  });

  it("leaves an injected slash-command reply unattributed", async () => {
    const { adapter, pushed } = await rig();
    adapter.injectReply("s1", "/review --all", { id: "cmd:review", args: "--all" });
    await settle();
    expect(userPushes(pushed)[0].message.content).toBe("/review --all");
    expect("origin" in userPushes(pushed)[0]).toBe(false);
  });

  it("leaves a session-bus line unattributed", async () => {
    const { adapter, pushed } = await rig();
    // injectBusLine hands the fenced, neutralized line to the same adapter.
    adapter.injectReply("s1", "<antgrid-message from=\"peer\">rebase onto development</antgrid-message>");
    await settle();
    expect(userPushes(pushed)).toHaveLength(1);
    expect("origin" in userPushes(pushed)[0]).toBe(false);
  });

  // A schedule's deliverPrompt and a bus session.start both reach the driver as
  // the session's initialPrompt (session-manager start → onStartChat → startChat).
  it("leaves a scheduled or bus-started opening prompt unattributed", async () => {
    const { pushed } = await rig("run the nightly dependency audit");
    expect(userPushes(pushed)).toHaveLength(1);
    expect(userPushes(pushed)[0].message.content).toBe("run the nightly dependency audit");
    expect("origin" in userPushes(pushed)[0]).toBe(false);
  });

  it("does not let an injected prompt become human by riding a later app prompt", async () => {
    const { mgr, adapter, pushed } = await rig();
    adapter.injectReply("s1", "continue");
    await settle();
    await mgr.handleAgentMessage(createMessage("agent:prompt", { sessionId: "s1", requestId: "r1", text: "now ship it" }));
    adapter.injectReply("s1", "continue");
    await settle();
    expect(userPushes(pushed).map((m) => m.origin)).toEqual([undefined, { kind: "human" }, undefined]);
  });
});
