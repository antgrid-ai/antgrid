import { describe, it, expect } from "bun:test";
import { claudeToolDisplay, mapToolKind, mapAssistantContent, mapUsage, contextTokensOf, mapResultError, addUsage } from "../src/agents/claude-code/mapping";
import { toPosts } from "../src/agents/claude-code/hooks";
import { toPosts as codexToPosts } from "../src/agents/codex/hooks";
import { isInterruptRecord } from "../src/agents/claude-code/transcript";

describe("mapToolKind", () => {
  it("maps known Claude Code tools to toolKinds", () => {
    expect(mapToolKind("Bash")).toBe("shell");
    expect(mapToolKind("Edit")).toBe("edit");
    expect(mapToolKind("Write")).toBe("edit");
    expect(mapToolKind("MultiEdit")).toBe("edit");
    expect(mapToolKind("Read")).toBe("read");
    expect(mapToolKind("Grep")).toBe("search");
    expect(mapToolKind("Glob")).toBe("search");
    expect(mapToolKind("mcp__foo__bar")).toBe("mcp");
    expect(mapToolKind("SomethingNew")).toBe("other");
  });
});

describe("mapAssistantContent", () => {
  it("splits text, thinking, and tool_use blocks", () => {
    const r = mapAssistantContent([
      { type: "text", text: "hello " },
      { type: "text", text: "world" },
      { type: "thinking", thinking: "hmm" },
      { type: "tool_use", id: "t1", name: "Bash", input: { command: "ls" } },
    ]);
    expect(r.text).toBe("hello world");
    expect(r.thinking).toBe("hmm");
    expect(r.toolUses).toEqual([{ id: "t1", name: "Bash", input: { command: "ls" } }]);
  });
});

describe("mapUsage", () => {
  it("renames SDK usage fields to AgentUsage fields", () => {
    const u = mapUsage({
      input_tokens: 10, output_tokens: 5,
      cache_read_input_tokens: 2, cache_creation_input_tokens: 3,
    });
    expect(u).toEqual({
      inputTokens: 10, outputTokens: 5, cacheReadTokens: 2, cacheWriteTokens: 3,
      totalTokens: 20,
    });
  });

  it("counts the cached prefix in totalTokens", () => {
    expect(mapUsage({ input_tokens: 6, output_tokens: 1000, cache_read_input_tokens: 92900 }).totalTokens).toBe(93906);
  });
});

describe("contextTokensOf", () => {
  it("returns the context one call leaves behind", () => {
    expect(contextTokensOf({ input_tokens: 6, output_tokens: 1000, cache_read_input_tokens: 92900 })).toBe(93906);
  });

  it("is undefined for a missing or all-zero usage", () => {
    expect(contextTokensOf(undefined)).toBeUndefined();
    expect(contextTokensOf({})).toBeUndefined();
    expect(contextTokensOf({ input_tokens: 0, output_tokens: 0, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 })).toBeUndefined();
  });
});

describe("mapResultError", () => {
  // SDKResultError carries `errors: string[]`, not `result` (that field only
  // exists on SDKResultSuccess) — joining errors is the actual failure reason.
  it("joins non-empty errors into the message", () => {
    const e = mapResultError({ type: "result", subtype: "error_max_turns", is_error: true, errors: ["boom"] });
    expect(e.category).toBe("unknown");
    expect(e.retryable).toBe(false);
    expect(e.message).toContain("boom");
  });

  it("falls back to the generic subtype message when errors is empty/missing", () => {
    const withEmpty = mapResultError({ type: "result", subtype: "error_max_turns", is_error: true, errors: [] });
    expect(withEmpty.message).toBe("turn failed (error_max_turns)");
    const withMissing = mapResultError({ type: "result", subtype: "error_during_execution", is_error: true });
    expect(withMissing.message).toBe("turn failed (error_during_execution)");
  });
});

describe("StopFailure posts (every class ends the turn as error)", () => {
  const invoke = (errorClass: string) => toPosts(
    { agent: "claude", event: "stop-failure" },
    {
      port: 43123,
      terminalId: "term-1",
      readStdin: async () => JSON.stringify({ session_id: "s1", transcript_path: "/t", error: errorClass }),
    },
  );

  it("rate_limit still parks (limit_hit) but now also posts /notify error", async () => {
    const posts = await invoke("rate_limit");
    expect(posts).toEqual([
      {
        port: 43123,
        path: "/handler-event",
        body: { terminalId: "term-1", agent: "claude", event: "limit_hit", transcriptPath: "/t", sessionId: "s1", errorClass: "rate_limit" },
      },
      { port: 43123, path: "/notify", body: { type: "error", terminalId: "term-1" } },
    ]);
  });

  it("overloaded (transient, non-rate-limit) still counts toward the ceiling (turn_failed) but now also posts /notify error", async () => {
    const posts = await invoke("overloaded");
    expect(posts).toEqual([
      {
        port: 43123,
        path: "/handler-event",
        body: { terminalId: "term-1", agent: "claude", event: "turn_failed", transcriptPath: "/t", sessionId: "s1", errorClass: "overloaded" },
      },
      { port: 43123, path: "/notify", body: { type: "error", terminalId: "term-1" } },
    ]);
  });

  it("a class Claude has never sent before still reads as turn_failed and still posts /notify error", async () => {
    const posts = await invoke("something_new_upstream");
    expect(posts).toEqual([
      {
        port: 43123,
        path: "/handler-event",
        body: { terminalId: "term-1", agent: "claude", event: "turn_failed", transcriptPath: "/t", sessionId: "s1", errorClass: "something_new_upstream" },
      },
      { port: 43123, path: "/notify", body: { type: "error", terminalId: "term-1" } },
    ]);
  });
});

