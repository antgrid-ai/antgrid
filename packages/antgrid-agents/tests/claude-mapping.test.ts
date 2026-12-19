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
      totalTokens: 15,
    });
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

describe("mapResultError categories", () => {
  const failed = (extra: Record<string, unknown> = {}) =>
    ({ type: "result", subtype: "success", is_error: true, result: "API Error: 404 gone", ...extra });
  const limit = { resetsAt: 2_000, now: 1_000_000 };

  it("keeps an unclassified failure unknown and reports its text and status", () => {
    const e = mapResultError(failed({ api_error_status: 404 }));
    expect(e.category).toBe("unknown");
    expect(e.message).toBe("API Error: 404 gone");
    expect(e.httpStatus).toBe(404);
  });

  it("treats an auth tag or a 401 as auth, even with a limit snapshot", () => {
    expect(mapResultError(failed(), undefined, "authentication_failed").category).toBe("auth");
    expect(mapResultError(failed(), undefined, "oauth_org_not_allowed").category).toBe("auth");
    expect(mapResultError(failed({ api_error_status: 401 })).category).toBe("auth");
    const e = mapResultError(failed(), limit, "authentication_failed");
    expect(e.category).toBe("auth");
    expect(e.retryable).toBe(false);
    expect(e.retryAfterMs).toBeUndefined();
    expect(mapResultError(failed({ api_error_status: 401 }), limit).category).toBe("auth");
  });

  it("maps overload and 5xx to a retryable server error", () => {
    for (const e of [mapResultError(failed(), undefined, "overloaded"), mapResultError(failed({ api_error_status: 529 })),
      mapResultError(failed(), undefined, "server_error")]) {
      expect(e.category).toBe("server_error");
      expect(e.retryable).toBe(true);
    }
  });

  it("maps a 429 without a snapshot to rate_limited with no wait, and a snapshot to a dated wait", () => {
    const bare = mapResultError(failed({ api_error_status: 429 }));
    expect(bare.category).toBe("rate_limited");
    expect(bare.retryable).toBe(true);
    expect(bare.retryAfterMs).toBeUndefined();
    const dated = mapResultError(failed(), limit);
    expect(dated.category).toBe("rate_limited");
    expect(dated.retryAfterMs).toBe(2_000 * 1000 - 1_000_000);
  });

  it("maps a too-long prompt to context_overflow and billing_error to unknown", () => {
    expect(mapResultError(failed({ terminal_reason: "prompt_too_long" })).category).toBe("context_overflow");
    expect(mapResultError(failed(), undefined, "billing_error").category).toBe("unknown");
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
    expect(posts).toEqual([
      { port: 43123, path: "/hook-alive", body: { terminalId: "term-1" } },
      { port: 43123, path: "/turn-activity", body: { terminalId: "term-1" } },
    ]);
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

describe("PowerShell tool", () => {
  it("is a shell kind", () => {
    expect(mapToolKind("PowerShell")).toBe("shell");
  });

  it("displays like Bash, with PowerShell quoting", () => {
    expect(claudeToolDisplay("PowerShell", { command: "Get-Content a.ts" }, "/w")).toEqual({ action: "read", target: "a.ts" });
    expect(claudeToolDisplay("PowerShell", { command: "bun run check", description: "Run project tests" })).toMatchObject({ action: "run" });
    expect(claudeToolDisplay("PowerShell", { command: "bun run check", run_in_background: true })).toMatchObject({ action: "run" });
    expect(claudeToolDisplay("PowerShell", {})).toBeUndefined();
  });
});
