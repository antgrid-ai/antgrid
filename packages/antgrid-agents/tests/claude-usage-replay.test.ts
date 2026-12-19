import { expect, test } from "bun:test";
import { ClaudeDriver } from "../src/agents/claude-code/chat-backend";
import { claudeResumeReplay } from "../src/agents/claude-code/resume-replay";

const flush = () => new Promise((r) => setTimeout(r, 30));

// One turn of two API calls: a tool call, then the answer. The CLI's result
// frame reports the sum of both responses, which is what the live turn shows.
const first = { input_tokens: 10, output_tokens: 101, cache_read_input_tokens: 1000, cache_creation_input_tokens: 5 };
const second = { input_tokens: 12, output_tokens: 688, cache_read_input_tokens: 1200, cache_creation_input_tokens: 0 };
const sum = {
  input_tokens: 22, output_tokens: 789, cache_read_input_tokens: 2200, cache_creation_input_tokens: 5,
};

test("a two-call turn shows the same usage live and after a replay", async () => {
  const chunks: any[] = [];
  const waiters: Array<() => void> = [];
  let done = false;
  async function* gen() {
    let i = 0;
    while (true) {
      while (i < chunks.length) yield chunks[i++];
      if (done) return;
      await new Promise<void>((r) => waiters.push(r));
    }
  }
  const emit = (c: any) => { chunks.push(c); waiters.splice(0).forEach((w) => w()); };
  const q: any = Object.assign(gen(), {
    interrupt: async () => {}, setModel: async () => {}, setPermissionMode: async () => {}, applyFlagSettings: async () => {},
    stopTask: async () => {}, supportedCommands: async () => [], supportedModels: async () => [],
    initializationResult: async () => ({}), close: () => { done = true; waiters.splice(0).forEach((w) => w()); },
  });
  const sent: any[] = [];
  const driver = new ClaudeDriver({
    sessionId: "s1", sendMessage: (m) => sent.push(m),
    spawn: () => ({ query: q, controller: { push: () => {}, end: () => {}, isEnded: () => false } }),
  });
  const started = driver.start();
  emit({ type: "system", subtype: "init", session_id: "sess-1", model: "m", slash_commands: [], skills: [] });
  await started;
  await driver.prompt("go");
  emit({ type: "assistant", uuid: "a1", session_id: "sess-1",
    message: { id: "api-1", role: "assistant", usage: first, content: [{ type: "text", text: "looking" }, { type: "tool_use", id: "t1", name: "Read", input: {} }] } });
  emit({ type: "assistant", uuid: "a2", session_id: "sess-1",
    message: { id: "api-2", role: "assistant", usage: second, content: [{ type: "text", text: "done" }] } });
  emit({ type: "result", subtype: "success", is_error: false, session_id: "sess-1", usage: sum, duration_ms: 1, num_turns: 2 });
  await flush();

  const live = sent.filter((m) => m.type === "agent:usage" && m.turnId && !m.itemId).at(-1);
  const replayed = claudeResumeReplay("s1", [
    { type: "user", uuid: "u1", message: { role: "user", content: "go" } },
    { type: "assistant", uuid: "a1", message: { id: "api-1", role: "assistant", usage: first, content: [{ type: "text", text: "looking" }] } },
    { type: "assistant", uuid: "a1b", message: { id: "api-1", role: "assistant", usage: first, content: [{ type: "tool_use", id: "t1", name: "Read", input: {} }] } },
    { type: "assistant", uuid: "a2", message: { id: "api-2", role: "assistant", usage: second, content: [{ type: "text", text: "done" }] } },
  ]).filter((m: any) => m.type === "agent:usage") as any[];

  expect(live.last.outputTokens).toBe(789);
  // One frame per turn, never one per API message, so the footer cannot show 101 or 688.
  expect(replayed.length).toBe(1);
  expect(replayed[0].last).toEqual(live.last);
  // Anchored to the turn's last visible assistant message, where the app pins the live total.
  expect(replayed[0].itemId).toBe("msg:a2");
  await driver.dispose();
});
