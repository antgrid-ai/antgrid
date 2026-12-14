import { describe, it, expect } from "bun:test";
import type { OpenCodeEvent } from "@opencode/client";
import { mapPart, mapPlanEntries, mapTokens, mapOpencodeError, toolKind, opencodeToolDisplay } from "../src/agents/opencode/mapping";
import { OpencodeV2Events } from "../src/agents/opencode/v2-events";

describe("opencode-mapping", () => {
  it("maps a text part to a message item with role", () => {
    const item = mapPart({ id: "p1", type: "text", text: "hello", messageID: "m1" }, "assistant");
    expect(item).toEqual({
      itemId: "p1",
      kind: "message",
      role: "assistant",
      text: "hello",
      revertTarget: { messageId: "m1", partId: "p1" },
    });
  });

  it("maps a reasoning part", () => {
    const item = mapPart({ id: "p2", type: "reasoning", text: "thinking" });
    expect(item?.kind).toBe("reasoning");
    expect(item?.text).toBe("thinking");
  });

  it("maps a completed shell tool to a tool_call with terminal content", () => {
    const item = mapPart({ id: "t1", type: "tool", tool: "bash", state: { status: "completed", title: "ls", output: "a\nb\n", input: { command: "ls" } } });
    expect(item?.kind).toBe("tool_call");
    expect(item?.toolKind).toBe("shell");
    expect(item?.status).toBe("completed");
    expect(item?.content?.[0]).toEqual({ type: "terminal", data: "a\nb\n" });
  });

  it("maps an errored tool to status error with an AgentError", () => {
    const item = mapPart({ id: "t2", type: "tool", tool: "edit", state: { status: "error", error: { name: "ProviderAuthError", data: { message: "401" } } } });
    expect(item?.status).toBe("error");
    expect(item?.error?.category).toBe("auth");
    expect(item?.toolKind).toBe("edit");
  });

  it("maps a patch part to an edit tool_call with diff content per file", () => {
    const item = mapPart({ id: "pp", type: "patch", files: ["a.ts", "b.ts"] });
    expect(item?.toolKind).toBe("edit");
    expect(item?.content?.map((c) => (c as { path?: string }).path)).toEqual(["a.ts", "b.ts"]);
    expect(item?.content?.[0].type).toBe("diff");
  });

  it("maps a compaction part", () => {
    expect(mapPart({ id: "c1", type: "compaction", auto: true })?.kind).toBe("compaction");
  });

  it("ignores file/agent/subtask/step parts", () => {
    for (const type of ["file", "agent", "subtask", "step-start", "step-finish", "snapshot", "retry"]) {
      expect(mapPart({ id: "x", type })).toBeNull();
    }
  });

  it("derives toolKind from the tool name", () => {
    expect(toolKind("bash")).toBe("shell");
    expect(toolKind("write")).toBe("edit");
    expect(toolKind("read")).toBe("read");
    expect(toolKind("webfetch")).toBe("fetch");
    expect(toolKind("grep")).toBe("search");
    expect(toolKind("task")).toBe("task");
    expect(toolKind("github_create_issue")).toBe("mcp");
    expect(toolKind("frobnicate")).toBe("other");
  });

  it("maps todos to plan entries with status normalization", () => {
    const entries = mapPlanEntries([
      { content: "scout", status: "completed" },
      { content: "build", status: "in_progress" },
      { content: "ship", status: "pending" },
    ]);
    expect(entries).toEqual([
      { text: "scout", status: "completed" },
      { text: "build", status: "running" },
      { text: "ship", status: "pending" },
    ]);
  });

  it("maps message tokens to AgentUsage shape (cache.read -> cacheReadTokens)", () => {
    const u = mapTokens({ total: 100, input: 60, output: 40, reasoning: 5, cache: { read: 20, write: 1 } });
    expect(u).toEqual({ totalTokens: 100, inputTokens: 60, outputTokens: 40, reasoningTokens: 5, cacheReadTokens: 20 });
  });

  // opencode's real AssistantMessage.tokens (packages/sdk/js/src/gen/types.gen.ts)
  // never carries a `total` field — only input/output/reasoning/cache.{read,write}.
  // opencode's own overflow detection (session/overflow.ts) derives total the same
  // way: `tokens.total || input + output + cache.read + cache.write`.
  it("derives totalTokens from the leaf counters when total is absent (real opencode shape)", () => {
    const u = mapTokens({ input: 60, output: 40, reasoning: 5, cache: { read: 20, write: 1 } });
    expect(u.totalTokens).toBe(60 + 40 + 20 + 1);
  });

  it("maps a named opencode error to a category", () => {
    expect(mapOpencodeError({ name: "MessageOutputLengthError", data: { message: "too long" } }).category).toBe("context_overflow");
    expect(mapOpencodeError("boom").category).toBe("unknown");
  });

  // OpenCode 2.2.6 reports a provider's 401 as `{ type: "provider.auth", ... }`.
  // As "unknown" it would park the turn as transient and nudge a turn that only
  // a new credential can fix.
  it("classifies an OpenCode 2 execution failure by its error type", () => {
    const failed = (error: object) => new OpencodeV2Events().normalize({
      type: "session.execution.failed", id: "evt_fixture", created: 1, data: { sessionID: "ses_fixture", error },
    } as unknown as OpenCodeEvent)[0]!.properties.error;
    const auth = failed({ type: "provider.auth", message: "Invalid API key provided", status: 401,
      response: { body: "{\"error\":{\"code\":\"invalid_api_key\"}}" } });
    expect(mapOpencodeError(auth)).toMatchObject({ category: "auth", message: "Invalid API key provided" });
    expect(mapOpencodeError(failed({ type: "aborted", message: "Aborted" })).category).toBe("aborted");
    expect(mapOpencodeError(failed({ type: "provider.transport", message: "socket hang up" })).category).toBe("unknown");
  });

  // OpenCode 2.4.6+ splits an OpenCode Go 403 whose body names a refusal reason
  // and workspace (paused, lapsed or ended subscription) out of provider.auth.
  // Shape from the 2.5.1 binary's provider-error mapper; values are synthetic.
  it("keeps an OpenCode Go subscription refusal out of the transient path", () => {
    const failed = (error: object) => new OpencodeV2Events().normalize({
      type: "session.execution.failed", id: "evt_fixture", created: 1, data: { sessionID: "ses_fixture", error },
    } as unknown as OpenCodeEvent)[0]!.properties.error;
    const refused = failed({ type: "provider.go-access", message: "Your OpenCode Go subscription is paused", status: 403,
      response: { body: "{\"reason\":\"paused\",\"workspace\":\"wrk_fixture\"}" } });
    expect(mapOpencodeError(refused)).toMatchObject({ category: "auth", retryable: false, message: "Your OpenCode Go subscription is paused" });
  });

  it("fixes toolKind for subagent, apply_patch and web search tools", () => {
    expect(toolKind("subagent")).toBe("task");
    expect(toolKind("apply_patch")).toBe("edit");
    expect(toolKind("websearch")).toBe("search");
    expect(toolKind("codesearch")).toBe("search");
  });

  describe("opencodeToolDisplay", () => {
    const cwd = "/work/proj";
    const d = (name: string, input: unknown) => opencodeToolDisplay(name, input, cwd);

    it("is undefined without input or a required field", () => {
      expect(d("read", undefined)).toBeUndefined();
      expect(d("read", {})).toBeUndefined();
      expect(d("bash", {})).toBeUndefined();
      expect(d("grep", { path: "src" })).toBeUndefined();
      expect(d("webfetch", {})).toBeUndefined();
      expect(d("frobnicate", {})).toBeUndefined();
      expect(mapPart({ id: "t", type: "tool", tool: "read", state: { status: "pending" } })?.display).toBeUndefined();
    });

    it("reads both path keys relative to the project", () => {
      expect(d("read", { filePath: "/work/proj/src/a.ts" })).toEqual({ action: "read", target: "src/a.ts" });
      expect(d("write", { path: "/work/proj/b.ts" })).toEqual({ action: "write", target: "b.ts" });
      expect(d("edit", { filePath: "c.ts" })).toEqual({ action: "edit", target: "c.ts" });
    });

    it("maps search, list, fetch, web, task, todo and ask", () => {
      expect(d("grep", { pattern: "foo", path: "/work/proj/src" })).toEqual({ action: "search", target: "foo", scope: "src" });
      expect(d("glob", { pattern: "*.ts", include: "src" })).toEqual({ action: "search", target: "*.ts", scope: "src" });
      expect(d("list", {})).toEqual({ action: "list", target: "." });
      expect(d("ls", { path: "/work/proj/lib" })).toEqual({ action: "list", target: "lib" });
      expect(d("webfetch", { url: "https://x.dev" })).toEqual({ action: "fetch", target: "https://x.dev" });
      expect(d("websearch", { query: "bun test" })).toEqual({ action: "web", target: "bun test" });
      expect(d("task", { description: "Find usages" })).toEqual({ action: "task", target: "Find usages" });
      expect(d("todowrite", { todos: [] })).toEqual({ action: "todo" });
      expect(d("question", {})).toEqual({ action: "ask" });
    });

    it("classifies shell commands", () => {
      expect(d("bash", { command: "bun test" })?.action).toBe("run");
      expect(d("bash", { command: "bun test", description: "Run tests" })).toMatchObject({ action: "run", summary: "Run tests" });
    });

    it("reads a patch's first file and counts the rest", () => {
      const patch = (...lines: string[]) => ({ patchText: ["*** Begin Patch", ...lines, "*** End Patch"].join("\n") });
      expect(d("apply_patch", patch("*** Update File: /work/proj/a.ts", "@@"))).toEqual({ action: "edit", target: "a.ts" });
      expect(d("patch", patch("*** Add File: b.ts", "*** Delete File: c.ts"))).toEqual({ action: "create", target: "b.ts", more: 1 });
      expect(d("apply_patch", patch("*** Delete File: c.ts"))).toEqual({ action: "delete", target: "c.ts" });
      expect(d("apply_patch", { patchText: "nothing" })).toBeUndefined();
    });

    it("names namespaced tools as calls", () => {
      expect(d("github_create_issue", {})).toEqual({ action: "call", target: "github_create_issue" });
    });

    it("mapPart attaches display and a patch part's files", () => {
      const item = mapPart({ id: "t", type: "tool", tool: "read", state: { status: "completed", input: { filePath: "/work/proj/a.ts" }, title: "ignored" } }, "assistant", { cwd });
      expect(item?.display).toEqual({ action: "read", target: "a.ts" });
      const patch = mapPart({ id: "p", type: "patch", files: ["/work/proj/a.ts", "/work/proj/b.ts"] }, "assistant", { cwd });
      expect(patch?.display).toEqual({ action: "edit", target: "a.ts", more: 1 });
    });
  });
});
