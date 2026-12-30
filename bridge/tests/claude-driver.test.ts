import { describe, it, expect, setSystemTime } from "bun:test";
import { ClaudeDriver, prettyModelName, type ClaudeDriverOpts } from "../../packages/antgrid-agents/src/agents/claude-code/chat-backend";
import type { ClaudeQueryLike, PromptStreamController } from "../../packages/antgrid-agents/src/agents/claude-code/spawn";
import type { AbMessage } from "../src/protocol";
import { agentSpec } from "antgrid-agents/builtins";
type OnElicitation = Parameters<ClaudeDriverOpts["spawn"]>[0]["onElicitation"];

describe("prettyModelName", () => {
  it("folds the resolvedModel version into a bare display name", () => {
    expect(prettyModelName("Sonnet", "claude-sonnet-5")).toBe("Sonnet 5");
    expect(prettyModelName("Opus", "claude-opus-4-8")).toBe("Opus 4.8");
  });

  it("drops the trailing 8-digit date stamp", () => {
    expect(prettyModelName("Haiku", "claude-haiku-4-5-20251001")).toBe("Haiku 4.5");
  });

  it("strips the [1m] context marker so the last version segment survives", () => {
    // Regression: claude-opus-4-8[1m] split naively left "8[1m]" (not pure
    // digits) → dropped → "Opus 4". Strip the marker first → "Opus 4.8".
    expect(prettyModelName("Opus", "claude-opus-4-8[1m]")).toBe("Opus 4.8");
  });

  it("leaves a display name that already carries a version untouched", () => {
    expect(prettyModelName("Sonnet 4.5", "claude-sonnet-5")).toBe("Sonnet 4.5");
  });

  it("does not stamp a version onto a synthetic alias row like Default", () => {
    // "Default" resolves to some concrete family — appending "5" would be wrong.
    expect(prettyModelName("Default", "claude-sonnet-5")).toBe("Default");
  });

  it("falls back to the plain name when resolvedModel is missing or version-less", () => {
    expect(prettyModelName("Opus", undefined)).toBe("Opus");
    expect(prettyModelName("Opus", "opus")).toBe("Opus");
  });
});

// Fake query: a manually-driven async iterable + captured control calls.
// `supportedModels` and `initializationResult` are overridable so tests can
// control when model/capability discovery resolves (see the set-config race
// tests and the eager-discovery tests below).
function makeFakeQuery(opts?: {
  supportedModels?: () => Promise<any[]>;
  initializationResult?: () => Promise<any>;
  getContextUsage?: () => Promise<any>;
  setPermissionMode?: (mode: string) => Promise<void>;
  setModel?: (model?: string) => Promise<void>;
  applyFlagSettings?: (settings: any) => Promise<void>;
}) {
  const chunks: any[] = [];
  let push!: (c: any) => void;
  let done = false;
  let failure: unknown = null;
  const waiters: Array<() => void> = [];
  const control = { interrupt: 0, setModel: [] as any[], setPermissionMode: [] as string[], applyFlagSettings: [] as any[], stopTask: [] as string[] };

  async function* gen() {
    let i = 0;
    while (true) {
      while (i < chunks.length) yield chunks[i++];
      if (done) return;
      if (failure) throw failure;
      await new Promise<void>((r) => waiters.push(r));
    }
  }
  const q: ClaudeQueryLike = Object.assign(gen(), {
    interrupt: async () => { control.interrupt++; },
    setModel: async (m?: string) => { control.setModel.push(m); await opts?.setModel?.(m); },
    setPermissionMode: async (m: string) => { control.setPermissionMode.push(m); await opts?.setPermissionMode?.(m); },
    applyFlagSettings: async (s: any) => { control.applyFlagSettings.push(s); await opts?.applyFlagSettings?.(s); },
    stopTask: async (id: string) => { control.stopTask.push(id); },
    supportedCommands: async () => [],
    supportedModels: opts?.supportedModels ?? (async () => []),
    initializationResult: opts?.initializationResult ?? (async () => ({})),
    ...(opts?.getContextUsage ? { getContextUsage: opts.getContextUsage } : {}),
    close: () => { done = true; waiters.splice(0).forEach((w) => w()); },
  });
  push = (c) => { chunks.push(c); waiters.splice(0).forEach((w) => w()); };
  return {
    q, emit: (c: any) => push(c), control,
    finish: () => { done = true; waiters.splice(0).forEach((w) => w()); },
    // Makes the generator's NEXT iteration throw — used to simulate the SDK's
    // async iterator dying (process crash, transport error) mid-loop.
    fail: (err: unknown) => { failure = err; waiters.splice(0).forEach((w) => w()); },
  };
}

function makeDriver(opts?: {
  fake?: ReturnType<typeof makeFakeQuery>;
  stderrTail?: () => string;
  cwd?: string;
  readTranscript?: (cwd: string, agentSessionId: string) => Promise<any[]> | any[];
  lead?: { toolNames: readonly string[]; onReadOnlyViolation(detail: string): void };
}) {
  const sent: AbMessage[] = [];
  const exits: Array<{ exitCode: number | null }> = [];
  const order: string[] = [];
  let onExit: ((code: number | null) => void) | undefined;
  const fake = opts?.fake ?? makeFakeQuery();
  let controller!: PromptStreamController;
  const pushed: any[] = [];
  const sessionIds: string[] = [];
  const ended: string[] = [];
  let onElicitation!: OnElicitation;
  controller = { push: (m) => pushed.push(m), end: (reason) => ended.push(reason), isEnded: () => false };
  const driver = new ClaudeDriver({
    sessionId: "s1",
    sendMessage: (m) => { sent.push(m); order.push(m.type); },
    spawn: (args) => { onElicitation = args.onElicitation; onExit = args.onExit; return { query: fake.q, controller }; },
    onSessionId: (id) => sessionIds.push(id),
    onExited: (e) => { exits.push(e); order.push("exited"); },
    ...(opts?.lead ? { lead: opts.lead } : {}),
    ...(opts?.stderrTail ? { stderrTail: opts.stderrTail } : {}),
    ...(opts?.cwd ? { cwd: opts.cwd } : {}),
    ...(opts?.readTranscript ? { readTranscript: opts.readTranscript } : {}),
  });
  return { driver, sent, fake, pushed, sessionIds, ended, exits, order, exitChild: (code: number | null) => onExit?.(code), elicit: (...args: Parameters<OnElicitation>) => onElicitation(...args) };
}

describe("Claude MCP input", () => {
  it("surfaces native MCP form requests and returns the user's typed answers", async () => {
    const { driver, sent, elicit } = makeDriver();
    await driver.start();
    try {
      const result = elicit({ serverName: "existing-server", message: "Choose a workspace", requestedSchema: {
        type: "object", properties: { workspace: { type: "string" }, approved: { type: "boolean" } },
      } }, { signal: new AbortController().signal, requestId: "r1" });
      const questions = sent.filter((m) => m.type === "agent:question");
      expect(questions).toHaveLength(2);
      expect(questions[0]!.prompt).toContain("existing-server");
      driver.resolveQuestion(questions[0]!.questionId, "demo");
      driver.resolveQuestion(questions[1]!.questionId, "yes");
      expect(await result).toEqual({ action: "accept", content: { workspace: "demo", approved: true } });
    } finally { await driver.dispose(); }
  });

  it("surfaces URL authentication and leaves confirmation to the user", async () => {
    const { driver, sent, elicit } = makeDriver();
    await driver.start();
    try {
      const result = elicit({ serverName: "existing", message: "Authenticate", mode: "url", url: "https://example.com/auth" }, { signal: new AbortController().signal, requestId: "r1" });
      const question = sent.find((m) => m.type === "agent:question")!;
      expect(question.prompt).toContain("https://example.com/auth");
      driver.resolveQuestion(question.questionId, "done");
      expect(await result).toEqual({ action: "accept" });
    } finally { await driver.dispose(); }
  });

  it("retracts MCP questions when the native request is cancelled", async () => {
    const { driver, sent, elicit } = makeDriver();
    await driver.start();
    const abort = new AbortController();
    try {
      const result = elicit({ serverName: "existing", message: "Input", mode: "form" }, { signal: abort.signal, requestId: "r1" });
      abort.abort();
      expect(await result).toEqual({ action: "cancel" });
      expect(sent.some((m) => m.type === "agent:request-retracted")).toBe(true);
    } finally { await driver.dispose(); }
  });

  it("asks a field-less form as Allow/Deny and retracts it on cancel", async () => {
    const { driver, sent, elicit } = makeDriver();
    await driver.start();
    try {
      const form = { serverName: "existing", message: "Proceed?", requestedSchema: { type: "object" as const, properties: {} } };
      const allowed = elicit(form, { signal: new AbortController().signal, requestId: "r1" });
      const perm = sent.find((m) => m.type === "agent:permission-request")!;
      expect(perm.title).toBe("existing: Proceed?");
      driver.resolvePermission(perm.permissionId, "ok");
      expect(await allowed).toEqual({ action: "accept", content: {} });

      const abort = new AbortController();
      const cancelled = elicit(form, { signal: abort.signal, requestId: "r1" });
      abort.abort();
      expect(await cancelled).toEqual({ action: "cancel" });
      expect(sent.some((m) => m.type === "agent:request-retracted")).toBe(true);
      expect(sent.some((m) => m.type === "agent:question")).toBe(false);
    } finally { await driver.dispose(); }
  });

  it("declines malformed JSON answers", async () => {
    const { driver, sent, elicit } = makeDriver();
    await driver.start();
    try {
      const result = elicit({ serverName: "existing", message: "Input", mode: "form" }, { signal: new AbortController().signal, requestId: "r1" });
      const question = sent.find((m) => m.type === "agent:question")!;
      driver.resolveQuestion(question.questionId, "not json");
      expect(await result).toEqual({ action: "decline" });
    } finally { await driver.dispose(); }
  });
});

// fake.emit() feeds the driver's manually-driven async generator; the
// consumeLoop's `for await` only resumes on a later tick (JS generator
// semantics), so tests must yield back to the event loop before asserting
// on its effects (same pattern as codex-jsonrpc.test.ts's pushInbound()).
async function flush() {
  await new Promise((r) => setImmediate(r));
}

describe("ClaudeDriver.start", () => {
  it("returns immediately from start() and surfaces session_id via onSessionId after init", async () => {
    const { driver, fake, sessionIds } = makeDriver();
    const id = await driver.start();       // must NOT hang — no init emitted yet
    expect(id).toBeUndefined();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-opus-4-8",
      slash_commands: ["code-review", "compact"], skills: ["code-review"] });
    await flush();
    expect(sessionIds).toContain("sess-1");
  });

  it("start() does not block on system:init (regression: startup deadlock)", async () => {
    const { driver } = makeDriver();
    // No init chunk is emitted. Before the fix this awaited system:init forever.
    const id = await Promise.race([
      driver.start(),
      new Promise<string>((_r, rej) => setTimeout(() => rej(new Error("start() hung awaiting init")), 1000)),
    ]);
    expect(id).toBeUndefined();
  });

  it("emits agent:capabilities with commands from the init chunk", async () => {
    const { driver, sent, fake } = makeDriver();
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-opus-4-8",
      slash_commands: ["code-review", "security-review"], skills: [] });
    await flush();
    // Both the eager start()-time discovery and onInit's own discovery emit a
    // capabilities frame; find the one carrying commands rather than assuming
    // ordering between the two independent async chains.
    const caps = sent.filter((m) => m.type === "agent:capabilities")
      .find((m) => m.type === "agent:capabilities" && m.commands?.some((c: any) => c.name === "code-review"));
    expect(caps).toBeDefined();
  });

  it("emits real capabilities from initializationResult() before any prompt is sent or init chunk arrives", async () => {
    // initializationResult() is a control-channel RPC that resolves even with
    // nothing pushed to the prompt stream (probe-verified against the real
    // binary), so the real catalog is available at session create — before the
    // first prompt's init chunk — not lazily deferred to it.
    const fake = makeFakeQuery({
      initializationResult: async () => ({
        models: [{ value: "opus", displayName: "Opus" }],
        commands: [{ name: "code-review", description: "Review changes" }],
      }),
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start(); // no init chunk emitted, no prompt() called
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities")
      .find((m) => m.type === "agent:capabilities" && m.models?.some((mo: any) => mo.id === "opus"));
    expect(caps).toBeDefined();
    if (caps?.type === "agent:capabilities") {
      expect(caps.commands?.some((c: any) => c.name === "code-review")).toBe(true);
    }
  });

  it("keeps early config picks queued when eager discovery fails, applying them once onInit's catalog arrives", async () => {
    // If initializationResult() rejects, the config gate must stay closed so a
    // pick made before the first prompt isn't flushed against an empty catalog
    // and dropped by resolveConfigPick — onInit's discoverModels() is the
    // fallback that populates the catalog and applies the queued pick.
    const models = [{ value: "opus", displayName: "Opus", supportsEffort: true, supportedEffortLevels: ["low", "high"] }];
    const fake = makeFakeQuery({
      initializationResult: async () => { throw new Error("boot failed"); },
      supportedModels: async () => models,
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    // Pick arrives after the failed eager discovery but before any prompt/init.
    driver.setConfig("model", "opus");
    expect(fake.control.setModel).toEqual([]); // queued, not applied against []
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "opus", slash_commands: [], skills: [] });
    await flush();
    expect(fake.control.setModel).toEqual(["opus"]); // onInit's catalog flushed it
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") expect(caps.currentModelId).toBe("opus");
  });

  it("keeps early config picks queued when eager discovery resolves with an EMPTY catalog", async () => {
    // A successful initializationResult() that carries models: [] is not a real
    // catalog — the gate must stay closed exactly as on a throw, or the queued
    // pick would flush against [] and be dropped with no fallback to recover it.
    const models = [{ value: "opus", displayName: "Opus", supportsEffort: true, supportedEffortLevels: ["low", "high"] }];
    const fake = makeFakeQuery({
      initializationResult: async () => ({ models: [] }), // resolves, but empty
      supportedModels: async () => models,
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    driver.setConfig("model", "opus");
    expect(fake.control.setModel).toEqual([]); // queued, gate stayed closed on []
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "opus", slash_commands: [], skills: [] });
    await flush();
    expect(fake.control.setModel).toEqual(["opus"]); // onInit's catalog flushed it
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") expect(caps.currentModelId).toBe("opus");
  });

  it("emits an initial agent:capabilities frame synchronously from start(), before any init chunk", async () => {
    // Regression: the SDK boots its subprocess (and emits system:init) lazily
    // on the first prompt-stream push, so without an early frame nothing
    // reaches the app between session:start and the user's own first prompt —
    // the app's per-session loading indicator (flipped by the first inbound
    // frame; see agent_session_service.dart) stays stuck on a spinner instead
    // of showing "Send a message to start".
    const { driver, sent } = makeDriver();
    await driver.start(); // no init chunk emitted — must still produce a frame
    const caps = sent.find((m) => m.type === "agent:capabilities");
    expect(caps).toBeDefined();
    // The early frame is explicitly not-ready: models aren't discovered yet, so
    // the app shows a loading indicator rather than an empty selector row.
    if (caps?.type === "agent:capabilities") {
      expect(caps.ready).toBe(false);
      // Nothing in the Claude backend implements revert, so it must not be offered.
      expect(caps.canRevert).toBe(false);
    }
  });

  it("flips ready:false → ready:true once the model catalog is discovered", async () => {
    const fake = makeFakeQuery({ supportedModels: async () => [{ value: "opus", displayName: "Opus" }] });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    const first = sent.find((m) => m.type === "agent:capabilities") as any;
    expect(first.ready).toBe(false);
    expect(first.models).toEqual([]);
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "opus", slash_commands: [], skills: [] });
    await flush();
    const last = sent.filter((m) => m.type === "agent:capabilities").at(-1) as any;
    expect(last.ready).toBe(true);
    expect(last.models.length).toBeGreaterThan(0);
  });
});