describe("turn-activity re-assert (tool completion between turn-start and turn-end)", () => {
  it("Claude's catch-all PostToolUse posts /turn-activity with the terminal id", async () => {
    const posts = await toPosts(
      { agent: "claude", event: "tool-done" },
      { port: 43123, terminalId: "term-1", readStdin: async () => JSON.stringify({ session_id: "s1" }) },
    );
    expect(posts).toEqual([{ port: 43123, path: "/turn-activity", body: { terminalId: "term-1" } }]);
  });

  it("Codex's injected PostToolUse posts /turn-activity with the terminal id", async () => {
    const posts = await codexToPosts(
      { agent: "codex", event: "post-tool-use" },
      { port: 43123, terminalId: "term-1", readStdin: async () => "{}" },
    );
    expect(posts).toEqual([{ port: 43123, path: "/turn-activity", body: { terminalId: "term-1" } }]);
  });

  it("neither posts without a terminal id", async () => {
    expect(
      await toPosts(
        { agent: "claude", event: "tool-done" },
        { port: 43123, terminalId: undefined, readStdin: async () => JSON.stringify({ session_id: "s1" }) },
      ),
    ).toEqual([{ port: 43123, path: "/turn-activity", body: {} }]);
    expect(
      await codexToPosts(
        { agent: "codex", event: "post-tool-use" },
        { port: 43123, terminalId: undefined, readStdin: async () => "{}" },
      ),
    ).toEqual([]);
  });
});

describe("tool-failed re-assert (a failed tool call is still activity)", () => {
  it("Claude's catch-all PostToolUseFailure posts /turn-activity with the terminal id", async () => {
    const posts = await toPosts(
      { agent: "claude", event: "tool-failed" },
      { port: 43123, terminalId: "term-1", readStdin: async () => JSON.stringify({ session_id: "s1" }) },
    );
    expect(posts).toEqual([{ port: 43123, path: "/turn-activity", body: { terminalId: "term-1" } }]);
  });

  it("omits the terminal id rather than sending an empty one", async () => {
    expect(
      await toPosts(
        { agent: "claude", event: "tool-failed" },
        { port: 43123, terminalId: undefined, readStdin: async () => "{}" },
      ),
    ).toEqual([{ port: 43123, path: "/turn-activity", body: {} }]);
  });
});

describe("isInterruptRecord (transcript-confirmed manual interrupt)", () => {
  it("matches a user entry whose text starts with the interrupted marker", () => {
    expect(isInterruptRecord({
      type: "user",
      message: { role: "user", content: [{ type: "text", text: "[Request interrupted by user]" }] },
    })).toBe(true);
  });

  it("matches the 'for tool use' variant, nested inside a tool_result", () => {
    expect(isInterruptRecord({
      type: "user",
      message: {
        role: "user",
        content: [{
          type: "tool_result", tool_use_id: "t1", is_error: true,
          content: [{ type: "text", text: "[Request interrupted by user for tool use]" }],
        }],
      },
    })).toBe(true);
  });

  it("rejects an ordinary user entry", () => {
    expect(isInterruptRecord({
      type: "user",
      message: { role: "user", content: [{ type: "text", text: "please continue" }] },
    })).toBe(false);
  });

  it("rejects an assistant entry, even one carrying the marker text", () => {
    expect(isInterruptRecord({
      type: "assistant",
      message: { role: "assistant", content: [{ type: "text", text: "[Request interrupted by user]" }] },
    })).toBe(false);
  });

  it("rejects a record with no message content, or a malformed record", () => {
    expect(isInterruptRecord({ type: "user", message: { role: "user" } })).toBe(false);
    expect(isInterruptRecord(null)).toBe(false);
    expect(isInterruptRecord("not an object")).toBe(false);
  });
});

describe("addUsage", () => {
  it("adds each field explicitly onto the running total", () => {
    const total = { inputTokens: 1, outputTokens: 2, cacheReadTokens: 3, cacheWriteTokens: 4, totalTokens: 3 };
    addUsage(total, { inputTokens: 10, outputTokens: 20, cacheReadTokens: 30, cacheWriteTokens: 40, totalTokens: 30 });
    expect(total).toEqual({ inputTokens: 11, outputTokens: 22, cacheReadTokens: 33, cacheWriteTokens: 44, totalTokens: 33 });
  });
});

