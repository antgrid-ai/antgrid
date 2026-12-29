import { describe, it, expect } from "bun:test";
import type { OpenCodeEvent } from "@opencode/client";
import { isFinalOpencodeFailure, mapPart, mapPlanEntries, mapTokens, mapOpencodeError, toolKind, opencodeToolDisplay } from "../src/agents/opencode/mapping";
import { OpencodeV2Events } from "../src/agents/opencode/v2-events";
import { AgentErrorSchema } from "../src/payloads";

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
    expect(mapOpencodeError(failed({ type: "provider.unknown", message: "zork" })).category).toBe("unknown");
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

  describe("OpenCode 2 provider errors", () => {
    const mapped = (error: object) => mapOpencodeError(new OpencodeV2Events().normalize({
      type: "session.execution.failed", id: "evt_fixture", created: 1, data: { sessionID: "ses_fixture", error },
    } as unknown as OpenCodeEvent)[0]!.properties.error);

    const table: Array<[type: string, category: string, retryable: boolean]> = [
      ["provider.auth", "auth", false],
      ["provider.go-access", "auth", false],
      ["provider.rate-limit", "rate_limited", true],
      ["provider.transport", "network", true],
      ["provider.internal", "server_error", true],
      ["provider.timeout", "network", true],
      ["provider.unknown", "unknown", false],
      ["provider.invalid-output", "unknown", false],
      ["provider.no-route", "unknown", false],
      ["provider.unsupported-operation", "unknown", false],
      ["provider.quota", "quota_exceeded", false],
      ["provider.go-limit", "quota_exceeded", false],
      ["provider.free-limit", "quota_exceeded", false],
      ["provider.go-active", "quota_exceeded", false],
      ["provider.budget-limit", "quota_exceeded", false],
      ["provider.model-budget-limit", "quota_exceeded", false],
      ["provider.chatgpt-limit", "quota_exceeded", false],
      ["provider.chatgpt-workspace-limit", "quota_exceeded", false],
      ["provider.content-filter", "content_filter", false],
      ["provider.context-overflow", "context_overflow", false],
      ["provider.invalid-request", "unknown", false],
    ];
    for (const [type, category, retryable] of table) {
      it(`${type} -> ${category}, ${retryable ? "retryable" : "not retryable"}`, () => {
        const error = mapped({ type, message: "Provider said no" });
        expect(error).toMatchObject({ category, retryable, message: "Provider said no", provider: "opencode" });
        expect(AgentErrorSchema.safeParse(error).success).toBe(true);
      });
    }

    it("carries the wait the provider asked for", () => {
      expect(mapped({ type: "provider.rate-limit", message: "slow down", status: 429, retryAfterMs: 45_000 }).retryAfterMs).toBe(45_000);
      expect(mapped({ type: "provider.rate-limit", message: "slow down", status: 429 })).not.toHaveProperty("retryAfterMs");
    });

    it("carries the wait a server outage asked for", () => {
      expect(mapped({ type: "provider.internal", message: "mock 503", status: 503, retryAfterMs: 30_000 }))
        .toMatchObject({ category: "server_error", retryable: true, retryAfterMs: 30_000 });
    });

    // Every other provider.transport failure can pass on its own. OpenCode 2.7.0
    // does not retry these, and adds its own advice after the message.
    it("does not offer to wait out a certificate failure", () => {
      for (const message of [
        "DEPTH_ZERO_SELF_SIGNED_CERT: self signed certificate\n\nIf this certificate is trusted elsewhere, the OpenCode background service may have started before it changed.",
        "CERT_HAS_EXPIRED: certificate has expired",
        "unable to get local issuer: certificate verify failed",
        "ERR_TLS_CERT_ALTNAME_INVALID: Hostname/IP does not match certificate's altnames",
      ]) {
        const error = mapped({ type: "provider.transport", message });
        expect(error).toMatchObject({ category: "unknown", retryable: false });
        expect(isFinalOpencodeFailure({ name: "provider.transport" }, error.category)).toBe(true);
      }
      expect(isFinalOpencodeFailure({ name: "provider.transport" }, "network")).toBe(false);
    });

    it("reads a reply that was cut off as a lost connection, and one that does not decode as unknown", () => {
      const output = (message: string) => mapped({ type: "provider.invalid-output", message });
      for (const message of [
        "OpenAI Chat stream ended without finish_reason",
        "Mistral Chat stream ended without finish_reason",
        "The provider response ended unexpectedly.",
      ]) expect(output(message)).toMatchObject({ category: "network", retryable: true });
      expect(output("Invalid mock/chat-completions stream event")).toMatchObject({ category: "unknown", retryable: false });
      expect(output("The provider response ended with an unknown finish reason.")).toMatchObject({ category: "unknown", retryable: false });
    });

    const invalid = (message: string, body?: unknown, status = 400) => mapped({
      type: "provider.invalid-request", message, status,
      ...(body === undefined ? {} : { response: { body: typeof body === "string" ? body : JSON.stringify(body) } }),
    }).category;

    it("reads an invalid request as a context overflow when the provider's code says so", () => {
      expect(invalid("Bad request", { error: { message: "Bad request", code: "context_length_exceeded" } })).toBe("context_overflow");
      expect(invalid("Bad request", { error: { type: "model_context_window_exceeded" } })).toBe("context_overflow");
    });

    it("reads an invalid request as a context overflow when its message says so", () => {
      for (const message of [
        "This model's maximum context length is 131072 tokens. However, your messages resulted in 140000 tokens.",
        "Your input exceeds the context window of this model. Please adjust your input and try again.",
        "prompt is too long: 210000 tokens > 200000 maximum",
        "The input token count (1200000) exceeds the maximum number of tokens allowed (1048576).",
        "The input (516368 tokens) is longer than the model's context length (262144 tokens).",
        "[400003] Input tokens exceed the model context limit.",
        "Input is too long for requested model.",
        "This model's maximum prompt length is 131072 but the request contains 537812 tokens.",
        "prompt token count of 135000 exceeds the limit of 128000",
        "Invalid request: Your request exceeded model token limit: 262144 (requested: 263000)",
        "tokens in request more than max tokens allowed",
        "Prompt contains 40000 tokens, too large for model with 32768 maximum context length",
        "Range of input length should be [1, 98304]",
        "The number of tokens to keep from the initial prompt is greater than the context length.",
        "Input length 40000 exceeds the model's context length",
        "Requested input length 40000 exceeds maximum input length 32768",
        "Prompt has 9,000 tokens, but the configured context size is 8,192 tokens",
      ]) expect([message, invalid(message)]).toEqual([message, "context_overflow"]);
      expect(invalid("The estimated number of input and maximum output tokens (900047) exceeded this model context window limit (32000).", undefined, 413))
        .toBe("context_overflow");
    });

    it("leaves every other invalid request unknown", () => {
      expect(invalid("The model `gpt-nope` does not exist", { error: { code: "model_not_found" } })).toBe("unknown");
      expect(invalid("Unsupported parameter: 'temperature'", { error: { code: "unsupported_parameter" } })).toBe("unknown");
      expect(invalid("messages.0.content: too many images")).toBe("unknown");
      expect(invalid("max_tokens must be less than or equal to 4096")).toBe("unknown");
      for (const message of [
        "Too many tokens per day, please wait before trying again",
        "Request size 12582912 bytes exceeds the limit of 10485760 bytes",
        "Image exceeds the limit of 5 MB",
        "The number of images (120) exceeds the limit of 100",
        "max_tokens 65536 exceeds the limit of 8192",
        "temperature 3 exceeds the limit of 2",
        "This request exceeds the limit of 30000 input tokens per minute",
        "max_tokens is greater than the context length",
      ]) expect([message, invalid(message), invalid(message, undefined, 413)]).toEqual([message, "unknown", "unknown"]);
      // An oversized body behind the overflow code.
      expect(invalid("Request bodies must be at most 64 MiB", { error: { code: "context_length_exceeded" } }, 413)).toBe("unknown");
      // The user's own words, echoed in a validation error.
      const echoed = 'why did I get {"code":"context_length_exceeded"} and "prompt is too long"?';
      expect(invalid("Invalid value for 'input'", { error: { code: "invalid_value", input: echoed } })).toBe("unknown");
    });

    it("reads a very long message without holding up the bridge", () => {
      const started = performance.now();
      expect(invalid("input length exceeds ".repeat(5_000))).toBe("unknown");
      expect(performance.now() - started).toBeLessThan(2_000);
    });

    it("does not read another failure's wording as a context overflow", () => {
      expect(mapped({ type: "provider.unknown", message: "prompt is too long" }).category).toBe("unknown");
    });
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
