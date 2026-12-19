import { describe, it, expect } from "bun:test";
import { mapThreadItem, mapCodexError, mapTurnStatusToStopReason, mapPlanStepStatus, mapTokenBreakdown } from "../src/agents/codex/mapping";
import { isInterruptRecord } from "../src/agents/codex/transcript";

describe("isInterruptRecord (transcript-confirmed manual interrupt)", () => {
  it("matches turn_aborted with reason interrupted", () => {
    expect(isInterruptRecord({
      type: "event_msg",
      payload: { type: "turn_aborted", reason: "interrupted", turn_id: "t1", duration_ms: 36 },
    })).toBe(true);
  });

  it("rejects other event_msg types", () => {
    expect(isInterruptRecord({ type: "event_msg", payload: { type: "agent_message" } })).toBe(false);
  });

  it("rejects turn_aborted with a different reason", () => {
    expect(isInterruptRecord({ type: "event_msg", payload: { type: "turn_aborted", reason: "replaced" } })).toBe(false);
  });

  it("treats an absent reason as no match", () => {
    expect(isInterruptRecord({ type: "event_msg", payload: { type: "turn_aborted" } })).toBe(false);
  });

  it("rejects a record that is not an event_msg at all, or is malformed", () => {
    expect(isInterruptRecord({ type: "response_item", payload: { type: "turn_aborted", reason: "interrupted" } })).toBe(false);
    expect(isInterruptRecord(null)).toBe(false);
    expect(isInterruptRecord({ type: "event_msg" })).toBe(false);
  });
});