describe("ClaudeDriver turn lifecycle", () => {
  async function started() {
    const h = makeDriver();
    const p = h.driver.start();
    h.fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-opus-4-8", slash_commands: [], skills: [] });
    await p;
    return h;
  }

  it("prompt() emits turn-start and pushes a user message", async () => {
    const { driver, sent, pushed } = await started();
    await driver.prompt("hi there");
    expect(sent.find((m) => m.type === "agent:turn-start")).toBeDefined();
    expect(pushed[0].message.content).toBe("hi there");
  });

  it("echoes the user prompt as an agent:item-added(message) — the SDK never does", async () => {
    const { driver, sent } = await started();
    await driver.prompt("hi");
    const added = sent
      .filter((m) => m.type === "agent:item-added")
      .map((m) => (m as any).item)
      .find((i: any) => i.role === "user");
    expect(added?.kind).toBe("message");
    expect(added?.text).toBe("hi");
  });

  it("maps an assistant text block to agent:item-added(message)", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit({ type: "assistant", message: { content: [{ type: "text", text: "hello" }] }, uuid: "u1", session_id: "sess-1" });
    await flush();
    const added = sent
      .filter((m) => m.type === "agent:item-added")
      .map((m) => (m as any).item)
      .find((i: any) => i.role === "assistant");
    expect(added?.kind).toBe("message");
    expect(added?.text).toBe("hello");
  });

  it("maps a tool_use block to a tool_call item with the right toolKind", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("run ls");
    fake.emit({ type: "assistant", message: { content: [{ type: "tool_use", id: "t1", name: "Bash", input: { command: "ls" } }] }, uuid: "u2", session_id: "sess-1" });
    await flush();
    const added = sent.filter((m) => m.type === "agent:item-added").map((m) => (m as any).item);
    const tool = added.find((i: any) => i.kind === "tool_call");
    expect(tool?.toolKind).toBe("shell");
  });

  it("keeps title/toolKind when a tool completes (item frames are full replacements)", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("run ls");
    fake.emit({ type: "assistant", message: { content: [{ type: "tool_use", id: "t1", name: "Bash", input: { command: "ls" } }] }, uuid: "u2", session_id: "sess-1" });
    await flush();
    fake.emit({ type: "user", message: { role: "user", content: [{ type: "tool_result", tool_use_id: "t1", content: "ok" }] }, session_id: "sess-1" });
    await flush();
    const updated = sent.filter((m) => m.type === "agent:item-updated")
      .map((m) => (m as any).item).find((i: any) => i.itemId === "tool:t1");
    expect(updated?.status).toBe("completed");
    expect(updated?.toolKind).toBe("shell");
    expect(updated?.title).toBe("Bash");
    expect(updated?.display).toEqual({ action: "list", target: "." });
  });

  it("describes a non-exploring Bash call as a run", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("test");
    fake.emit({ type: "assistant", message: { content: [{ type: "tool_use", id: "t1", name: "Bash", input: { command: "bun test" } }] }, uuid: "u2", session_id: "sess-1" });
    await flush();
    fake.emit({ type: "user", message: { role: "user", content: [{ type: "tool_result", tool_use_id: "t1", content: "ok" }] }, session_id: "sess-1" });
    await flush();
    const updated = sent.filter((m) => m.type === "agent:item-updated")
      .map((m) => (m as any).item).find((i: any) => i.itemId === "tool:t1");
    expect(updated?.display).toEqual({ action: "run", target: "bun test" });
    expect(updated?.title).toBe("Bash");
  });

  it("emits agent:turn-end(end_turn) and usage with the model context window", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit({ type: "result", subtype: "success", is_error: false, session_id: "sess-1",
      usage: { input_tokens: 3, output_tokens: 2 },
      modelUsage: {
        "claude-opus-4-8": {
          inputTokens: 3, outputTokens: 2, cacheReadInputTokens: 0, cacheCreationInputTokens: 0,
          webSearchRequests: 0, costUSD: 0.01, contextWindow: 200_000, maxOutputTokens: 32_000,
        },
      },
      duration_ms: 10, num_turns: 1 });
    await flush();
    const end = sent.find((m) => m.type === "agent:turn-end");
    expect(end?.type).toBe("agent:turn-end");
    if (end?.type === "agent:turn-end") expect(end.stopReason).toBe("end_turn");
    const usage = sent.find((m) => m.type === "agent:usage");
    expect(usage?.type).toBe("agent:usage");
    if (usage?.type === "agent:usage") expect(usage.contextWindow).toBe(200_000);
  });

  it("uses the selected model's context window after a live model change", async () => {
    const models = [
      { value: "opus", displayName: "Opus", resolvedModel: "claude-opus-4-8" },
      { value: "sonnet", displayName: "Sonnet", resolvedModel: "claude-sonnet-5" },
    ];
    const fake = makeFakeQuery({
      initializationResult: async () => ({ models }),
      supportedModels: async () => models,
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1",
      model: "claude-opus-4-8", slash_commands: [], skills: [] });
    await flush();
    driver.setConfig("model", "sonnet");
    await driver.prompt("hi");
    fake.emit({ type: "result", subtype: "success", is_error: false, session_id: "sess-1",
      usage: { input_tokens: 3, output_tokens: 2 },
      modelUsage: {
        "claude-opus-4-8": { contextWindow: 200_000 },
        "claude-sonnet-5": { contextWindow: 1_000_000 },
      },
      duration_ms: 10, num_turns: 1 });
    await flush();

    const usage = sent.findLast((m) => m.type === "agent:usage");
    expect(usage?.type).toBe("agent:usage");
    if (usage?.type === "agent:usage") expect(usage.contextWindow).toBe(1_000_000);
  });

  it("emits an error agent:turn-end when the consume loop dies mid-turn", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    // The SDK's async iterator throws (process crash) before any `result` chunk.
    fake.fail(new Error("boom"));
    await flush();
    const end = sent.find((m) => m.type === "agent:turn-end");
    expect(end?.type).toBe("agent:turn-end");
    if (end?.type === "agent:turn-end") {
      expect(end.stopReason).toBe("error");
      expect(end.error).toBeDefined();
    }
  });
});

describe("ClaudeDriver permissions", () => {
  async function started() {
    const h = makeDriver();
    const p = h.driver.start();
    h.fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await p;
    return h;
  }

  it("canUseTool emits agent:permission-request and resolves allow", async () => {
    const { driver, sent } = await started();
    const cut = (driver as any).makeCanUseTool();
    const decision = cut("Bash", { command: "rm x" }, { toolUseID: "t1", requestId: "r1" });
    const req = sent.find((m) => m.type === "agent:permission-request");
    expect(req).toBeDefined();
    const permissionId = (req as any).permissionId;
    driver.resolvePermission(permissionId, "once");
    await expect(decision).resolves.toEqual({ behavior: "allow", updatedInput: { command: "rm x" } });
  });

  it("resolves deny on reject", async () => {
    const { driver, sent } = await started();
    const cut = (driver as any).makeCanUseTool();
    const decision = cut("Bash", { command: "rm x" }, { toolUseID: "t2", requestId: "r2" });
    const permissionId = (sent.find((m) => m.type === "agent:permission-request") as any).permissionId;
    driver.resolvePermission(permissionId, "reject");
    const res = await decision;
    expect(res.behavior).toBe("deny");
  });

  it("offers Always only with SDK suggestions and returns them as updatedPermissions", async () => {
    const { driver, sent } = await started();
    const cut = (driver as any).makeCanUseTool();
    const suggestions = [{ type: "addRules", rules: [{ toolName: "Bash" }], behavior: "allow", destination: "session" }];
    const decision = cut("Bash", { command: "ls" }, { toolUseID: "t9", requestId: "r9", suggestions });
    const req = sent.filter((m) => m.type === "agent:permission-request").at(-1) as any;
    expect(req.options.some((o: any) => o.optionId === "always")).toBe(true);
    driver.resolvePermission(req.permissionId, "always");
    const res = await decision;
    expect(res.behavior).toBe("allow");
    expect(res.updatedPermissions).toEqual(suggestions);
  });

  it("intercepts AskUserQuestion as agent:question, answering via the answers map", async () => {
    const { driver, sent } = await started();
    const cut = (driver as any).makeCanUseTool();
    const decision = cut("AskUserQuestion", { questions: [{ question: "Pick", options: [{ label: "A" }, { label: "B" }] }] }, { toolUseID: "t3", requestId: "r3" });
    const q = sent.find((m) => m.type === "agent:question");
    expect(q).toBeDefined();
    const questionId = (q as any).questionId;
    driver.resolveQuestion(questionId, "0");
    const res = await decision;
    expect(res.behavior).toBe("allow");
    // SDK contract: answers map keyed by question text on updatedInput.
    expect(res.updatedInput.answers).toEqual({ Pick: "A" });
  });
});

describe("ClaudeDriver control", () => {
  async function started() {
    const h = makeDriver();
    const p = h.driver.start();
    h.fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await p;
    return h;
  }

  // The client sends the turnId it renders as open. If its turn-end was lost it
  // names a turn that already finished, and interrupting whatever is live now
  // would kill a turn the user never asked to stop — while the phantom stayed
  // open, since returning true suppresses the manager's reconciling turn-end.
  it("cancel() refuses a stale turnId: the live turn is not interrupted", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("long task");
    const live = sent.find((m) => m.type === "agent:turn-start") as any;
    expect(await driver.cancel(`${live.turnId}-stale`)).toBe(false);
    expect(fake.control.interrupt).toBe(0);
    // The live turn is untouched: it still cancels when named, proving the
    // refusal above didn't poison cancelRequested on the way through.
    expect(await driver.cancel(live.turnId)).toBe(true);
    expect(fake.control.interrupt).toBe(1);
  });

  // Older clients (and the manager's own callers) omit it — cancel whatever
  // is live, which is the long-standing behavior.
  it("cancel() with no turnId still interrupts the live turn", async () => {
    const { driver, fake } = await started();
    await driver.prompt("long task");
    expect(await driver.cancel()).toBe(true);
    expect(fake.control.interrupt).toBe(1);
  });

  it("cancel() interrupts and marks the next result as cancelled", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("long task");
    await driver.cancel();
    expect(fake.control.interrupt).toBe(1);
    fake.emit({ type: "result", subtype: "success", is_error: false, session_id: "sess-1", usage: {} });
    await flush();
    const end = sent.find((m) => m.type === "agent:turn-end");
    if (end?.type === "agent:turn-end") expect(end.stopReason).toBe("cancelled");
  });

  it("compact() pushes a /compact user message", async () => {
    const { driver, pushed } = await started();
    await driver.compact();
    expect(pushed.at(-1).message.content).toBe("/compact");
  });
});

describe("ClaudeDriver resume", () => {
  it("start(resumeId) that returns a DIFFERENT session_id logs+continues (no throw)", async () => {
    const h = makeDriver();
    const id = await h.driver.start("old-sess");
    // start() resolves immediately, before any init is emitted.
    expect(id).toBeUndefined();
    // SDK reports a fresh id (resume silently failed / forked)
    h.fake.emit({ type: "system", subtype: "init", session_id: "new-sess", model: "m", slash_commands: [], skills: [] });
    await flush();
    // v1 policy: accept the reported id and continue on it (fresh session);
    // the id is surfaced via onSessionId, not start()'s return value.
    expect(h.sessionIds).toContain("new-sess");
  });
});

