import { describe, it, expect } from "bun:test";
import { StructuredAgentManager, type StructuredDriver } from "../src/structured/structured-manager";
import { createMessage, type AbMessage } from "../src/protocol";

function makeFakeDriver(overrides: Partial<StructuredDriver> = {}): StructuredDriver & { prompts: string[] } {
  const prompts: string[] = [];
  return {
    prompts,
    start: async () => {},
    prompt: async (text: string) => { prompts.push(text); },
    cancel: async () => false,
    compact: async () => {},
    revert: async () => {},
    setConfig: () => {},
    resolvePermission: () => {},
    resolveQuestion: () => {},
    dispose: () => {},
    ...overrides,
  };
}

function makeManager(driver: StructuredDriver, sent: AbMessage[]) {
  return new StructuredAgentManager({
    driverFactory: () => driver,
    sendMessage: (m) => { sent.push(m); },
    onAgentSession: () => {},
  });
}

describe("startChat initialPrompt", () => {
  // codex is chat-capable (isChatCapableTool) — required or startChat throws.
  it("delivers the prompt via driver.prompt after start", async () => {
    const driver = makeFakeDriver();
    const mgr = makeManager(driver, []);
    await mgr.startChat({ sessionId: "s1", tool: "codex", initialPrompt: "hello agent" });
    expect(driver.prompts).toEqual(["hello agent"]);
  });

  it("no prompt / blank prompt → no prompt() call", async () => {
    const driver = makeFakeDriver();
    const mgr = makeManager(driver, []);
    await mgr.startChat({ sessionId: "s1", tool: "codex" });
    await mgr.stopChat("s1");
    await mgr.startChat({ sessionId: "s1", tool: "codex", initialPrompt: "   " });
    expect(driver.prompts).toEqual([]);
  });

  it("prompt rejection emits agent:error but keeps the driver registered", async () => {
    const sent: AbMessage[] = [];
    const driver = makeFakeDriver({ prompt: async () => { throw new Error("boom"); } });
    const mgr = makeManager(driver, sent);
    await mgr.startChat({ sessionId: "s1", tool: "codex", initialPrompt: "hello" });
    const errs = sent.filter((m) => m.type === "agent:error");
    expect(errs.length).toBe(1);
    // still running: a second startChat is the idempotent early-return, no throw
    await mgr.startChat({ sessionId: "s1", tool: "codex" });
  });

  it("a replayed session:start does not re-deliver the initial prompt", async () => {
    // The relay offline-queue can buffer and replay a `session:start`; without a
    // per-session delivered-guard the duplicate re-enters startChat's already-
    // running exit and injects the same prompt as a SECOND user turn into a live
    // chat. Delivery must be at-most-once per session lifetime.
    const driver = makeFakeDriver();
    const mgr = makeManager(driver, []);
    await mgr.startChat({ sessionId: "s1", tool: "codex", initialPrompt: "hello agent" });
    await mgr.startChat({ sessionId: "s1", tool: "codex", initialPrompt: "hello agent" });
    expect(driver.prompts).toEqual(["hello agent"]);
  });

  // A model picked before start is queued until the agent reports its catalog;
  // a prompt sent sooner would run the opening turn on the default model.
  it("holds the initial prompt until replayed config is applied", async () => {
    const events: string[] = [];
    let applied!: () => void;
    const driver = makeFakeDriver({
      setConfig: (key, value) => { events.push(`config:${key}=${String(value)}`); },
      prompt: async (text) => { events.push(`prompt:${text}`); },
      whenConfigApplied: () => new Promise<void>((r) => { applied = r; }),
    });
    const mgr = makeManager(driver, []);
    const started = mgr.startChat({
      sessionId: "s1", tool: "codex", config: { model: "m1" }, initialPrompt: "hello",
    });
    await new Promise((r) => setTimeout(r, 0));
    expect(events).toEqual(["config:model=m1"]);
    applied();
    await started;
    expect(events).toEqual(["config:model=m1", "prompt:hello"]);
  });

  it("a genuine restart after stop can deliver a fresh initial prompt again", async () => {
    // The guard is per session LIFETIME: tearing the session down clears it so a
    // later relaunch with its own prompt is not mistaken for a replay.
    const driver = makeFakeDriver();
    const mgr = makeManager(driver, []);
    await mgr.startChat({ sessionId: "s1", tool: "codex", initialPrompt: "first" });
    await mgr.stopChat("s1");
    await mgr.startChat({ sessionId: "s1", tool: "codex", initialPrompt: "second" });
    expect(driver.prompts).toEqual(["first", "second"]);
  });
});