describe("claudeToolDisplay", () => {
  const cwd = "/proj";
  it("describes file tools relative to cwd", () => {
    expect(claudeToolDisplay("Read", { file_path: "/proj/src/a.ts" }, cwd)).toEqual({ action: "read", target: "src/a.ts" });
    expect(claudeToolDisplay("NotebookRead", { notebook_path: "/proj/n.ipynb" }, cwd)).toEqual({ action: "read", target: "n.ipynb" });
    expect(claudeToolDisplay("Write", { file_path: "/proj/b.txt" }, cwd)).toEqual({ action: "write", target: "b.txt" });
    expect(claudeToolDisplay("Edit", { file_path: "/proj/b.txt" }, cwd)).toEqual({ action: "edit", target: "b.txt" });
    expect(claudeToolDisplay("MultiEdit", { file_path: "/proj/b.txt" }, cwd)).toEqual({ action: "edit", target: "b.txt" });
    expect(claudeToolDisplay("NotebookEdit", { notebook_path: "/proj/n.ipynb" }, cwd)).toEqual({ action: "edit", target: "n.ipynb" });
  });
  it("returns undefined when a required field is missing or not a string", () => {
    expect(claudeToolDisplay("Read", {}, cwd)).toBeUndefined();
    expect(claudeToolDisplay("Read", { file_path: 4 }, cwd)).toBeUndefined();
    expect(claudeToolDisplay("Bash", {}, cwd)).toBeUndefined();
    expect(claudeToolDisplay("Read", undefined, cwd)).toBeUndefined();
    expect(claudeToolDisplay("Mystery", { a: 1 }, cwd)).toBeUndefined();
  });
  it("describes search and list tools", () => {
    expect(claudeToolDisplay("Glob", { pattern: "**/*.ts", path: "/proj/src" }, cwd)).toEqual({ action: "search", target: "**/*.ts", scope: "src" });
    expect(claudeToolDisplay("Glob", { pattern: "*.ts" }, cwd)).toEqual({ action: "search", target: "*.ts" });
    expect(claudeToolDisplay("Grep", { pattern: "foo", path: "/proj/src" }, cwd)).toEqual({ action: "search", target: "foo", scope: "src" });
    expect(claudeToolDisplay("Grep", { pattern: "foo", glob: "*.ts" }, cwd)).toEqual({ action: "search", target: "foo", scope: "*.ts" });
    expect(claudeToolDisplay("LS", { path: "/proj/src" }, cwd)).toEqual({ action: "list", target: "src" });
    expect(claudeToolDisplay("LS", {}, cwd)).toEqual({ action: "list", target: "." });
  });
  it("describes web, task, bookkeeping and mcp tools", () => {
    expect(claudeToolDisplay("WebFetch", { url: "https://x.dev" }, cwd)).toEqual({ action: "fetch", target: "https://x.dev" });
    expect(claudeToolDisplay("WebSearch", { query: "bun test" }, cwd)).toEqual({ action: "web", target: "bun test" });
    expect(claudeToolDisplay("Task", { description: "Find usages" }, cwd)).toEqual({ action: "task", target: "Find usages" });
    expect(claudeToolDisplay("Agent", { description: "Find usages" }, cwd)).toEqual({ action: "task", target: "Find usages" });
    expect(claudeToolDisplay("TodoWrite", { todos: [] }, cwd)).toEqual({ action: "todo" });
    expect(claudeToolDisplay("TaskOutput", { task_id: "t9" }, cwd)).toEqual({ action: "output", target: "t9" });
    expect(claudeToolDisplay("BashOutput", { bash_id: "b1" }, cwd)).toEqual({ action: "output", target: "b1" });
    expect(claudeToolDisplay("KillShell", { shell_id: "s1" }, cwd)).toEqual({ action: "stop", target: "s1" });
    expect(claudeToolDisplay("TaskStop", { task_id: "t2" }, cwd)).toEqual({ action: "stop", target: "t2" });
    expect(claudeToolDisplay("AskUserQuestion", {}, cwd)).toEqual({ action: "ask" });
    expect(claudeToolDisplay("ExitPlanMode", {}, cwd)).toEqual({ action: "plan" });
    expect(claudeToolDisplay("mcp__a__b_c", {}, cwd)).toEqual({ action: "call", target: "a/b_c" });
  });
  it("classifies exploring Bash commands and treats the rest as a run", () => {
    expect(claudeToolDisplay("Bash", { command: "ls" }, cwd)).toEqual({ action: "list", target: "." });
    expect(claudeToolDisplay("Bash", { command: "cat /proj/src/a.ts" }, cwd)).toEqual({ action: "read", target: "src/a.ts" });
    expect(claudeToolDisplay("Bash", { command: "bun test", description: "Run the tests" }, cwd))
      .toEqual({ action: "run", target: "bun test", summary: "Run the tests" });
  });
  it("keeps a background Bash a run even when the command looks like exploration", () => {
    expect(claudeToolDisplay("Bash", { command: "ls", run_in_background: true }, cwd)).toEqual({ action: "run", target: "ls" });
  });
});
