// A bare prompt must reach the driver unchanged even while a question is open;
// only an explicit question-resolve consumes the question.
import { afterEach, beforeEach, describe, expect, spyOn, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { buildAgentCore, type AgentCore } from "../src/agent-core";
import { MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage } from "../src/protocol";
import { computeProjectId } from "../src/project-id";
import { StructuredAgentManager } from "../src/structured/structured-manager";
import { HandlerEngine } from "../src/handler/engine";

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

async function waitFor(pred: () => boolean, what: string, timeoutMs = 5000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (pred()) return;
    await sleep(15);
  }
  throw new Error(`timed out waiting for ${what}`);
}

describe("agent-core question replies", () => {
  let abDir: string;
  let prevAbDir: string | undefined;
  let core: AgentCore | null = null;
  let folder: string;

  beforeEach(() => {
    prevAbDir = process.env.ANTGRID_DIR;
    abDir = mkdtempSync(join(tmpdir(), "antgrid-question-reply-core-"));
    process.env.ANTGRID_DIR = abDir;
    folder = mkdtempSync(join(tmpdir(), "antgrid-question-reply-proj-"));
  });
  afterEach(async () => {
    try { await core?.shutdown(); } catch { /* teardown only */ }
    core = null;
    if (prevAbDir === undefined) delete process.env.ANTGRID_DIR;
    else process.env.ANTGRID_DIR = prevAbDir;
    rmSync(abDir, { recursive: true, force: true });
    rmSync(folder, { recursive: true, force: true });
  });

  async function boot() {
    writeFileSync(join(folder, "antgrid.yaml"), "name: question-reply\n");
    const id = randomUUID();
    const dir = join(abDir, "agents", computeProjectId(folder));
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "sessions.json"), JSON.stringify({
      version: 1,
      sessions: [{ id, name: "seeded", archived: false, tool: "claude-code", mode: "terminal" }],
    }));
    const answered: Array<[string, string | undefined]> = [];
    core = await buildAgentCore({
      folder, mode: "local",
      identity: { deviceId: "agent", deviceName: "agent", createdAt: new Date().toISOString() },
      onAnswer: (sessionId, requestId) => { answered.push([sessionId, requestId]); },
    });
    const bus = new MessageBus();
    const sent: AbMessage[] = [];
    bus.subscribe({ deliver: (m) => sent.push(m) });
    core.attachTransport(bus);
    core.onHandshakeComplete();
    await waitFor(() => sent.some((m) => m.type === "agent:status"), "the first agent:status");
    const send = (type: string, body: Record<string, unknown>) =>
      bus.dispatchInbound(createMessage(type as any, body as any), "control", "loopback");
    return { id, send, answered };
  }

  test("a bare prompt while a question is pending prompts the driver and resolves nothing", async () => {
    const handled: AbMessage[] = [];
    const handle = spyOn(StructuredAgentManager.prototype, "handleAgentMessage")
      .mockImplementation(async (msg) => { handled.push(msg); });
    try {
      const { id, send, answered } = await boot();
      send("agent:prompt", { sessionId: id, requestId: "r1", text: "talk first" });
      await waitFor(() => handled.length > 0, "the routed frame");
      expect(handled).toHaveLength(1);
      expect(handled[0]).toMatchObject({ type: "agent:prompt", sessionId: id, text: "talk first" });
      expect(answered).toEqual([]);
    } finally { handle.mockRestore(); }
  });

  test("a question-resolve carrying a response reaches the manager and fires onAnswer", async () => {
    const handled: AbMessage[] = [];
    const handle = spyOn(StructuredAgentManager.prototype, "handleAgentMessage")
      .mockImplementation(async (msg) => { handled.push(msg); });
    try {
      const { id, send, answered } = await boot();
      send("agent:question-resolve", { sessionId: id, questionId: "q-1", answer: "", response: "talk first" });
      await waitFor(() => handled.length > 0, "the routed frame");
      expect(handled[0]).toMatchObject({ type: "agent:question-resolve", questionId: "q-1", response: "talk first" });
      expect(answered).toEqual([[id, "q-1"]]);
    } finally { handle.mockRestore(); }
  });

  test("a question set is one Handler prompt, retired only when its last member goes", async () => {
    let manager: { send: (m: AbMessage) => void } | undefined;
    const handled: AbMessage[] = [];
    const handle = spyOn(StructuredAgentManager.prototype, "handleAgentMessage")
      .mockImplementation(async function (this: any, msg) { manager = this; handled.push(msg); });
    let live: AbMessage[] = [];
    const frames = spyOn(StructuredAgentManager.prototype, "liveFrames").mockImplementation(() => live);
    const events: Array<{ event: string; promptId?: string }> = [];
    const onEvent = spyOn(HandlerEngine.prototype, "handleEvent")
      .mockImplementation(async (evt: any) => { events.push(evt); });
    const retired: Array<string | undefined> = [];
    const onRetracted = spyOn(HandlerEngine.prototype, "onPromptRetracted")
      .mockImplementation((_t, promptId) => { retired.push(promptId); });
    const resolved: Array<string | undefined> = [];
    const onReply = spyOn(HandlerEngine.prototype, "onUserReply")
      .mockImplementation((_t, _d, o) => { resolved.push(o?.resolvedPromptId); });
    try {
      const { id, send } = await boot();
      send("agent:prompt", { sessionId: id, requestId: "r0", text: "go" });
      await waitFor(() => !!manager, "the manager instance");
      const question = (n: number) => createMessage("agent:question", {
        sessionId: id, questionId: `q-${n}`, kind: "single_select", prompt: `Q${n}`,
        options: [{ id: "0", label: "A" }], group: { id: "g-0", index: n, count: 3 },
      });
      const all = [0, 1, 2].map(question);
      live = [...all];
      for (const q of all) manager!.send(q);
      expect(events.filter((e) => e.event === "question").map((e) => e.promptId)).toEqual(["q-0"]);

      resolved.length = 0;
      send("agent:question-resolve", { sessionId: id, questionId: "q-1", answer: "0" });
      await waitFor(() => resolved.length > 0, "the resolve");
      expect(resolved).toEqual([undefined]);

      const retract = (n: number) => {
        live = live.filter((f) => (f as { questionId?: string }).questionId !== `q-${n}`);
        manager!.send(createMessage("agent:request-retracted", { sessionId: id, questionId: `q-${n}` }));
      };
      retract(1);
      retract(0);
      expect(retired).toEqual([]);

      resolved.length = 0;
      send("agent:question-resolve", { sessionId: id, questionId: "q-2", answer: "0" });
      await waitFor(() => resolved.length > 0, "the last resolve");
      expect(resolved).toEqual(["q-0"]);
      retract(2);
      expect(retired).toEqual(["q-0"]);
    } finally {
      handle.mockRestore(); frames.mockRestore(); onEvent.mockRestore(); onRetracted.mockRestore(); onReply.mockRestore();
    }
  });
});