describe("ClaudeDriver dispose", () => {
  it("resolves once the fake query's iterator completes (close() ends the stream)", async () => {
    const { driver, fake } = makeDriver();
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await flush();
    // dispose() calls q.close(), which the fake wires to end its generator;
    // if dispose() didn't await the consume loop this would resolve trivially
    // regardless, so the real assertion is that it resolves promptly at all
    // (a regression would hang until the 6s grace timer or abort() fired).
    await Promise.race([
      driver.dispose(),
      new Promise((_r, rej) => setTimeout(() => rej(new Error("dispose() did not resolve")), 2000)),
    ]);
  });

  it("emits no agent:error when the consume loop dies after dispose", async () => {
    const { driver, fake, sent } = makeDriver();
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await flush();
    await driver.dispose();
    await flush();
    expect(sent.some((m) => m.type === "agent:error")).toBe(false);
  });
});

describe("ClaudeDriver process exit", () => {
  const init = { type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] };

  it("reports the child's exit code once, after the turn closes, when the stream dies mid-turn", async () => {
    const { driver, fake, order, exits, exitChild } = makeDriver();
    await driver.start();
    fake.emit(init);
    await flush();
    await driver.prompt("hi");
    order.length = 0;
    exitChild(1);
    fake.fail(new Error("Claude Code process exited with code 1"));
    await flush();
    expect(order).toEqual(["agent:error", "agent:turn-end", "exited"]);
    expect(exits).toEqual([{ exitCode: 1 }]);
  });

  it("reports a clean exit of an idle session", async () => {
    const { driver, fake, sent, exits, exitChild } = makeDriver();
    await driver.start();
    fake.emit(init);
    await flush();
    exitChild(0);
    fake.finish();
    await flush();
    const err = sent.find((m) => m.type === "agent:error");
    expect(err?.type === "agent:error" && err.error.message).toBe("claude session ended unexpectedly (exit 0)");
    expect(exits).toEqual([{ exitCode: 0 }]);
  });

  it("parses the code from the SDK's error when the child never reported one", async () => {
    const { driver, fake, exits } = makeDriver();
    await driver.start();
    fake.emit(init);
    await flush();
    fake.fail(new Error("Claude Code process exited with code 3"));
    await flush();
    expect(exits).toEqual([{ exitCode: 3 }]);
  });

  it("reports no code when the SDK's error names none", async () => {
    const { driver, fake, exits } = makeDriver();
    await driver.start();
    fake.fail(new Error("boom"));
    await flush();
    expect(exits).toEqual([{ exitCode: null }]);
  });

  it("stays silent when the stream dies after dispose()", async () => {
    const { driver, fake, exits, exitChild } = makeDriver();
    await driver.start();
    fake.emit(init);
    await flush();
    await driver.dispose();
    exitChild(1);
    fake.fail(new Error("Claude Code process exited with code 1"));
    await flush();
    expect(exits).toEqual([]);
  });

  it("stays silent when the stream dies after a Lead read-only stop", async () => {
    const violations: string[] = [];
    const { driver, fake, exits, exitChild } = makeDriver({
      lead: { toolNames: ["get_state"], onReadOnlyViolation: (d) => violations.push(d) },
    });
    await driver.start();
    fake.emit({ ...init, tools: ["Read", "Bash"], mcp_servers: [] });
    await flush();
    expect(violations).toHaveLength(1);
    exitChild(1);
    fake.fail(new Error("Claude Code process exited with code 1"));
    await flush();
    expect(exits).toEqual([]);
  });
});

describe("ClaudeDriver stderr on unexpected loop death", () => {
  it("appends the stderr tail to the emitted agent:error message", async () => {
    const fake = makeFakeQuery();
    const { driver, sent } = makeDriver({ fake, stderrTail: () => "AUTH EXPIRED" });
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await flush();
    // Simulate the SDK's async iterator throwing (process crash, transport error).
    fake.fail(new Error("boom"));
    await flush();
    const err = sent.find((m) => m.type === "agent:error");
    expect(err).toBeDefined();
    if (err?.type === "agent:error") {
      expect(err.error.message).toContain("AUTH EXPIRED");
    }
  });
});

describe("ClaudeDriver set-config race with model discovery", () => {
  it("applies a setConfig('model', ...) that arrives before supportedModels() resolves", async () => {
    let resolveModels!: (v: any[]) => void;
    const modelsPromise = new Promise<any[]>((r) => { resolveModels = r; });
    // Hold the eager start()-time discovery pending forever so this race is
    // exercised against onInit's discoverModels() specifically (the scenario
    // under test), independent of the separate eager discovery path.
    const fake = makeFakeQuery({
      supportedModels: () => modelsPromise,
      initializationResult: () => new Promise(() => {}),
    });
    const { driver, sent } = makeDriver({ fake });
    const startP = driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m1", slash_commands: [], skills: [] });
    // onInit is now async and awaits discoverModels(), which is blocked on
    // modelsPromise — give the consume loop a tick to reach that await point.
    await flush();
    // setConfig arrives while capsDiscovered is still false (discovery pending).
    driver.setConfig("model", "m2");
    // Resolve model discovery with the catalog that makes "m2" a valid pick.
    resolveModels([{ value: "m2", displayName: "Model Two" }]);
    await startP;
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    expect(caps).toBeDefined();
    if (caps?.type === "agent:capabilities") {
      expect(caps.currentModelId).toBe("m2");
    }
  });
});

describe("ClaudeDriver effort", () => {
  it("surfaces efforts[] on a model from initializationResult()'s supportsEffort/supportedEffortLevels", async () => {
    const fake = makeFakeQuery({
      initializationResult: async () => ({
        models: [{ value: "opus", displayName: "Opus", supportsEffort: true, supportedEffortLevels: ["low", "high", "max"] }],
      }),
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities")
      .find((m) => m.type === "agent:capabilities" && m.models?.some((mo: any) => mo.id === "opus"));
    expect(caps).toBeDefined();
    if (caps?.type === "agent:capabilities") {
      expect(caps.models?.find((mo: any) => mo.id === "opus")?.efforts).toEqual(["low", "high", "max"]);
    }
  });

  it("resolves the synthetic \"default\" row to its concrete model at session create, populating the model + effort pills before the first prompt", async () => {
    // Option B: don't surface a bare "Default" — follow the default row's
    // resolvedModel to the concrete alias ("opus"): without a currentModelId
    // the app hides the effort pill and resolveConfigPick rejects effort picks.
    const models = [
      { value: "default", displayName: "Default", resolvedModel: "claude-opus-4-8", supportsEffort: true, supportedEffortLevels: ["low", "high", "max"] },
      { value: "opus", displayName: "Opus", resolvedModel: "claude-opus-4-8", supportsEffort: true, supportedEffortLevels: ["low", "high"] },
    ];
    const fake = makeFakeQuery({ initializationResult: async () => ({ models }) });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    expect(caps?.type).toBe("agent:capabilities");
    if (caps?.type === "agent:capabilities") {
      expect(caps.currentModelId).toBe("opus"); // concrete alias, not "default"
      expect(caps.currentEffortId).toBeUndefined();
    }
    expect(fake.control.applyFlagSettings).toEqual([]);
  });

  it("maps system:init.model (a resolved wire id) back to the catalog alias for currentModelId", async () => {
    // No "default" row: currentModelId comes from the first prompt's init, whose
    // `model` is the resolved id ("claude-opus-4-8"). It must map to the alias
    // row ("opus") the app looks models up by, not be stored raw (which matches
    // nothing).
    const models = [{ value: "opus", displayName: "Opus", resolvedModel: "claude-opus-4-8", supportsEffort: true, supportedEffortLevels: ["low", "high"] }];
    const fake = makeFakeQuery({ initializationResult: async () => ({ models }), supportedModels: async () => models });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-opus-4-8", slash_commands: [], skills: [] });
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") expect(caps.currentModelId).toBe("opus");
  });

  it("does not infer a native effort default from the catalog order", async () => {
    const models = [{ value: "opus", displayName: "Opus", supportsEffort: true, supportedEffortLevels: ["low", "high", "xhigh", "max"] }];
    const fake = makeFakeQuery({ initializationResult: async () => ({ models }) });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities")
      .find((m) => m.type === "agent:capabilities" && m.models?.some((mo: any) => mo.id === "opus"));
    if (caps?.type === "agent:capabilities") {
      expect(caps.models?.find((mo: any) => mo.id === "opus")?.defaultEffort).toBeUndefined();
    }
  });

  it("never seeds the appended \"ultracode\" pseudo-rung as a default effort (single-rung xhigh model)", async () => {
    // The synthetic option must never activate ultracode during discovery.
    const models = [{ value: "opus", displayName: "Opus", supportsEffort: true, supportedEffortLevels: ["xhigh"] }];
    const fake = makeFakeQuery({ initializationResult: async () => ({ models }), supportedModels: async () => models });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") {
      expect(caps.models?.find((mo: any) => mo.id === "opus")?.efforts).toEqual(["xhigh", "ultracode"]);
      expect(caps.models?.find((mo: any) => mo.id === "opus")?.defaultEffort).toBeUndefined();
      expect(caps.currentEffortId).toBeUndefined();
    }
    // No effort was applied (in particular, no bogus {effortLevel:"ultracode"}).
    expect(fake.control.applyFlagSettings).toEqual([]);
  });

  it("preserves native effort when system:init reconciles to a different model", async () => {
    const models = [
      { value: "default", displayName: "Default", resolvedModel: "claude-sonnet-5", supportsEffort: true, supportedEffortLevels: ["low", "medium", "high"] },
      { value: "sonnet", displayName: "Sonnet", resolvedModel: "claude-sonnet-5", supportsEffort: true, supportedEffortLevels: ["low", "medium", "high"] },
      { value: "opus", displayName: "Opus", resolvedModel: "claude-opus-4-8", supportsEffort: true, supportedEffortLevels: ["low", "high"] },
    ];
    const fake = makeFakeQuery({ initializationResult: async () => ({ models }), supportedModels: async () => models });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-opus-4-8", slash_commands: [], skills: [] });
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") {
      expect(caps.currentModelId).toBe("opus");
      expect(caps.currentEffortId).toBeUndefined();
    }
    expect(fake.control.applyFlagSettings).toEqual([]);
  });

  it("falls back to the first concrete model so currentModelId is never blank when the default row can't resolve", async () => {
    // The "default" row lacks a resolvedModel, so Option B can't follow it to a
    // concrete model — but currentModelId must still be set (the app hides the
    // effort pill and rejects effort picks without one). Fall back to the first
    // concrete row rather than leaving it blank.
    const models = [
      { value: "default", displayName: "Default", supportsEffort: true, supportedEffortLevels: ["low", "high"] },
      { value: "opus", displayName: "Opus", supportsEffort: true, supportedEffortLevels: ["low", "high"] },
    ];
    const fake = makeFakeQuery({ initializationResult: async () => ({ models }) });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") expect(caps.currentModelId).toBe("opus");
  });

  it("falls back to the \"default\" row when it is the only catalog entry, rather than leaving currentModelId blank", async () => {
    const models = [{ value: "default", displayName: "Default", supportsEffort: true, supportedEffortLevels: ["low", "high"] }];
    const fake = makeFakeQuery({ initializationResult: async () => ({ models }) });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") expect(caps.currentModelId).toBe("default");
  });

  it("does not override an explicit constructor model with the default row", async () => {
    const models = [
      { value: "default", displayName: "Default", supportsEffort: true, supportedEffortLevels: ["low", "high"] },
      { value: "opus", displayName: "Opus", supportsEffort: true, supportedEffortLevels: ["low", "high"] },
    ];
    const fake = makeFakeQuery({ initializationResult: async () => ({ models }) });
    const sent: AbMessage[] = [];
    const controller: PromptStreamController = { push: () => {}, end: () => {}, isEnded: () => false };
    const driver = new ClaudeDriver({
      sessionId: "s1", model: "opus",
      sendMessage: (m) => sent.push(m),
      spawn: () => ({ query: fake.q, controller }),
    });
    await driver.start();
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") expect(caps.currentModelId).toBe("opus");
  });

  it("setConfig('effort', ...) applies via applyFlagSettings and echoes currentEffortId", async () => {
    // onInit's own discoverModels() (supportedModels()) runs after the eager
    // start()-time discovery and overwrites capModels — override both so they
    // agree, mirroring the real binary where both RPCs report the same catalog.
    const models = [{ value: "opus", displayName: "Opus", supportsEffort: true, supportedEffortLevels: ["low", "high"] }];
    const fake = makeFakeQuery({
      initializationResult: async () => ({ models }),
      supportedModels: async () => models,
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "opus", slash_commands: [], skills: [] });
    await flush();
    driver.setConfig("effort", "high");
    expect(fake.control.applyFlagSettings).toEqual([
      { effortLevel: "high", ultracode: false },
    ]);
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") expect(caps.currentEffortId).toBe("high");
  });

  it("clears effort via applyFlagSettings(null) when switching to a model that doesn't support it", async () => {
    const models = [
      { value: "opus", displayName: "Opus", supportsEffort: true, supportedEffortLevels: ["low", "high"] },
      { value: "haiku", displayName: "Haiku" },
    ];
    const fake = makeFakeQuery({
      initializationResult: async () => ({ models }),
      supportedModels: async () => models,
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "opus", slash_commands: [], skills: [] });
    await flush();
    driver.setConfig("effort", "high");
    driver.setConfig("model", "haiku");
    expect(fake.control.applyFlagSettings).toEqual([
      { effortLevel: "high", ultracode: false },
      { effortLevel: null, ultracode: false },
    ]);
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") expect(caps.currentEffortId).toBeUndefined();
  });

  it("offers \"ultracode\" as the top effort rung for xhigh-capable models and applies it via the ultracode flag", async () => {
    // ultracode is a session flag (xhigh + dynamic workflows), not an
    // effortLevel value — it must be gated on xhigh and set on its own key.
    const models = [
      { value: "opus", displayName: "Opus", supportsEffort: true, supportedEffortLevels: ["low", "high", "xhigh", "max"] },
      { value: "haiku", displayName: "Haiku" },
    ];
    const fake = makeFakeQuery({ initializationResult: async () => ({ models }), supportedModels: async () => models });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "opus", slash_commands: [], skills: [] });
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (caps?.type === "agent:capabilities") {
      // Appended after the catalog levels; haiku (no xhigh) never gets it.
      expect(caps.models?.find((mo: any) => mo.id === "opus")?.efforts).toEqual(["low", "high", "xhigh", "max", "ultracode"]);
      expect(caps.models?.find((mo: any) => mo.id === "haiku")?.efforts).toBeUndefined();
    }
    driver.setConfig("effort", "ultracode");
    expect(fake.control.applyFlagSettings).toEqual([
      { ultracode: true },
    ]);
    // Dropping back to a concrete level lifts the sticky flag.
    driver.setConfig("effort", "high");
    expect(fake.control.applyFlagSettings.at(-1)).toEqual({ effortLevel: "high", ultracode: false });
    const after = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (after?.type === "agent:capabilities") expect(after.currentEffortId).toBe("high");
  });
});