describe("mapThreadItem", () => {
  it("maps agentMessage -> message item", () => {
    const item = mapThreadItem({ type: "agentMessage", id: "i1", text: "hello" });
    expect(item).toEqual({ itemId: "i1", kind: "message", role: "assistant", text: "hello" });
  });

  describe("agentMessage moderation", () => {
    const moderated = (display: unknown, moderatedFlag = true) => mapThreadItem({
      type: "agentMessage", id: "m1", text: "ORIGINAL ANSWER",
      moderation: { moderated: moderatedFlag, display },
    });

    it("shows the original text for display show, null display and no moderation", () => {
      expect(moderated({ mode: "show", version: 1, trustedContacts: "skip" })?.text).toBe("ORIGINAL ANSWER");
      expect(moderated(null)?.text).toBe("ORIGINAL ANSWER");
      expect(mapThreadItem({ type: "agentMessage", id: "m1", text: "ORIGINAL ANSWER", moderation: null })?.text)
        .toBe("ORIGINAL ANSWER");
    });

    it("hide shows the helpline replacement instead of the original text", () => {
      const item = moderated({ mode: "hide", version: 1, replacement: { kind: "wellbeingPromptHelpline" } });
      expect(item).toEqual({
        itemId: "m1", kind: "message", role: "assistant",
        text: "Codex hid this answer. If you are going through a hard time, you can talk to someone at a helpline: https://findahelpline.com",
      });
    });

    it("hide with an unknown replacement still withholds the original text", () => {
      expect(moderated({ mode: "hide", version: 1, replacement: { kind: "somethingNew" } })?.text)
        .toBe("Codex hid this answer.");
    });

    it("block shows the reason instead of the original text", () => {
      expect(moderated({ mode: "block", version: 1, reason: { kind: "protection", protectionType: "x" } })?.text)
        .toBe("Codex blocked this answer under its safety policy.");
      expect(moderated({ mode: "block", version: 1, reason: { kind: "cyber", trustedAccess: null } })?.text)
        .toBe("Codex blocked this answer under its cybersecurity policy.");
    });

    it("block with an unknown or missing reason still withholds the original text", () => {
      expect(moderated({ mode: "block", version: 1, reason: { kind: "constructor" } })?.text).toBe("Codex blocked this answer.");
      expect(moderated({ mode: "block", version: 1 })?.text).toBe("Codex blocked this answer.");
    });

    it("an unknown display mode withholds a moderated answer and shows an unmoderated one", () => {
      expect(moderated({ mode: "redact", version: 2 })?.text).toBe("Codex hid this answer.");
      expect(moderated({ mode: "redact", version: 2 }, false)?.text).toBe("ORIGINAL ANSWER");
    });
  });

  it("maps reasoning -> reasoning item (joins content)", () => {
    const item = mapThreadItem({ type: "reasoning", id: "i2", summary: ["s"], content: ["a", "b"] });
    expect(item?.kind).toBe("reasoning");
    expect(item?.text).toBe("ab");
  });

  it("maps commandExecution -> tool_call(shell) with terminal content + running status", () => {
    const item = mapThreadItem({
      type: "commandExecution", id: "i3", command: "ls", status: "inProgress", aggregatedOutput: "out", exitCode: null,
    });
    expect(item?.kind).toBe("tool_call");
    expect(item?.toolKind).toBe("shell");
    expect(item?.status).toBe("running");
    expect(item?.content?.[0]).toEqual({ type: "terminal", data: "out" });
  });

  it("maps fileChange -> tool_call(edit) with diff content + completed status", () => {
    const item = mapThreadItem({
      type: "fileChange", id: "i4", status: "completed",
      changes: [{ path: "a.ts", kind: { type: "update" }, diff: "@@ -1 +1 @@" }],
    });
    expect(item?.toolKind).toBe("edit");
    expect(item?.status).toBe("completed");
    expect(item?.content?.[0]).toEqual({ type: "diff", path: "a.ts", newText: "@@ -1 +1 @@" });
  });

  it("maps failed mcpToolCall -> tool_call(mcp) status error", () => {
    const item = mapThreadItem({ type: "mcpToolCall", id: "i5", server: "s", tool: "t", status: "failed" });
    expect(item?.toolKind).toBe("mcp");
    expect(item?.status).toBe("error");
  });

  it("ignores the text-blob plan item (driver folds it into the synthetic plan) and maps contextCompaction", () => {
    expect(mapThreadItem({ type: "plan", id: "i6", text: "- step" })).toBeNull();
    expect(mapThreadItem({ type: "contextCompaction", id: "i7" })?.kind).toBe("compaction");
  });

  it("maps collabAgentToolCall(spawnAgent) -> subtask running with parent ref", () => {
    const item = mapThreadItem({
      type: "collabAgentToolCall", id: "i8", tool: "spawnAgent", status: "inProgress",
      senderThreadId: "root", receiverThreadIds: ["child"],
    });
    expect(item?.kind).toBe("subtask");
    expect(item?.status).toBe("running");
    expect(item?.agent).toBe("child"); // first receiver thread id, not the sender
  });

  it("maps userMessage content parts to a user message", () => {
    const item = mapThreadItem({
      type: "userMessage", id: "u1",
      content: [
        { type: "text", text: "fix this " },
        { type: "image", url: "https://x.test/a.png" },
        { type: "localImage", path: "/tmp/b.png" },
        { type: "skill", name: "review", path: "/s" },
        { type: "mention", name: "main.rs", path: "src/main.rs" },
      ],
    });
    expect(item).toEqual({
      itemId: "u1", kind: "message", role: "user",
      text: "fix this [image] [image] @review @main.rs",
    });
  });

  it("maps webSearch, imageView and imageGeneration to tool_call items", () => {
    expect(mapThreadItem({ type: "webSearch", id: "w1", query: "bun test" })).toEqual({
      itemId: "w1", kind: "tool_call", toolKind: "search", title: "bun test",
      display: { action: "web", target: "bun test" },
    });
    expect(mapThreadItem({ type: "imageView", id: "v1", path: "/tmp/x.png" })).toEqual({
      itemId: "v1", kind: "tool_call", toolKind: "read", title: "/tmp/x.png",
      display: { action: "view", target: "/tmp/x.png" },
    });
    expect(mapThreadItem({ type: "imageGeneration", id: "g1", status: "completed", revisedPrompt: "a cat" })).toEqual({
      itemId: "g1", kind: "tool_call", toolKind: "image", status: "completed", title: "a cat",
    });
  });

  it("passes unknown item kinds through generically without raw payloads", () => {
    const item = mapThreadItem({ type: "hookPrompt", id: "h1", text: "hook says hi", payload: { big: "blob" } });
    expect(item).toEqual({ itemId: "h1", kind: "hookPrompt", text: "hook says hi" });
    const noText = mapThreadItem({ type: "sleep", id: "s1", durationMs: 5 });
    expect(noText).toEqual({ itemId: "s1", kind: "sleep" });
  });

  it("still ignores plan items (driver-owned)", () => {
    expect(mapThreadItem({ type: "plan", id: "p1", text: "plan blob" })).toBeNull();
  });

  it("joins reasoning summary parts with a blank line", () => {
    const item = mapThreadItem({ type: "reasoning", id: "r1", summary: ["part one", "part two"], content: [] });
    expect(item?.text).toBe("part one\n\npart two");
  });
});