// A chat session has no hook to carry its first message, so this tap is the only
// thing that can name one from what the user actually asked for — the naming
// path for an agent that ships neither hooks nor a title of its own (opencode).
describe("onUserPrompt", () => {
  function makeTapped(driver: StructuredDriver) {
    const seen: Array<[string, string]> = [];
    const mgr = new StructuredAgentManager({
      driverFactory: () => driver,
      sendMessage: () => {},
      onAgentSession: () => {},
      onUserPrompt: (sessionId, text) => { seen.push([sessionId, text]); },
    });
    return { mgr, seen };
  }

  it("reports the initial prompt, once per session lifetime", async () => {
    const { mgr, seen } = makeTapped(makeFakeDriver());
    await mgr.startChat({ sessionId: "s1", tool: "codex", initialPrompt: "add a login page" });
    await mgr.startChat({ sessionId: "s1", tool: "codex", initialPrompt: "add a login page" });
    expect(seen).toEqual([["s1", "add a login page"]]);
  });

  // The prompt is what the session gets named from, so a delivery that throws
  // must still report it — the user asked for the same thing either way.
  it("reports a prompt whose delivery fails", async () => {
    const driver = makeFakeDriver({ prompt: async () => { throw new Error("boom"); } });
    const { mgr, seen } = makeTapped(driver);
    await mgr.startChat({ sessionId: "s1", tool: "codex", initialPrompt: "hello" });
    expect(seen).toEqual([["s1", "hello"]]);
  });

  // The Handler writes on the user's behalf through this very path
  // (structured-adapter's injectReply -> handleAgentMessage). Naming a session
  // from a supervisor nudge would title it "continue".
  it("does not report a prompt the Handler injected", async () => {
    const { mgr, seen } = makeTapped(makeFakeDriver());
    await mgr.startChat({ sessionId: "s1", tool: "codex" });
    await mgr.handleAgentMessage(createMessage("agent:prompt", {
      sessionId: "s1", requestId: "r1", text: "continue",
    }), { injected: true });
    expect(seen).toEqual([]);
  });

  // A resume continues a conversation that already has a name, and its first
  // message is the answer to a question ("yes, carry on") rather than the topic.
  // The stop before it released the slot's title and its one attempt, so a tap
  // here would rename the session from the continuation.
  it("does not report the first message of a RESUMED conversation", async () => {
    const { mgr, seen } = makeTapped(makeFakeDriver());
    await mgr.startChat({
      sessionId: "s1", tool: "codex", resumeId: "agent-native-id",
      initialPrompt: "yes, carry on with step 3",
    });
    expect(seen).toEqual([]);
  });

  it("reports an app-sent prompt, but not a slash command's arguments", async () => {
    const { mgr, seen } = makeTapped(makeFakeDriver());
    await mgr.startChat({ sessionId: "s1", tool: "codex" });
    await mgr.handleAgentMessage(createMessage("agent:prompt", {
      sessionId: "s1", requestId: "r1", text: "fix the flaky test",
    }));
    await mgr.handleAgentMessage(createMessage("agent:prompt", {
      sessionId: "s1", requestId: "r2", text: "--all", commandId: "review",
    }));
    expect(seen).toEqual([["s1", "fix the flaky test"]]);
  });
});