describe("ClaudeDriver permission modes", () => {
  it("advertises exactly the modes the registry classifies for the scheduler's approval cap", async () => {
    // A mode the chat offers but the registry does not list would be unclassified, and a listed one it never offers
    // could not be picked; the cap is only sound while the two lists are the same.
    const { driver, sent } = makeDriver();
    await driver.start();
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    expect(caps?.type).toBe("agent:capabilities");
    if (caps?.type === "agent:capabilities") {
      expect(caps.modes?.map((m: any) => m.id)).toEqual(agentSpec("claude-code")?.chatPermissionModes?.map((m) => m.id));
    }
  });

  it("advertises the \"auto\" permission mode and applies it via setPermissionMode", async () => {
    // Give eager discovery a real catalog so the config gate opens at start()
    // (the real binary always returns one) — mirrors production, where a mode
    // pick before the first prompt applies immediately.
    const fake = makeFakeQuery({ initializationResult: async () => ({ models: [{ value: "opus", displayName: "Opus" }] }) });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    expect(caps?.type).toBe("agent:capabilities");
    if (caps?.type === "agent:capabilities") {
      expect(caps.modes?.map((m: any) => m.id)).toContain("auto");
    }
    driver.setConfig("mode", "auto");
    expect(fake.control.setPermissionMode).toContain("auto");
    const after = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    if (after?.type === "agent:capabilities") expect(after.currentModeId).toBe("auto");
  });

  it("survives a CLI control call that rejects the mode as unavailable", async () => {
    // The CLI gates "auto" per-model and answers an unsupported pick with an
    // error verdict, which the SDK surfaces as a rejected setPermissionMode.
    // Unhandled, it reaches the host's process-level unhandledRejection hook
    // and takes down every project on the machine.
    const fake = makeFakeQuery({
      initializationResult: async () => ({ models: [{ value: "opus", displayName: "Opus" }] }),
      setPermissionMode: async (m) => {
        throw new Error(`Cannot set permission mode to ${m}: auto mode unavailable for this model`);
      },
    });
    const { driver } = makeDriver({ fake });
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", permissionMode: "default", slash_commands: [], skills: [] });
    await flush();

    const unhandled: unknown[] = [];
    const onUnhandled = (e: unknown) => unhandled.push(e);
    process.on("unhandledRejection", onUnhandled);
    try {
      driver.setConfig("mode", "auto");
      await flush();
      await flush();
    } finally {
      process.off("unhandledRejection", onUnhandled);
    }
    expect(unhandled).toEqual([]);
  });

  it("rolls the mode selection back to the live one when the CLI rejects it", async () => {
    const fake = makeFakeQuery({
      initializationResult: async () => ({ models: [{ value: "opus", displayName: "Opus" }] }),
      setPermissionMode: async (m) => {
        if (m === "auto") throw new Error("auto mode unavailable for this model");
      },
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", permissionMode: "default", slash_commands: [], skills: [] });
    await flush();

    driver.setConfig("mode", "auto");
    await flush();
    await flush();
    // The optimistic write must not outlive the rejection — otherwise the app's
    // pill reads "Auto" while the session is still on default.
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    expect(caps?.type === "agent:capabilities" && caps.currentModeId).toBe("default");
  });

  it("keeps an accepted mode selection applied", async () => {
    const fake = makeFakeQuery({ initializationResult: async () => ({ models: [{ value: "opus", displayName: "Opus" }] }) });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", permissionMode: "default", slash_commands: [], skills: [] });
    await flush();

    driver.setConfig("mode", "plan");
    await flush();
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    expect(caps?.type === "agent:capabilities" && caps.currentModeId).toBe("plan");
  });
});

describe("ClaudeDriver permissionMode seeding", () => {
  it("seeds currentModeId from the init chunk's permissionMode", async () => {
    const { driver, sent, fake } = makeDriver();
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", permissionMode: "default", slash_commands: [], skills: [] });
    await flush();
    // The eager start()-time discovery and onInit's own discovery race
    // independently; find the frame carrying currentModeId (only onInit seeds
    // it) rather than assuming ordering between the two.
    const caps = sent.filter((m) => m.type === "agent:capabilities")
      .find((m) => m.type === "agent:capabilities" && m.currentModeId != null);
    expect(caps).toBeDefined();
    if (caps?.type === "agent:capabilities") {
      expect(caps.currentModeId).toBe("default");
    }
  });

  it("re-emits capabilities when a system:status chunk reports a live mode change", async () => {
    const { driver, sent, fake } = makeDriver();
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", permissionMode: "default", slash_commands: [], skills: [] });
    await flush();
    // CLI-side toggle (e.g. shift+tab into plan mode) — arrives as a status chunk.
    fake.emit({ type: "system", subtype: "status", status: null, permissionMode: "plan", session_id: "sess-1" });
    await flush();
    const caps = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    expect(caps?.type === "agent:capabilities" && caps.currentModeId).toBe("plan");
  });

  it("does not re-emit for a status chunk whose mode is unchanged", async () => {
    const { driver, sent, fake } = makeDriver();
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", permissionMode: "default", slash_commands: [], skills: [] });
    await flush();
    const before = sent.filter((m) => m.type === "agent:capabilities").length;
    // A compaction status chunk (no mode change) must not spam a capabilities frame.
    fake.emit({ type: "system", subtype: "status", status: "compacting", permissionMode: "default", session_id: "sess-1" });
    await flush();
    const after = sent.filter((m) => m.type === "agent:capabilities").length;
    expect(after).toBe(before);
  });
});

describe("ClaudeDriver getTranscriptSnapshot", () => {
  async function started() {
    const h = makeDriver();
    const p = h.driver.start();
    h.fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await p;
    return h;
  }

  it("returns [] before any turn", async () => {
    const { driver } = await started();
    expect(await driver.getTranscriptSnapshot()).toEqual([]);
  });

  it("replays a completed turn's user + assistant text as a resumed-turn frame set", async () => {
    const { driver, fake } = await started();
    await driver.prompt("hi");
    fake.emit({ type: "assistant", message: { content: [{ type: "text", text: "hello" }] }, uuid: "u1", session_id: "sess-1" });
    await flush();
    fake.emit({ type: "result", subtype: "success", is_error: false, session_id: "sess-1", usage: { input_tokens: 1, output_tokens: 1 } });
    await flush();

    const snap = await driver.getTranscriptSnapshot();
    expect(snap.some((m) => m.type === "agent:turn-start")).toBe(true);
    expect(snap.some((m) => m.type === "agent:turn-end")).toBe(true);
    const added = snap.filter((m) => m.type === "agent:item-added").map((m) => (m as any).item);
    const userItem = added.find((i: any) => i.role === "user");
    const assistantItem = added.find((i: any) => i.role === "assistant");
    expect(userItem?.text).toBe("hi");
    expect(assistantItem?.text).toBe("hello");
  });

  it("a mid-turn snapshot carries the live turn under its live id, still open", async () => {
    const { driver, fake, sent } = await started();
    await driver.prompt("hi");
    fake.emit({ type: "assistant", message: { content: [{ type: "text", text: "partial" }] }, uuid: "u1", session_id: "sess-1" });
    await flush();
    const liveTurnId = (sent.find((m) => m.type === "agent:turn-start") as any).turnId;

    const snap = await driver.getTranscriptSnapshot();
    expect(snap.some((m) => m.type === "agent:turn-end")).toBe(false);
    expect(snap.every((m) => (m as any).turnId === liveTurnId)).toBe(true);
    const ids = snap.filter((m) => m.type === "agent:item-added").map((m) => (m as any).itemId);
    expect(ids).toEqual([`user:${liveTurnId}`, "msg:u1"]);
  });

  it("includes itemId-anchored usage for a live assistant message", async () => {
    const { driver, fake } = await started();
    await driver.prompt("hi");
    fake.emit({
      type: "assistant",
      uuid: "au-1",
      message: {
        id: "api-9",
        role: "assistant",
        usage: { input_tokens: 5, output_tokens: 50, cache_read_input_tokens: 100, cache_creation_input_tokens: 0 },
        content: [{ type: "text", text: "answer" }],
      },
    });
    fake.emit({ type: "result", subtype: "success", usage: { input_tokens: 5, output_tokens: 50 } });
    await flush();
    const snap = await driver.getTranscriptSnapshot();
    const frames = snap.filter((m: any) => m.type === "agent:usage") as any[];
    expect(frames.length).toBe(1);
    expect(frames[0].itemId).toBe("msg:au-1");
    expect(frames[0].last.outputTokens).toBe(50);
  });

  it("backfills from the on-disk transcript on a cold resume (empty in-memory history)", async () => {
    const calls: Array<[string, string]> = [];
    const readTranscript = async (cwd: string, id: string) => {
      calls.push([cwd, id]);
      return [
        { type: "user", message: { role: "user", content: "prior question" }, uuid: "d1" },
        { type: "assistant", message: { role: "assistant", content: [{ type: "text", text: "prior answer" }] }, uuid: "d2" },
      ];
    };
    const h = makeDriver({ cwd: "/proj", readTranscript });
    // Cold resume: start(resumeId) sets the disk anchor before any init/turn.
    await h.driver.start("sess-cold");

    const snap = await h.driver.getTranscriptSnapshot();
    // Read at start (resume-replay) and again for the pull snapshot — both for
    // the same (cwd, resumeId).
    expect(calls.length).toBeGreaterThanOrEqual(1);
    expect(calls.every((c) => c[0] === "/proj" && c[1] === "sess-cold")).toBe(true);
    const texts = snap.filter((m) => m.type === "agent:item-added").map((m) => (m as any).item.text);
    expect(texts).toContain("prior question");
    expect(texts).toContain("prior answer");
  });

  it("pushes on-disk history as a resumed turn during start(resumeId) (codex/opencode parity)", async () => {
    const readTranscript = async () => [
      { type: "user", message: { role: "user", content: "old q" }, uuid: "d1" },
      { type: "assistant", message: { role: "assistant", content: [{ type: "text", text: "old a" }] }, uuid: "d2" },
    ];
    const h = makeDriver({ cwd: "/proj", readTranscript });
    await h.driver.start("sess-cold");
    // Replay frames must be emitted onto the stream at start time — the app
    // renders resumed history from this push, not from a later snapshot pull.
    // They travel as ONE frame: sent per-item, a long transcript overruns the
    // relay's per-pair rate limit and the dropped tail takes agent:turn-end
    // with it, leaving the app rendering a turn that never closes.
    const replays = h.sent.filter((m) => m.type === "agent:transcript-replay");
    expect(replays.length).toBe(1);
    const frames = (replays[0] as any).frames as any[];
    const added = frames.filter((f) => f.type === "agent:item-added").map((f) => f.item);
    expect(frames.some((f) => f.type === "agent:turn-start")).toBe(true);
    expect(added.find((i: any) => i.role === "user")?.text).toBe("old q");
    expect(added.find((i: any) => i.role === "assistant")?.text).toBe("old a");
    expect(frames.some((f) => f.type === "agent:turn-end")).toBe(true);
    // Atomicity is the whole point: nothing about the replay may reach the wire
    // as a standalone frame that the relay could drop independently.
    expect(h.sent.some((m) => m.type === "agent:item-added")).toBe(false);
  });

  it("does not push a replay when starting fresh (no resumeId)", async () => {
    let called = 0;
    const readTranscript = async () => { called++; return []; };
    const h = makeDriver({ cwd: "/proj", readTranscript });
    await h.driver.start(); // no resumeId
    expect(called).toBe(0);
    expect(h.sent.some((m) => m.type === "agent:item-added")).toBe(false);
  });

  it("falls back to in-memory replay when the on-disk transcript is empty", async () => {
    const readTranscript = async () => [];
    const h = makeDriver({ cwd: "/proj", readTranscript });
    const p = h.driver.start();
    h.fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await p;
    await h.driver.prompt("live");
    h.fake.emit({ type: "assistant", message: { content: [{ type: "text", text: "reply" }] }, uuid: "u1", session_id: "sess-1" });
    await flush();
    h.fake.emit({ type: "result", subtype: "success", is_error: false, session_id: "sess-1" });
    await flush();

    const snap = await h.driver.getTranscriptSnapshot();
    const texts = snap.filter((m) => m.type === "agent:item-added").map((m) => (m as any).item.text);
    expect(texts).toContain("live");
    expect(texts).toContain("reply");
  });
});

describe("ClaudeDriver early context usage", () => {
  it("emits agent:usage from eager initialization before any prompt or system:init", async () => {
    const fake = makeFakeQuery({
      initializationResult: async () => ({ models: [{ value: "opus", displayName: "Opus" }] }),
      getContextUsage: async () => ({ totalTokens: 30000, maxTokens: 200000, rawMaxTokens: 200000, percentage: 15 }),
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    await flush();
    const frames = sent.filter((m: any) => m.type === "agent:usage") as any[];
    expect(frames.length).toBe(1);
    expect(frames[0].contextWindow).toBe(200000);
    expect(frames[0].last.totalTokens).toBe(30000);
    expect(frames[0].itemId).toBeUndefined();
  });

  it("refreshes eager context usage when system:init arrives", async () => {
    let request = 0;
    const fake = makeFakeQuery({
      getContextUsage: async () => ({
        totalTokens: request++ === 0 ? 10000 : 30000,
        maxTokens: 200000,
      }),
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    await flush();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", slash_commands: [] });
    await flush();
    await flush();

    const frames = sent.filter((m: any) => m.type === "agent:usage") as any[];
    expect(frames.length).toBe(2);
    expect(frames[0].last.totalTokens).toBe(10000);
    expect(frames[1].last.totalTokens).toBe(30000);
  });

  it("refreshes the context meter after a turn without touching the per-turn footer frame", async () => {
    const fake = makeFakeQuery({
      getContextUsage: async () => ({ totalTokens: 92000, maxTokens: 200000 }),
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    await flush();
    await driver.prompt("hi");
    fake.emit({ type: "result", subtype: "success", is_error: false, session_id: "sess-1",
      total_cost_usd: 0.5,
      usage: { input_tokens: 16, output_tokens: 803, cache_read_input_tokens: 461_300 },
      modelUsage: { "claude-opus-4-8": { contextWindow: 200_000 } } });
    await flush();
    await flush();
    const frames = sent.filter((m: any) => m.type === "agent:usage") as any[];
    const turn = frames.find((f) => f.turnId);
    expect(turn.last.totalTokens).toBe(819);
    expect(turn.last.cacheReadTokens).toBe(461_300);
    const meter = frames[frames.length - 1];
    expect(meter.turnId).toBeUndefined();
    expect(meter.last.totalTokens).toBe(92000);
    expect(meter.contextWindow).toBe(200000);
    expect(meter.total.costUsd).toBe(0.5);
  });

  it("fail-soft: a rejecting getContextUsage emits nothing and does not crash", async () => {
    const fake = makeFakeQuery({ getContextUsage: async () => { throw new Error("not supported"); } });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", slash_commands: [] });
    await flush();
    await flush();
    expect(sent.filter((m: any) => m.type === "agent:usage").length).toBe(0);
  });

  it("fail-soft: a query without getContextUsage emits nothing", async () => {
    const { driver, sent, fake } = makeDriver();
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", slash_commands: [] });
    await flush();
    await flush();
    expect(sent.filter((m: any) => m.type === "agent:usage").length).toBe(0);
  });

  it("keeps the newest context response when re-init requests resolve out of order", async () => {
    const pending: Array<(value: any) => void> = [];
    const fake = makeFakeQuery({
      getContextUsage: () => new Promise((resolve) => pending.push(resolve)),
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    await flush();
    expect(pending.length).toBe(1); // eager initializationResult request
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", slash_commands: [] });
    await flush();
    await flush();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", slash_commands: [] });
    await flush();
    await flush();
    expect(pending.length).toBe(3);

    pending[2]({ totalTokens: 10000, maxTokens: 200000 });
    await flush();
    pending[1]({ totalTokens: 50000, maxTokens: 200000 });
    pending[0]({ totalTokens: 90000, maxTokens: 200000 });
    await flush();

    const frames = sent.filter((m: any) => m.type === "agent:usage") as any[];
    expect(frames.length).toBe(1);
    expect(frames[0].last.totalTokens).toBe(10000);
  });

  it("does not emit when a pending context request resolves after dispose", async () => {
    let resolveContext!: (value: any) => void;
    const fake = makeFakeQuery({
      getContextUsage: () => new Promise((resolve) => { resolveContext = resolve; }),
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    await flush();
    await flush();

    await driver.dispose();
    resolveContext({ totalTokens: 30000, maxTokens: 200000 });
    await flush();

    expect(sent.filter((m: any) => m.type === "agent:usage").length).toBe(0);
  });
});

describe("ClaudeDriver compaction", () => {
  async function started() {
    const h = makeDriver();
    const p = h.driver.start();
    h.fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await p;
    return h;
  }

  it("tolerates status + compact_boundary + a mid-stream re-init + a plain-text synthetic user chunk without erroring", async () => {
    const { driver, sent, fake, sessionIds } = await started();
    await driver.prompt("hi");
    fake.emit({ type: "assistant", message: { content: [{ type: "text", text: "hello" }] }, uuid: "u1", session_id: "sess-1" });
    await flush();
    await driver.compact();

    fake.emit({ type: "system", subtype: "status", status: "compacting", session_id: "sess-1" });
    await flush();
    fake.emit({ type: "system", subtype: "status", status: null, compact_result: "success", session_id: "sess-1" });
    await flush();
    // Mid-stream re-init on the SAME session id (probe-verified behavior).
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await flush();
    fake.emit({
      type: "system", subtype: "compact_boundary", session_id: "sess-1", uuid: "cb1",
      compact_metadata: { trigger: "manual", pre_tokens: 30243, post_tokens: 3071, duration_ms: 18394 },
    });
    await flush();
    // Post-compaction synthetic user chunk: plain text, not tool_result blocks.
    fake.emit({ type: "user", message: { role: "user", content: "This session is being continued from a previous conversation..." }, session_id: "sess-1" });
    await flush();

    expect(sent.some((m) => m.type === "agent:error")).toBe(false);
    // Only the compaction item frame should have come out of this sequence
    // (plus whatever the initial "hi"/"hello" turn produced) — no bogus items
    // from the status/plain-text-user chunks.
    const addedKinds = sent.filter((m) => m.type === "agent:item-added").map((m) => (m as any).item.kind);
    expect(addedKinds).toContain("compaction");
    expect(addedKinds.every((k) => k === "message" || k === "compaction")).toBe(true);
    // Re-init reported the same session id — not a double/different persist.
    expect(sessionIds.filter((id) => id === "sess-1").length).toBeGreaterThanOrEqual(1);
    expect(sessionIds.every((id) => id === "sess-1")).toBe(true);
  });

  it("beginCompaction finishes on the command's result chunk, not at the boundary marker", async () => {
    const { driver, fake } = await started();
    const { finished } = driver.beginCompaction();
    let done = false;
    void finished.then(() => { done = true; });
    fake.emit({ type: "system", subtype: "compact_boundary", session_id: "sess-1", uuid: "cb1", compact_metadata: { trigger: "manual", post_tokens: 100 } });
    await flush();
    expect(done).toBe(false);
    fake.emit({ type: "result", subtype: "success", session_id: "sess-1" });
    await finished;
    expect(done).toBe(true);
  });

  it("beginCompaction rejects when the CLI reports the compaction failed", async () => {
    const { driver, fake } = await started();
    const { finished } = driver.beginCompaction();
    fake.emit({ type: "system", subtype: "status", status: null, compact_result: "failed", compact_error: "Not enough messages", session_id: "sess-1" });
    fake.emit({ type: "result", subtype: "success", session_id: "sess-1" });
    await expect(finished).rejects.toThrow("Not enough messages");
  });

  it("does not log a resume mismatch again on the mid-stream re-init after compaction", async () => {
    const h = makeDriver();
    const p = h.driver.start("old-sess");
    h.fake.emit({ type: "system", subtype: "init", session_id: "new-sess", model: "m", slash_commands: [], skills: [] });
    await p;
    await flush();
    // A second init (e.g. post-compaction) reporting a DIFFERENT id than the
    // original resumeRequested must not re-trigger mismatch handling — the
    // check only applies to the first init after start(resumeId).
    h.fake.emit({ type: "system", subtype: "init", session_id: "yet-another-sess", model: "m", slash_commands: [], skills: [] });
    await flush();
    expect(h.sessionIds).toEqual(["new-sess", "yet-another-sess"]);
  });
});

// The driver applies picks fire-and-forget and the host turns any unhandled
// rejection into a full shutdown (index.ts), so the rollback path itself must be
// total — including when the transport write inside it fails.
describe("ClaudeDriver pick rollback", () => {
  // `failWrite` decides, per agent:capabilities frame (n = 1-based), whether the
  // transport write throws — letting each test fail only the frame it cares about.
  function makeDriverWithWrites(
    fake: ReturnType<typeof makeFakeQuery>,
    failWrite: (n: number) => boolean,
  ) {
    const controller: PromptStreamController = { push: () => {}, end: () => {}, isEnded: () => false };
    let n = 0;
    return new ClaudeDriver({
      sessionId: "s1",
      sendMessage: (m) => { if (m.type === "agent:capabilities" && failWrite(++n)) throw new Error("transport closed"); },
      spawn: (_args) => ({ query: fake.q, controller }),
    });
  }

  async function withUnhandledWatch(fn: () => Promise<void>): Promise<unknown[]> {
    const unhandled: unknown[] = [];
    const onUnhandled = (e: unknown) => unhandled.push(e);
    process.on("unhandledRejection", onUnhandled);
    try { await fn(); } finally { process.off("unhandledRejection", onUnhandled); }
    return unhandled;
  }

  it("survives a transport write that fails while rolling a rejected pick back", async () => {
    const fake = makeFakeQuery({
      initializationResult: async () => ({ models: [{ value: "opus", displayName: "Opus" }] }),
      setPermissionMode: async () => { throw new Error("auto mode unavailable for this model"); },
    });
    // Only the rollback's re-emit fails. setConfig's own optimistic emit is
    // synchronous and surfaces through the manager as agent:error, not a crash.
    let failNow = false;
    const driver = makeDriverWithWrites(fake, () => failNow);
    await driver.start();
    await flush();
    const unhandled = await withUnhandledWatch(async () => {
      driver.setConfig("mode", "auto");
      failNow = true;
      await flush(); await flush();
    });
    expect(unhandled).toEqual([]);
  });

  it("survives a transport write that fails in the discovery tail", async () => {
    const fake = makeFakeQuery({ initializationResult: async () => ({ models: [{ value: "opus", displayName: "Opus" }] }) });
    // start()'s early "loading" frame must still land; the later one is the tail's.
    const driver = makeDriverWithWrites(fake, (n) => n > 1);
    const unhandled = await withUnhandledWatch(async () => {
      await driver.start();
      await flush(); await flush();
    });
    expect(unhandled).toEqual([]);
  });

  it("does not let a stale rejection clobber a newer pick the CLI accepted", async () => {
    let rejectAuto!: (e: unknown) => void;
    const fake = makeFakeQuery({
      initializationResult: async () => ({ models: [{ value: "opus", displayName: "Opus" }] }),
      setPermissionMode: (m) =>
        m === "auto" ? new Promise<void>((_res, rej) => { rejectAuto = rej; }) : Promise.resolve(),
    });
    const { driver, sent } = makeDriver({ fake });
    await driver.start();
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", permissionMode: "default", slash_commands: [], skills: [] });
    await flush();
    driver.setConfig("mode", "auto");  // in flight, will be rejected
    driver.setConfig("mode", "plan");  // accepted while auto is still pending
    await flush();
    rejectAuto(new Error("auto mode unavailable for this model"));
    await flush(); await flush();
    const last = sent.filter((m) => m.type === "agent:capabilities").at(-1);
    expect(last?.type === "agent:capabilities" && last.currentModeId).toBe("plan");
  });
});

describe("ClaudeDriver rate-limit snapshot", () => {
  // The CLI emits rate_limit_event with `rate_limit_info.resetsAt` in epoch
  // SECONDS (verified in the 2.1.220 binary: `new Date(e*1000)`), separately
  // from the failing result chunk — hence the cache.
  async function started() {
    const h = makeDriver();
    const p = h.driver.start();
    h.fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-opus-4-8", slash_commands: [], skills: [] });
    await p;
    return h;
  }

  function failedResult() {
    return { type: "result", subtype: "error_during_execution", is_error: true, session_id: "sess-1",
      errors: ["Claude usage limit reached"], duration_ms: 10, num_turns: 1 };
  }

  function lastTurnEnd(sent: AbMessage[]) {
    const end = sent.findLast((m) => m.type === "agent:turn-end");
    return end?.type === "agent:turn-end" ? end : undefined;
  }

  it("classifies a failed turn as rate_limited with a positive retryAfterMs", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    const resetsAtSec = Math.floor(Date.now() / 1000) + 600;
    fake.emit({ type: "rate_limit_event", session_id: "sess-1", uuid: "u1",
      rate_limit_info: { status: "rejected", resetsAt: resetsAtSec, rateLimitType: "five_hour" } });
    await flush();
    fake.emit(failedResult());
    await flush();
    const end = lastTurnEnd(sent);
    expect(end?.stopReason).toBe("error");
    expect(end?.error?.category).toBe("rate_limited");
    expect(end?.error?.retryable).toBe(true);
    expect(end?.error?.retryAfterMs).toBeGreaterThan(0);
    expect(end?.error?.retryAfterMs).toBeLessThanOrEqual(600_000);
  });

  it("reports the limit with no retryAfterMs when the event carried no reset time", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit({ type: "rate_limit_event", session_id: "sess-1", uuid: "u1",
      rate_limit_info: { status: "rejected" } });
    await flush();
    fake.emit(failedResult());
    await flush();
    const end = lastTurnEnd(sent);
    expect(end?.error?.category).toBe("rate_limited");
    expect(end?.error?.retryAfterMs).toBeUndefined();
  });

  it("leaves a failure unclassified when no limit was reported", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit(failedResult());
    await flush();
    expect(lastTurnEnd(sent)?.error?.category).toBe("unknown");
  });

  it("ignores a status that is not a rejection", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit({ type: "rate_limit_event", session_id: "sess-1", uuid: "u1",
      rate_limit_info: { status: "allowed_warning", resetsAt: Math.floor(Date.now() / 1000) + 600 } });
    await flush();
    fake.emit(failedResult());
    await flush();
    expect(lastTurnEnd(sent)?.error?.category).toBe("unknown");
  });

  it("forgets a limit whose window has already closed", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    // A rejection whose reset time is in the past: the window it describes is
    // over, so a later failure is some other problem. Classifying it as a limit
    // would hand the handler a wake time already gone.
    fake.emit({ type: "rate_limit_event", session_id: "sess-1", uuid: "u1",
      rate_limit_info: { status: "rejected", resetsAt: Math.floor(Date.now() / 1000) - 60 } });
    await flush();
    fake.emit(failedResult());
    await flush();
    expect(lastTurnEnd(sent)?.error?.category).toBe("unknown");
  });

  it("forgets an undated limit once its assumed window has passed", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit({ type: "rate_limit_event", session_id: "sess-1", uuid: "u1",
      rate_limit_info: { status: "rejected" } });
    await flush();
    // A rejection naming no reset time has no window of its own to expire, and
    // the only other reset — a turn that ends cleanly — never comes to a session
    // stuck failing. Without an assumed window every later failure, including a
    // dead backend, would report as a retryable limit forever.
    setSystemTime(new Date(Date.now() + 31 * 60_000));
    try {
      fake.emit(failedResult());
      await flush();
    } finally {
      setSystemTime();
    }
    expect(lastTurnEnd(sent)?.error?.category).toBe("unknown");
  });

  it("forgets the limit once a turn succeeds", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit({ type: "rate_limit_event", session_id: "sess-1", uuid: "u1",
      rate_limit_info: { status: "rejected", resetsAt: Math.floor(Date.now() / 1000) + 600 } });
    await flush();
    fake.emit({ type: "result", subtype: "success", is_error: false, session_id: "sess-1", duration_ms: 5, num_turns: 1 });
    await flush();
    await driver.prompt("again");
    fake.emit(failedResult());
    await flush();
    expect(lastTurnEnd(sent)?.error?.category).toBe("unknown");
  });

  describe("turn failure categories", () => {
    const authFailed = { type: "assistant", uuid: "a1", session_id: "sess-1", parent_tool_use_id: null,
      error: "authentication_failed", message: { role: "assistant", content: [] } };
    const failedSuccess = () => ({ type: "result", subtype: "success", is_error: true, session_id: "sess-1",
      result: "Please run /login", duration_ms: 10, num_turns: 1 });

    it("labels a turn auth from the assistant error tag, and clears the tag for the next turn", async () => {
      const { driver, sent, fake } = await started();
      await driver.prompt("hi");
      fake.emit(authFailed);
      await flush();
      fake.emit(failedSuccess());
      await flush();
      expect(lastTurnEnd(sent)?.error?.category).toBe("auth");
      expect(lastTurnEnd(sent)?.error?.message).toBe("Please run /login");

      await driver.prompt("again");
      fake.emit(failedSuccess());
      await flush();
      expect(lastTurnEnd(sent)?.error?.category).toBe("unknown");
    });

    it("ignores an error tag from a subagent", async () => {
      const { driver, sent, fake } = await started();
      await driver.prompt("hi");
      fake.emit({ ...authFailed, parent_tool_use_id: "toolu_sub" });
      await flush();
      fake.emit(failedSuccess());
      await flush();
      expect(lastTurnEnd(sent)?.error?.category).toBe("unknown");
    });
  });

  it("classifies a mid-turn stream death during a limit window as rate_limited", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit({ type: "rate_limit_event", session_id: "sess-1", uuid: "u1",
      rate_limit_info: { status: "rejected", resetsAt: Math.floor(Date.now() / 1000) + 600 } });
    await flush();
    fake.fail(new Error("boom"));
    await flush();
    const end = lastTurnEnd(sent);
    expect(end?.stopReason).toBe("error");
    expect(end?.error?.category).toBe("rate_limited");
  });
});

describe("ClaudeDriver background tasks", () => {
  // Boots a session with one backgrounded Bash: assistant tool_use, then the
  // task_started system message. Callers append the stub tool_result / turn
  // result / notification per scenario.
  async function withBackgroundedBash() {
    const made = makeDriver();
    await made.driver.start();
    await made.driver.prompt("run the dev server");
    made.fake.emit({ type: "assistant", uuid: "u1", message: { content: [
      { type: "tool_use", id: "tu1", name: "Bash", input: { command: "bun dev", run_in_background: true } },
    ] } });
    made.fake.emit({ type: "system", subtype: "task_started", task_id: "task-1",
      tool_use_id: "tu1", description: "bun dev", task_type: "shell" });
    await flush();
    return made;
  }

  const lastTasksFrame = (sent: AbMessage[]) =>
    sent.filter((m) => m.type === "agent:background-tasks").at(-1) as any;
  const lastItemFrame = (sent: AbMessage[], itemId: string) =>
    sent.filter((m: any) => (m.type === "agent:item-added" || m.type === "agent:item-updated") && m.itemId === itemId).at(-1) as any;

  it("task_started emits the task list and keeps the tool item running", async () => {
    const { sent } = await withBackgroundedBash();
    const frame = lastTasksFrame(sent);
    expect(frame.tasks).toHaveLength(1);
    expect(frame.tasks[0].taskId).toBe("task-1");
    expect(frame.tasks[0].kind).toBe("shell");
    expect(frame.tasks[0].title).toBe("bun dev");
    // itemId is the only item↔task link; it is what badges the row as "bg".
    expect(frame.tasks[0].itemId).toBe("tool:tu1");
    expect(lastItemFrame(sent, "tool:tu1").item.status).toBe("running");
  });

  it("keeps the item running when the stub tool_result lands after task_started", async () => {
    const { sent, fake } = await withBackgroundedBash();
    fake.emit({ type: "user", message: { content: [
      { type: "tool_result", tool_use_id: "tu1", content: "running in the background" },
    ] } });
    await flush();
    expect(lastItemFrame(sent, "tool:tu1").item.status).toBe("running");
  });

  it("re-marks the item running when the stub result precedes task_started", async () => {
    const { driver, sent, fake } = makeDriver();
    await driver.start();
    await driver.prompt("go");
    fake.emit({ type: "assistant", uuid: "u1", message: { content: [
      { type: "tool_use", id: "tu1", name: "Bash", input: { command: "bun dev", run_in_background: true } },
    ] } });
    fake.emit({ type: "user", message: { content: [
      { type: "tool_result", tool_use_id: "tu1", content: "running in the background" },
    ] } });
    fake.emit({ type: "system", subtype: "task_started", task_id: "task-1",
      tool_use_id: "tu1", description: "bun dev", task_type: "shell" });
    await flush();
    const last = lastItemFrame(sent, "tool:tu1");
    expect(last.item.status).toBe("running");
    expect(lastTasksFrame(sent).tasks[0].itemId).toBe("tool:tu1");
  });

  it("task_notification settles the item on its ORIGINAL turn even after turn end", async () => {
    const { sent, fake } = await withBackgroundedBash();
    fake.emit({ type: "user", message: { content: [
      { type: "tool_result", tool_use_id: "tu1", content: "running in the background" },
    ] } });
    fake.emit({ type: "result", usage: { input_tokens: 1, output_tokens: 1 } }); // turn ends, caches clear
    fake.emit({ type: "system", subtype: "task_notification", task_id: "task-1",
      tool_use_id: "tu1", status: "completed", output_file: "/tmp/out.txt", summary: "exited 0" });
    await flush();
    expect(lastTasksFrame(sent).tasks).toHaveLength(0);
    const last = lastItemFrame(sent, "tool:tu1");
    expect(last.item.status).toBe("completed");
    expect(last.item.title).toBe("Bash");   // snapshot survived the turn-end cache clear
    expect(last.turnId).toBe("turn-0");     // original turn, not the (absent) active one
  });

  it("appends the summary to the item's existing terminal output, in place", async () => {
    const { sent, fake } = await withBackgroundedBash();
    fake.emit({ type: "user", message: { content: [
      { type: "tool_result", tool_use_id: "tu1", content: "listening on :3000" },
    ] } });
    fake.emit({ type: "system", subtype: "task_notification", task_id: "task-1",
      tool_use_id: "tu1", status: "completed", output_file: "/tmp/out.txt", summary: "exited 0" });
    await flush();
    const content = lastItemFrame(sent, "tool:tu1").item.content as any[];
    expect(content).toHaveLength(1);
    expect(content[0].data).toBe("listening on :3000\nexited 0");
  });

  it("a failed task settles the item as error", async () => {
    const { sent, fake } = await withBackgroundedBash();
    fake.emit({ type: "system", subtype: "task_notification", task_id: "task-1",
      tool_use_id: "tu1", status: "failed", output_file: "/tmp/out.txt", summary: "exited 1" });
    await flush();
    expect(lastItemFrame(sent, "tool:tu1").item.status).toBe("error");
    expect(lastTasksFrame(sent).tasks).toHaveLength(0);
  });

  it("a task_updated message with status \"killed\" settles the item as cancelled and drops it from the list", async () => {
    const { sent, fake } = await withBackgroundedBash();
    fake.emit({ type: "system", subtype: "task_updated", task_id: "task-1",
      patch: { status: "killed" } });
    await flush();
    expect(lastItemFrame(sent, "tool:tu1").item.status).toBe("cancelled");
    expect(lastTasksFrame(sent).tasks).toHaveLength(0);
  });

  // What pressing the stop button actually looks like on the wire: one kill in
  // the CLI emits the task_updated patch (status "killed") and THEN the
  // task_notification carrying the summary (a killed task notifies as
  // "stopped"). Always that order — so the patch must not settle the item as
  // an error, and must leave the summary that follows recoverable.
  it("a user stop settles the item as cancelled and still attaches the summary that follows", async () => {
    const { driver, sent, fake } = await withBackgroundedBash();
    await driver.stopTask("task-1");
    fake.emit({ type: "system", subtype: "task_updated", task_id: "task-1",
      patch: { status: "killed" } });
    await flush();
    const tasksFramesBefore = sent.filter((m) => m.type === "agent:background-tasks").length;

    fake.emit({ type: "system", subtype: "task_notification", task_id: "task-1",
      tool_use_id: "tu1", status: "stopped", output_file: "/tmp/out.txt", summary: "stopped by user" });
    await flush();

    const last = lastItemFrame(sent, "tool:tu1");
    expect(last.item.status).toBe("cancelled");
    expect((last.item.content as any[])[0].data).toBe("stopped by user");
    // Recovering the summary must not resurrect the task in the advertised list.
    expect(sent.filter((m) => m.type === "agent:background-tasks")).toHaveLength(tasksFramesBefore);
    expect(lastTasksFrame(sent).tasks).toHaveLength(0);
  });

  it("a task_updated message with only patch.description updates the advertised title without settling", async () => {
    const { sent, fake } = await withBackgroundedBash();
    fake.emit({ type: "system", subtype: "task_updated", task_id: "task-1",
      patch: { description: "bun dev (still building)" } });
    await flush();
    const frame = lastTasksFrame(sent);
    expect(frame.tasks).toHaveLength(1);
    expect(frame.tasks[0].taskId).toBe("task-1");
    expect(frame.tasks[0].title).toBe("bun dev (still building)");
    expect(lastItemFrame(sent, "tool:tu1").item.status).toBe("running");
  });

  it("advertises a non-terminal patch status instead of always reporting running", async () => {
    const { sent, fake } = await withBackgroundedBash();
    expect(lastTasksFrame(sent).tasks[0].status).toBe("running");
    fake.emit({ type: "system", subtype: "task_updated", task_id: "task-1",
      patch: { status: "paused" } });
    await flush();
    const frame = lastTasksFrame(sent);
    expect(frame.tasks).toHaveLength(1);
    expect(frame.tasks[0].status).toBe("paused");
    // A pause is not a settle — the transcript row stays running.
    expect(lastItemFrame(sent, "tool:tu1").item.status).toBe("running");
  });

  it("skip_transcript tasks are never advertised", async () => {
    const { driver, sent, fake } = makeDriver();
    await driver.start();
    fake.emit({ type: "system", subtype: "task_started", task_id: "task-x",
      description: "housekeeping", skip_transcript: true });
    await flush();
    expect(sent.filter((m) => m.type === "agent:background-tasks")).toHaveLength(0);
  });

  it("stopTask delegates to Query.stopTask", async () => {
    const { driver, fake } = makeDriver();
    await driver.start();
    await driver.stopTask("task-9");
    expect(fake.control.stopTask).toEqual(["task-9"]);
  });

  it("dispose() best-effort stops live tasks and clears the advertised list", async () => {
    const { driver, sent, fake } = await withBackgroundedBash();
    fake.finish();
    await driver.dispose();
    expect(fake.control.stopTask).toEqual(["task-1"]);
    expect(lastTasksFrame(sent).tasks).toHaveLength(0);
  });

  it("a task_notification arriving after a task_updated-completed settle still attaches its summary", async () => {
    const { sent, fake } = await withBackgroundedBash();
    fake.emit({ type: "system", subtype: "task_updated", task_id: "task-1",
      patch: { status: "completed" } });
    await flush();
    // Settled already, with no summary yet — the race this test covers.
    expect(lastItemFrame(sent, "tool:tu1").item.status).toBe("completed");
    expect(lastTasksFrame(sent).tasks).toHaveLength(0);
    const itemFramesBefore = sent.filter((m: any) => (m.type === "agent:item-added" || m.type === "agent:item-updated") && m.itemId === "tool:tu1").length;
    const tasksFramesBefore = sent.filter((m) => m.type === "agent:background-tasks").length;

    fake.emit({ type: "system", subtype: "task_notification", task_id: "task-1",
      tool_use_id: "tu1", status: "completed", output_file: "/tmp/out.txt", summary: "exited 0" });
    await flush();

    const itemFrames = sent.filter((m: any) => (m.type === "agent:item-added" || m.type === "agent:item-updated") && m.itemId === "tool:tu1");
    expect(itemFrames).toHaveLength(itemFramesBefore + 1);
    const last = lastItemFrame(sent, "tool:tu1");
    expect(last.item.status).toBe("completed");
    expect((last.item.content as any[])[0].data).toBe("exited 0");
    // Recovering the summary must not resurrect the task in the advertised list.
    expect(sent.filter((m) => m.type === "agent:background-tasks")).toHaveLength(tasksFramesBefore);
    expect(lastTasksFrame(sent).tasks).toHaveLength(0);
  });

  it("a second task_notification for a task already recovered via the late-summary path is a no-op", async () => {
    const { sent, fake } = await withBackgroundedBash();
    fake.emit({ type: "system", subtype: "task_updated", task_id: "task-1",
      patch: { status: "completed" } });
    fake.emit({ type: "system", subtype: "task_notification", task_id: "task-1",
      tool_use_id: "tu1", status: "completed", output_file: "/tmp/out.txt", summary: "exited 0" });
    await flush();

    const itemFramesBefore = sent.filter((m: any) => (m.type === "agent:item-added" || m.type === "agent:item-updated") && m.itemId === "tool:tu1").length;
    const tasksFramesBefore = sent.filter((m) => m.type === "agent:background-tasks").length;

    fake.emit({ type: "system", subtype: "task_notification", task_id: "task-1",
      tool_use_id: "tu1", status: "completed", output_file: "/tmp/out.txt", summary: "exited 0 again" });
    await flush();

    expect(sent.filter((m: any) => (m.type === "agent:item-added" || m.type === "agent:item-updated") && m.itemId === "tool:tu1")).toHaveLength(itemFramesBefore);
    expect(sent.filter((m) => m.type === "agent:background-tasks")).toHaveLength(tasksFramesBefore);
    expect((lastItemFrame(sent, "tool:tu1").item.content as any[])[0].data).toBe("exited 0"); // not overwritten by the second summary
  });

  it("recentlySettled is bounded — a late notification for a task evicted past the cap is a no-op", async () => {
    const { driver, fake, sent } = makeDriver();
    await driver.start();
    await driver.prompt("go");
    const CAP = 20;
    for (let i = 0; i <= CAP; i++) {
      fake.emit({ type: "assistant", uuid: `u${i}`, message: { content: [
        { type: "tool_use", id: `tu${i}`, name: "Bash", input: { command: "x", run_in_background: true } },
      ] } });
      fake.emit({ type: "system", subtype: "task_started", task_id: `task-${i}`,
        tool_use_id: `tu${i}`, description: "x", task_type: "shell" });
      fake.emit({ type: "system", subtype: "task_updated", task_id: `task-${i}`,
        patch: { status: "completed" } });
    }
    await flush();

    // task-0 was the first settle stashed — pushed out once the CAP+1'th
    // (task-20) settle landed, so its late notification recovers nothing.
    const tu0FramesBefore = sent.filter((m: any) => (m.type === "agent:item-added" || m.type === "agent:item-updated") && m.itemId === "tool:tu0").length;
    fake.emit({ type: "system", subtype: "task_notification", task_id: "task-0",
      tool_use_id: "tu0", status: "completed", output_file: "/tmp/out.txt", summary: "late" });
    await flush();
    expect(sent.filter((m: any) => (m.type === "agent:item-added" || m.type === "agent:item-updated") && m.itemId === "tool:tu0")).toHaveLength(tu0FramesBefore);

    // The most recently settled task is still within the cap and recoverable.
    fake.emit({ type: "system", subtype: "task_notification", task_id: `task-${CAP}`,
      tool_use_id: `tu${CAP}`, status: "completed", output_file: "/tmp/out.txt", summary: "recovered" });
    await flush();
    expect((lastItemFrame(sent, `tool:tu${CAP}`).item.content as any[])[0].data).toBe("recovered");
  });
});

// Chunk order as CLI 2.1.358 sends it when background work finishes.
describe("ClaudeDriver turns Claude starts itself", () => {
  const text = (uuid: string, t: string, parent?: string) =>
    ({ type: "assistant", uuid, parent_tool_use_id: parent ?? null, message: { content: [{ type: "text", text: t }] } });
  const call = (uuid: string, id: string, name: string, input: object, parent?: string) =>
    ({ type: "assistant", uuid, parent_tool_use_id: parent ?? null, message: { content: [{ type: "tool_use", id, name, input }] } });
  const toolResult = (id: string, content: string, parent?: string) =>
    ({ type: "user", parent_tool_use_id: parent ?? null, message: { content: [{ type: "tool_result", tool_use_id: id, content }] } });
  const result = (kind: string) =>
    ({ type: "result", subtype: "success", is_error: false, origin: { kind }, usage: { input_tokens: 1, output_tokens: 1 } });
  const settled = { type: "system", subtype: "task_notification", task_id: "task-1", tool_use_id: "tu1", status: "completed", summary: "exited 0" };

  /** A prompted turn that launched a background task and ended. */
  async function waiting(tool: "Bash" | "Agent", opts?: Parameters<typeof makeDriver>[0]) {
    const made = makeDriver(opts);
    await made.driver.start();
    made.fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await made.driver.prompt("run the tests");
    made.fake.emit(call("u1", "tu1", tool, { run_in_background: true }));
    made.fake.emit({ type: "system", subtype: "task_started", task_id: "task-1", tool_use_id: "tu1", description: "tests" });
    made.fake.emit(toolResult("tu1", "started"));
    made.fake.emit(text("u2", "waiting"));
    made.fake.emit(result("human"));
    await flush();
    return made;
  }
  const turnFrames = (sent: AbMessage[]) => sent
    .filter((m) => m.type === "agent:turn-start" || m.type === "agent:turn-end")
    .map((m) => [m.type.slice("agent:turn-".length), (m as any).turnId]);
  const turnsOf = (sent: AbMessage[], itemId: string) => [...new Set(sent
    .filter((m: any) => (m.type === "agent:item-added" || m.type === "agent:item-updated") && m.itemId === itemId)
    .map((m: any) => m.turnId))];

  it("opens and ends a turn of its own, holding its items", async () => {
    const { driver, sent, fake } = await waiting("Bash");
    fake.emit(settled);
    fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
    await flush();
    expect(driver.liveTurnId()).toBeNull();
    fake.emit(text("u3", "all tests pass"));
    await flush();
    expect(driver.liveTurnId()).toBe("turn-1");
    fake.emit(result("task-notification"));
    await flush();
    expect(turnFrames(sent)).toEqual([["start", "turn-0"], ["end", "turn-0"], ["start", "turn-1"], ["end", "turn-1"]]);
    expect(turnsOf(sent, "msg:u3")).toEqual(["turn-1"]);
    expect(turnsOf(sent, "tool:tu1")).toEqual(["turn-0"]);
    expect(driver.liveTurnId()).toBeNull();
  });

  it("can be stopped like any other turn", async () => {
    const { driver, sent, fake } = await waiting("Bash");
    fake.emit(text("u3", "looking"));
    await flush();
    expect(await driver.cancel("turn-1")).toBe(true);
    expect(fake.control.interrupt).toBe(1);
    fake.emit(result("task-notification"));
    await flush();
    expect(sent.filter((m) => m.type === "agent:turn-end").at(-1)).toMatchObject({ turnId: "turn-1", stopReason: "cancelled" });
  });

  it("keeps a background subagent's steps in the turn that launched it, opening none", async () => {
    const { driver, sent, fake } = await waiting("Agent");
    fake.emit(call("s1", "sub1", "Bash", { command: "echo hi" }, "tu1"));
    await flush();
    expect(driver.liveTurnId()).toBeNull();
    // Another turn runs and ends while the subagent's call is still open.
    await driver.prompt("anything else?");
    fake.emit(text("u4", "no"));
    fake.emit(result("human"));
    fake.emit(toolResult("sub1", "hi", "tu1"));
    fake.emit(text("s2", "hi", "tu1"));
    await flush();
    expect(turnFrames(sent)).toEqual([["start", "turn-0"], ["end", "turn-0"], ["start", "turn-1"], ["end", "turn-1"]]);
    expect(turnsOf(sent, "tool:sub1")).toEqual(["turn-0"]);
    expect(turnsOf(sent, "msg:s2")).toEqual(["turn-0"]);
    const last = sent.filter((m: any) => m.itemId === "tool:sub1").at(-1) as any;
    expect(last.item).toMatchObject({ title: "Bash", status: "completed" });
  });

  it("a failed /compact answers without opening a turn, and the next self-started turn still opens", async () => {
    const { driver, sent, fake } = await waiting("Bash");
    const { finished } = driver.beginCompaction();
    fake.emit(text("c1", "Error: No messages to compact"));
    fake.emit(result("human"));
    await finished;
    expect(turnFrames(sent)).toEqual([["start", "turn-0"], ["end", "turn-0"]]);
    expect(turnsOf(sent, "msg:c1")).toEqual(["turn-0"]);
    fake.emit(text("u3", "done"));
    await flush();
    expect(driver.liveTurnId()).toBe("turn-1");
  });

  it("a snapshot carries it as a turn of its own: live while it runs, ended after", async () => {
    const disk = [
      { type: "user", uuid: "p1", message: { role: "user", content: "run the tests" } },
      { type: "assistant", uuid: "u2", message: { content: [{ type: "text", text: "waiting" }] } },
      { type: "user", uuid: "n1", message: { role: "user", content: "" } },
    ];
    const { driver, fake } = await waiting("Bash", { cwd: "/repo", readTranscript: () => disk });
    fake.emit(text("u3", "first"));
    await flush();
    const shape = (frames: AbMessage[]) => frames
      .filter((m) => m.type !== "agent:usage")
      .map((m: any) => [m.type.slice("agent:".length), m.turnId, ...(m.itemId ? [m.itemId] : [])]);
    const earlier = [
      ["turn-start", "resumed:0"], ["item-added", "resumed:0", "umsg:p1"], ["item-added", "resumed:0", "msg:u2"], ["turn-end", "resumed:0"],
    ];
    // Not on disk yet: the finished turn before it keeps its own identity.
    expect(shape(await driver.getTranscriptSnapshot())).toEqual(earlier);
    disk.push({ type: "assistant", uuid: "u3", message: { content: [{ type: "text", text: "first" }] } });
    expect(shape(await driver.getTranscriptSnapshot())).toEqual([...earlier, ["turn-start", "turn-1"], ["item-added", "turn-1", "msg:u3"]]);
    fake.emit(result("task-notification"));
    await flush();
    expect(shape(await driver.getTranscriptSnapshot())).toEqual([
      ...earlier, ["turn-start", "resumed:1"], ["item-added", "resumed:1", "msg:u3"], ["turn-end", "resumed:1"],
    ]);
  });

  it("ending does not refuse what a background subagent is still asking", async () => {
    const { driver, sent, fake } = await waiting("Agent");
    fake.emit(call("s1", "sub1", "Bash", { command: "rm x" }, "tu1"));
    await flush();
    const cut = (driver as any).makeCanUseTool();
    let decided: any;
    const ask = (toolUseID: string) => cut("Bash", { command: "rm x" }, { toolUseID, requestId: toolUseID });
    void ask("sub1").then((d: any) => { decided = d; });
    const open = () => driver.liveFrames().filter((m) => m.type === "agent:permission-request") as any[];
    fake.emit(text("u3", "the other task is done"));
    fake.emit(result("task-notification"));
    await flush();
    expect(decided).toBeUndefined();
    // Asked again after the turn end, which drops open requests everywhere else.
    expect(open()).toHaveLength(1);
    expect(open()[0]).toMatchObject({ itemId: "tool:sub1", command: "rm x" });
    expect(sent.lastIndexOf(open()[0])).toBeGreaterThan(sent.findLastIndex((m) => m.type === "agent:turn-end"));
    driver.resolvePermission(open()[0].permissionId, "once");
    await flush();
    expect(decided).toEqual({ behavior: "allow", updatedInput: { command: "rm x" } });

    // Stopping the turn stops the subagent as well, so nothing waits on its request.
    const stopped = ask("sub1");
    fake.emit(text("u4", "looking"));
    await flush();
    await driver.cancel("turn-2");
    fake.emit(result("task-notification"));
    expect((await stopped).behavior).toBe("deny");
    expect(open()).toHaveLength(0);
  });

  it("a snapshot keeps the live id of a finished turn whose background work still runs", async () => {
    const disk = [
      { type: "user", uuid: "p1", message: { role: "user", content: "run the tests" } },
      { type: "assistant", uuid: "u1", message: { content: [{ type: "tool_use", id: "tu1", name: "Agent", input: {} }] } },
    ];
    const { driver, fake } = await waiting("Agent", { cwd: "/repo", readTranscript: () => disk });
    const turnIds = async () => [...new Set((await driver.getTranscriptSnapshot()).map((m: any) => m.turnId))];
    expect(await turnIds()).toEqual(["turn-0"]);
    fake.emit(settled);
    await flush();
    expect(await turnIds()).toEqual(["resumed:0"]);
  });

  it("a snapshot does not take the previous self-started turn for the live one", async () => {
    const disk = [
      { type: "user", uuid: "p1", message: { role: "user", content: "run the tests" } },
      { type: "assistant", uuid: "u2", message: { content: [{ type: "text", text: "waiting" }] } },
      { type: "user", uuid: "n1", message: { role: "user", content: "" } },
      { type: "assistant", uuid: "u3", message: { content: [{ type: "tool_use", id: "tu2", name: "Bash", input: {} }] } },
    ];
    const { driver, fake } = await waiting("Bash", { cwd: "/repo", readTranscript: () => disk });
    fake.emit(settled);
    fake.emit(call("u3", "tu2", "Bash", { run_in_background: true }));
    fake.emit({ type: "system", subtype: "task_started", task_id: "task-2", tool_use_id: "tu2", description: "tests again" });
    fake.emit(result("task-notification"));
    // Settling sends tu2's item again, after the turn that launched it ended.
    fake.emit({ ...settled, task_id: "task-2", tool_use_id: "tu2" });
    fake.emit(text("u4", "done"));
    await flush();
    expect(driver.liveTurnId()).toBe("turn-2");
    const frames = await driver.getTranscriptSnapshot();
    expect(frames.some((m: any) => m.turnId === "turn-2")).toBe(false);
    expect(frames.at(-1)).toMatchObject({ type: "agent:turn-end", turnId: "resumed:1" });
  });
});

describe("createDriver memory preapproval", () => {
  async function spawnedWith(args: string[]) {
    const { createDriver } = await import("../../packages/antgrid-agents/src/agents/claude-code/driver");
    const seen: any[] = [];
    const fake = makeFakeQuery();
    const driver = createDriver({
      sessionId: "s1", projectPath: "/x", approvalPolicy: "default", send: () => {},
      onAgentSession: () => {}, emitUpdateCheck: () => {},
      chatAugment: () => ({ args, env: {} }),
    } as any, ((o: any) => { seen.push(o); return { query: fake.q, controller: { push: () => {}, end: () => {}, isEnded: () => false } }; }) as any);
    await driver.start();
    return seen[0];
  }

  it("forwards the allowedTools token to spawnClaude", async () => {
    const o = await spawnedWith(["--allowedTools=mcp__antgrid-memory__memory_search,mcp__antgrid-memory__memory_get"]);
    expect(o.allowedTools).toEqual(["mcp__antgrid-memory__memory_search", "mcp__antgrid-memory__memory_get"]);
  });

  it("omits allowedTools when the augmentation carries no token", async () => {
    const o = await spawnedWith([]);
    expect("allowedTools" in o).toBe(false);
  });
});

describe("ClaudeDriver context occupancy", () => {
  async function started(opts?: Parameters<typeof makeFakeQuery>[0]) {
    const h = makeDriver({ fake: makeFakeQuery(opts) });
    const p = h.driver.start();
    h.fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-opus-4-8", slash_commands: [], skills: [] });
    await p;
    await flush();
    await flush();
    return h;
  }
  const asst = (uuid: string, id: string, usage: any, extra: any = {}) => ({
    type: "assistant", uuid, session_id: "sess-1", ...extra,
    message: { id, role: "assistant", usage, content: [{ type: "text", text: "ok" }] },
  });
  const result = (usage: any, window = 200000) => ({
    type: "result", subtype: "success", is_error: false, usage,
    modelUsage: { "claude-opus-4-8": { contextWindow: window } },
  });
  const usageFrames = (sent: any[]) => sent.filter((m) => m.type === "agent:usage") as any[];
  const turnFrames = (sent: any[]) => usageFrames(sent).filter((m) => m.turnId);
  // The meter-only frame sent right after the i-th turn frame.
  const meterAfter = (sent: any[], i: number) => {
    const frames = usageFrames(sent);
    const next = frames[frames.indexOf(turnFrames(sent)[i]) + 1];
    expect(next.turnId).toBeUndefined();
    expect(next.itemId).toBeUndefined();
    return next;
  };

  it("a cached turn moves the meter to the context held and keeps the footer's spend", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit(asst("a1", "m1", { input_tokens: 6, cache_read_input_tokens: 92900, cache_creation_input_tokens: 0, output_tokens: 1000 }));
    fake.emit(result({ input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    await flush();
    const f = turnFrames(sent)[0];
    expect(f.last.totalTokens).toBe(1006);
    expect(f.last.inputTokens).toBe(6);
    expect(f.last.outputTokens).toBe(1000);
    expect(f.last.cacheReadTokens).toBe(92900);
    const m = meterAfter(sent, 0);
    expect(m.last).toEqual({ totalTokens: 93906 });
    expect(m.contextWindow).toBe(200000);
  });

  it("a multi-call turn's meter reads the final call, not the sum", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit(asst("a1", "m1", { input_tokens: 10, cache_read_input_tokens: 50000, output_tokens: 200 }));
    fake.emit(asst("a2", "m2", { input_tokens: 5, cache_read_input_tokens: 50300, output_tokens: 400 }));
    fake.emit(result({ input_tokens: 15, cache_read_input_tokens: 100300, output_tokens: 600 }));
    await flush();
    const f = turnFrames(sent)[0];
    expect(f.last.totalTokens).toBe(615);
    expect(f.last.cacheReadTokens).toBe(100300);
    expect(meterAfter(sent, 0).last.totalTokens).toBe(50705);
  });

  it("a subagent call does not move the meter", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("hi");
    fake.emit(asst("a1", "m1", { input_tokens: 5, cache_read_input_tokens: 40000, output_tokens: 100 }));
    fake.emit(asst("a2", "m2", { input_tokens: 1000, cache_read_input_tokens: 5000, output_tokens: 50 }, { parent_tool_use_id: "t1" }));
    fake.emit(result({ input_tokens: 1005, cache_read_input_tokens: 45000, output_tokens: 150 }));
    await flush();
    expect(meterAfter(sent, 0).last.totalTokens).toBe(40105);
  });

  it("a zero-usage assistant message keeps the last reading", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("one");
    fake.emit(asst("a1", "m1", { input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    fake.emit(result({ input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    await flush();
    await driver.prompt("two");
    const zeros = { input_tokens: 0, output_tokens: 0, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 };
    fake.emit(asst("a2", "m2", zeros));
    fake.emit(result(zeros));
    await flush();
    expect(turnFrames(sent).length).toBe(2);
    expect(meterAfter(sent, 1).last.totalTokens).toBe(93906);
  });

  it("a compaction moves the meter to the compacted size", async () => {
    const { driver, sent, fake } = await started();
    await driver.prompt("one");
    fake.emit(asst("a1", "m1", { input_tokens: 6, cache_read_input_tokens: 179000, output_tokens: 1000 }));
    fake.emit(result({ input_tokens: 6, cache_read_input_tokens: 179000, output_tokens: 1000 }));
    await flush();
    await driver.prompt("two");
    fake.emit({
      type: "system", subtype: "compact_boundary", session_id: "sess-1", uuid: "cb1",
      compact_metadata: { trigger: "auto", pre_tokens: 180006, post_tokens: 3071 },
    });
    const zeros = { input_tokens: 0, output_tokens: 0, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 };
    fake.emit(asst("a2", "m2", zeros));
    fake.emit(result(zeros));
    await flush();
    expect(meterAfter(sent, 1).last.totalTokens).toBe(3071);
  });

  it("refreshes from getContextUsage after each turn", async () => {
    let calls = 0;
    const { driver, sent, fake } = await started({
      getContextUsage: async () => { calls++; return { totalTokens: 95000, maxTokens: 200000 }; },
    });
    const n = calls;
    await driver.prompt("hi");
    fake.emit(asst("a1", "m1", { input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    fake.emit(result({ input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    await flush();
    await flush();
    expect(calls).toBe(n + 1);
    const last = usageFrames(sent).at(-1);
    expect(last.turnId).toBeUndefined();
    expect(last.itemId).toBeUndefined();
    expect(last.last.totalTokens).toBe(95000);
    expect(last.contextWindow).toBe(200000);
  });

  it("keeps the result frame's window when the refresh reports a different maxTokens", async () => {
    const { driver, sent, fake } = await started({
      getContextUsage: async () => ({ totalTokens: 95000, maxTokens: 180000 }),
    });
    await driver.prompt("hi");
    fake.emit(asst("a1", "m1", { input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    fake.emit(result({ input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }, 200000));
    await flush();
    await flush();
    const frames = usageFrames(sent);
    expect(frames.find((f) => f.turnId).contextWindow).toBe(200000);
    expect(frames.at(-1).last.totalTokens).toBe(95000);
    expect(frames.at(-1).contextWindow).toBe(200000);
  });

  it("re-serves the refreshed reading with its window to a client that attaches later", async () => {
    const { driver, fake } = await started({
      getContextUsage: async () => ({ totalTokens: 95000, maxTokens: 180000 }),
    });
    await driver.prompt("hi");
    fake.emit(asst("a1", "m1", { input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    fake.emit(result({ input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }, 200000));
    await flush();
    await flush();
    const replayed = driver.liveFrames().filter((m) => m.type === "agent:usage") as any[];
    expect(replayed.length).toBe(1);
    expect(replayed[0].last.totalTokens).toBe(95000);
    expect(replayed[0].contextWindow).toBe(200000);
  });

  describe("after a model change", () => {
    const models = [
      { value: "opus", displayName: "Opus", resolvedModel: "claude-opus-4-8" },
      { value: "sonnet", displayName: "Sonnet", resolvedModel: "claude-sonnet-5" },
    ];
    async function turnOnOpus(setModel?: (m?: string) => Promise<void>) {
      const fake = makeFakeQuery({
        initializationResult: async () => ({ models }),
        supportedModels: async () => models,
        getContextUsage: async () => ({ totalTokens: 95000, maxTokens: 1000000 }),
        setModel,
      });
      const h = makeDriver({ fake });
      await h.driver.start();
      await flush();
      fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-opus-4-8", slash_commands: [], skills: [] });
      await flush();
      await flush();
      await h.driver.prompt("hi");
      fake.emit(asst("a1", "m1", { input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
      fake.emit(result({ input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }, 200000));
      await flush();
      await flush();
      expect(usageFrames(h.sent).at(-1).contextWindow).toBe(200000);
      return h;
    }

    it("takes the window from getContextUsage until a result reports the new model's", async () => {
      const { driver, sent, fake } = await turnOnOpus();
      driver.setConfig("model", "sonnet");
      await flush();
      fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-sonnet-5", slash_commands: [], skills: [] });
      await flush();
      await flush();
      expect(usageFrames(sent).at(-1).contextWindow).toBe(1000000);
    });

    it("drops the window when a re-init reports a different model", async () => {
      const { sent, fake } = await turnOnOpus();
      fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-sonnet-5", slash_commands: [], skills: [] });
      await flush();
      await flush();
      expect(usageFrames(sent).at(-1).contextWindow).toBe(1000000);
    });

    it("keeps the window when the CLI rejects the model pick", async () => {
      const { driver, sent, fake } = await turnOnOpus(async (m) => {
        if (m === "sonnet") throw new Error("model unavailable");
      });
      driver.setConfig("model", "sonnet");
      await flush();
      await flush();
      fake.emit({ type: "system", subtype: "init", session_id: "sess-1", model: "claude-opus-4-8", slash_commands: [], skills: [] });
      await flush();
      await flush();
      expect(usageFrames(sent).at(-1).contextWindow).toBe(200000);
    });
  });

  it("a newer API call drops an in-flight context answer", async () => {
    const pending: Array<(v: any) => void> = [];
    const { driver, sent, fake } = await started({
      getContextUsage: () => new Promise((r) => { pending.push(r); }),
    });
    pending.splice(0).forEach((r) => r({ totalTokens: 1, maxTokens: 200000 }));
    await flush();
    await driver.prompt("one");
    fake.emit(asst("a1", "m1", { input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    fake.emit(result({ input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    await flush();
    expect(pending.length).toBe(1);
    await driver.prompt("two");
    fake.emit(asst("a2", "m2", { input_tokens: 4, cache_read_input_tokens: 96000, output_tokens: 300 }));
    await flush();
    pending[0]({ totalTokens: 10000, maxTokens: 200000 });
    await flush();
    fake.emit(result({ input_tokens: 4, cache_read_input_tokens: 96000, output_tokens: 300 }));
    await flush();
    expect(usageFrames(sent).some((f) => f.last?.totalTokens === 10000)).toBe(false);
    expect(meterAfter(sent, 1).last.totalTokens).toBe(96304);
  });

  it("no refresh frame after dispose", async () => {
    const pending: Array<(v: any) => void> = [];
    const { driver, sent, fake } = await started({
      getContextUsage: () => new Promise((r) => { pending.push(r); }),
    });
    pending.splice(0).forEach((r) => r({ totalTokens: 1, maxTokens: 200000 }));
    await flush();
    await driver.prompt("hi");
    fake.emit(asst("a1", "m1", { input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    fake.emit(result({ input_tokens: 6, cache_read_input_tokens: 92900, output_tokens: 1000 }));
    await flush();
    const before = usageFrames(sent).length;
    await driver.dispose();
    pending.splice(0).forEach((r) => r({ totalTokens: 95000, maxTokens: 200000 }));
    await flush();
    expect(usageFrames(sent).length).toBe(before);
  });
});