describe("mapPlanStepStatus / mapTokenBreakdown", () => {
  it("normalizes plan step status (inProgress -> running)", () => {
    expect(mapPlanStepStatus("inProgress")).toBe("running");
    expect(mapPlanStepStatus("completed")).toBe("completed");
    expect(mapPlanStepStatus(undefined)).toBe("pending");
  });

  it("maps codex token breakdown, renaming cachedInputTokens -> cacheReadTokens", () => {
    const b = mapTokenBreakdown({
      totalTokens: 100, inputTokens: 60, outputTokens: 40,
      cachedInputTokens: 25, reasoningOutputTokens: 10,
    });
    expect(b).toEqual({
      totalTokens: 100, inputTokens: 60, outputTokens: 40,
      cacheReadTokens: 25, reasoningTokens: 10,
    });
    expect(mapTokenBreakdown(undefined)).toEqual({});
  });
});

describe("mapCodexError", () => {
  it("maps serverOverloaded -> server_error retryable", () => {
    const e = mapCodexError("serverOverloaded", "overloaded");
    expect(e.category).toBe("server_error");
    expect(e.retryable).toBe(true);
  });
  // Wire shapes as `codex app-server generate-ts` declares CodexErrorInfo
  // (0.164-0.167): unit variants are bare strings, variants with data are
  // externally tagged.
  it("forwards httpStatusCode from an externally tagged variant", () => {
    const e = mapCodexError({ httpConnectionFailed: { httpStatusCode: 502 } }, "conn");
    expect(e.category).toBe("network");
    expect(e.retryable).toBe(true);
    expect(e.httpStatus).toBe(502);
  });
  it("leaves httpStatus unset when the variant carries null", () => {
    const e = mapCodexError({ responseStreamDisconnected: { httpStatusCode: null } }, "dropped");
    expect(e.category).toBe("network");
    expect(e.httpStatus).toBeUndefined();
  });
  it("maps rateLimitExceeded -> rate_limited retryable", () => {
    const e = mapCodexError("rateLimitExceeded", "rl");
    expect(e.category).toBe("rate_limited");
    expect(e.retryable).toBe(true);
  });
  it("maps sessionBudgetExceeded -> quota_exceeded not retryable", () => {
    const e = mapCodexError("sessionBudgetExceeded", "budget");
    expect(e.category).toBe("quota_exceeded");
    expect(e.retryable).toBe(false);
  });
  it("maps contextWindowExceeded -> context_overflow not retryable", () => {
    const e = mapCodexError("contextWindowExceeded", "ctx");
    expect(e.category).toBe("context_overflow");
    expect(e.retryable).toBe(false);
  });
});

describe("mapTurnStatusToStopReason", () => {
  it("maps codex turn statuses", () => {
    expect(mapTurnStatusToStopReason("completed")).toBe("end_turn");
    expect(mapTurnStatusToStopReason("interrupted")).toBe("cancelled");
    expect(mapTurnStatusToStopReason("failed")).toBe("error");
  });
});

describe("mapThreadItem display", () => {
  const exec = (over: Record<string, unknown>) => mapThreadItem(
    { type: "commandExecution", id: "c1", status: "completed", cwd: "/proj", ...over },
    { cwd: "/proj" },
  )?.display;

  it("maps a single read action", () => {
    expect(exec({
      command: "/bin/zsh -lc \"cat /proj/src/a.ts\"",
      commandActions: [{ type: "read", command: "cat /proj/src/a.ts", name: "a.ts", path: "/proj/src/a.ts" }],
    })).toEqual({ action: "read", target: "src/a.ts" });
  });

  it("maps listFiles, defaulting the path to the project", () => {
    expect(exec({ command: "ls", commandActions: [{ type: "listFiles", command: "ls", path: null }] }))
      .toEqual({ action: "list", target: "." });
    expect(exec({ command: "ls src", commandActions: [{ type: "listFiles", command: "ls src", path: "/proj/src" }] }))
      .toEqual({ action: "list", target: "src" });
  });

  it("maps search with and without a query", () => {
    expect(exec({
      command: "rg foo src",
      commandActions: [{ type: "search", command: "rg foo src", query: "foo", path: "/proj/src" }],
    })).toEqual({ action: "search", target: "foo", scope: "src" });
    expect(exec({
      command: "rg --files",
      commandActions: [{ type: "search", command: "rg --files", query: null, path: null }],
    })).toEqual({ action: "list", target: "." });
  });

  it("falls back to the classifier when codex says unknown", () => {
    expect(exec({
      command: "cat a.ts",
      commandActions: [{ type: "unknown", command: "cat a.ts" }],
    })).toEqual({ action: "read", target: "a.ts" });
    expect(exec({
      command: "bun test",
      commandActions: [{ type: "unknown", command: "bun test" }],
    })).toEqual({ action: "run", target: "bun test" });
  });

  it("uses the classifier when commandActions is absent", () => {
    expect(exec({ command: "/bin/zsh -lc \"cat src/a.ts\"" })).toEqual({ action: "read", target: "src/a.ts" });
  });

  it("appends a count when codex split the command into several actions", () => {
    expect(exec({
      command: "cat a.ts && cat b.ts",
      commandActions: [
        { type: "read", command: "cat a.ts", name: "a.ts", path: "/proj/a.ts" },
        { type: "read", command: "cat b.ts", name: "b.ts", path: "/proj/b.ts" },
      ],
    })).toEqual({ action: "read", target: "a.ts", more: 1 });
  });

  it("does not trust a known action whose script redirects", () => {
    expect(exec({
      command: "cat a > b",
      commandActions: [{ type: "read", command: "cat a > b", name: "a", path: "a" }],
    })).toEqual({ action: "run", target: "cat a > b" });
    expect(exec({
      command: "cat \"$(rm x)\"",
      commandActions: [{ type: "read", command: "cat \"$(rm x)\"", name: "x", path: "x" }],
    })).toEqual({ action: "run", target: "cat \"$(rm x)\"" });
  });

  it("does not trust codex's summary of a pipeline that writes or executes", () => {
    const cases: [string, any][] = [
      ["rg -l foo | xargs rm", { type: "search", command: "rg -l foo", query: "foo", path: null }],
      ["find . -name '*.tmp' -delete", { type: "search", command: "find .", query: null, path: null }],
      ["cat a | tee b", { type: "read", command: "cat a", name: "a", path: "a" }],
      ["cat a | awk '{system(\"rm x\")}'", { type: "read", command: "cat a", name: "a", path: "a" }],
    ];
    for (const [command, act] of cases) {
      expect(exec({ command: `/bin/zsh -lc "${command.replace(/"/g, '\\"')}"`, commandActions: [act] })?.action)
        .toBe("run");
    }
  });

  it("reads a PowerShell script on a drive-letter cwd as Windows", () => {
    expect(mapThreadItem({
      type: "commandExecution", id: "c2", cwd: "C:\\Repo",
      command: "type a.ts", commandActions: [{ type: "unknown", command: "type a.ts" }],
    })?.display).toEqual({ action: "read", target: "a.ts" });
    expect(mapThreadItem({
      type: "commandExecution", id: "c3", cwd: "/repo", command: "type a.ts",
    })?.display).toEqual({ action: "run", target: "type a.ts" });
    expect(exec({
      command: "powershell.exe -NoProfile -Command 'Get-Content a.ts'",
      commandActions: [{ type: "unknown", command: "Get-Content a.ts" }],
    })).toEqual({ action: "read", target: "a.ts" });
  });

  it("summarises a heredoc command as a run of its first line", () => {
    const command = "/bin/zsh -lc \"cd site\ncat > index.html <<'EOF'\n<html></html>\nEOF\"";
    expect(exec({ command })).toEqual({ action: "run", target: "cd site …" });
  });

  it("leaves title and rawInput alone", () => {
    const item = mapThreadItem({ type: "commandExecution", id: "c4", command: "cat a.ts", cwd: "/proj" });
    expect(item?.title).toBe("cat a.ts");
    expect(item?.rawInput).toEqual({ command: "cat a.ts", cwd: "/proj" });
  });

  it("maps fileChange by kind", () => {
    const fc = (changes: any[]) => mapThreadItem({ type: "fileChange", id: "f", changes }, { cwd: "/proj" })?.display;
    expect(fc([{ path: "/proj/a.ts", kind: { type: "add" }, diff: "" }])).toEqual({ action: "create", target: "a.ts" });
    expect(fc([{ path: "/proj/a.ts", kind: { type: "delete" }, diff: "" }])).toEqual({ action: "delete", target: "a.ts" });
    expect(fc([{ path: "/proj/a.ts", kind: { type: "update", move_path: null }, diff: "" }]))
      .toEqual({ action: "edit", target: "a.ts" });
    expect(fc([{ path: "/proj/a.ts", kind: { type: "update", move_path: "/proj/b.ts" }, diff: "" }]))
      .toEqual({ action: "move", target: "a.ts", scope: "b.ts" });
    expect(fc([
      { path: "/proj/a.ts", kind: { type: "add" }, diff: "" },
      { path: "/proj/b.ts", kind: { type: "add" }, diff: "" },
      { path: "/proj/c.ts", kind: { type: "add" }, diff: "" },
    ])).toEqual({ action: "create", target: "a.ts", more: 2 });
    expect(fc([
      { path: "/proj/a.ts", kind: { type: "add" }, diff: "" },
      { path: "/proj/b.ts", kind: { type: "delete" }, diff: "" },
    ])).toEqual({ action: "edit", target: "a.ts", more: 1 });
    expect(fc([])).toBeUndefined();
  });

  it("maps mcpToolCall", () => {
    expect(mapThreadItem({ type: "mcpToolCall", id: "m", server: "s", tool: "t" })?.display)
      .toEqual({ action: "call", target: "s/t" });
  });

  it("maps webSearch page actions to a fetch in either casing", () => {
    const ws = (action: any, query?: string) => mapThreadItem({ type: "webSearch", id: "w", query, action })?.display;
    expect(ws({ type: "openPage", url: "https://x.test" })).toEqual({ action: "fetch", target: "https://x.test" });
    expect(ws({ type: "open_page", url: "https://x.test" })).toEqual({ action: "fetch", target: "https://x.test" });
    expect(ws({ type: "findInPage", url: "https://y.test", pattern: "p" })).toEqual({ action: "fetch", target: "https://y.test" });
    expect(ws({ type: "search", queries: ["first", "second"] })).toEqual({ action: "web", target: "first" });
    expect(ws({ type: "other" })).toBeUndefined();
  });
});
