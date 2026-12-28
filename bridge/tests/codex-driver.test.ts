import { describe, it, expect } from "bun:test";
import { CodexDriver, type CodexEndpoint } from "../../packages/antgrid-agents/src/agents/codex/chat-backend";
import { createDriver } from "../../packages/antgrid-agents/src/agents/codex/driver";
import { MEMORY_AGENT_GUIDANCE } from "../../packages/antgrid-agents/src/memory-guidance";
import type { AbMessage } from "../src/protocol";

// Fake endpoint: capture outbound, let the test fire notifications/requests.
// opts.onRequest, when given, overrides the default canned responses per call
// (used by the resume test to script thread/resume without touching every
// other case's fixed response table).
function makeFakeEndpoint(opts?: { onRequest?: (method: string, params: any) => any }) {
  const requests: Array<{ method: string; params: any }> = [];
  const notifs = new Map<string, (p: any) => void>();
  const reqHandlers = new Map<string, (p: any, rpcId?: number | string) => any>();
  const responses: Record<string, any> = {
    "thread/start": {
      thread: { id: "th1" },
      model: "gpt-5.2",
      reasoningEffort: "medium",
      activePermissionProfile: { id: ":workspace" },
    },
    "turn/start": { turn: { id: "tn1" } },
    "turn/interrupt": {},
    "thread/compact/start": {},
    "initialize": { userAgent: "codex" },
    "model/list": { data: [
      { id: "gpt-5.2", model: "gpt-5.2", displayName: "GPT-5.2", isDefault: true,
        supportedReasoningEfforts: [{ reasoningEffort: "low" }, { reasoningEffort: "high" }],
        defaultReasoningEffort: "medium" },
      { id: "hidden-x", model: "hidden-x", displayName: "Hidden", hidden: true },
    ] },
    "permissionProfile/list": { data: [
      { id: ":workspace", allowed: true },
      { id: ":danger-full-access", allowed: true },
      { id: "locked", description: "not allowed", allowed: false },
    ] },
    "skills/list": { data: [
      { cwd: "/x", skills: [{ name: "code-review", description: "Review changes", path: "/x/.codex/skills/code-review", enabled: true }], errors: [] },
    ] },
  };
  let closeHandler: (() => void) | undefined;
  const ep: CodexEndpoint = {
    request: async (method, params) => {
      requests.push({ method, params });
      if (opts?.onRequest) return opts.onRequest(method, params);
      return responses[method] ?? {};
    },
    notify: () => {},
    onNotification: (m, h) => { notifs.set(m, h); },
    onRequest: (m, h) => { reqHandlers.set(m, h as any); },
    onClose: (h) => { closeHandler = h; },
    dispose: () => {},
  };
  return {
    ep,
    requests,
    fire: (m: string, p: any) => notifs.get(m)?.(p),
    reqHandlers,
    close: () => closeHandler?.(),
  };
}

async function startedDriver() {
  const { ep, requests, fire, reqHandlers, close } = makeFakeEndpoint();
  const sent: AbMessage[] = [];
  const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: (m) => sent.push(m), cwd: "/x" });
  await driver.start();
  return { driver, ep, requests, fire, reqHandlers, sent, close };
}

describe("CodexDriver", () => {
  it("initializes and starts a thread on start()", async () => {
    const { requests } = await startedDriver();
    // Capability discovery (model/list etc.) is dispatched fire-and-forget from
    // inside start(), so its requests land before start() resolves too.
    expect(requests.map((r) => r.method).slice(0, 2)).toEqual(["initialize", "thread/start"]);
  });

  it("prompt() sends turn/start with the text as input", async () => {
    const { driver, requests } = await startedDriver();
    await driver.prompt("hello");
    const turn = requests.find((r) => r.method === "turn/start");
    expect(turn?.params.threadId).toBe("th1");
    expect(turn?.params.input[0]).toEqual({ type: "text", text: "hello" });
  });

  it("emits agent:turn-start on turn/started and agent:turn-end on turn/completed", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("turn/completed", { threadId: "th1", turn: { id: "tn1", status: "completed" } });
    expect(sent.find((m) => m.type === "agent:turn-start")).toBeDefined();
    const end = sent.find((m) => m.type === "agent:turn-end");
    expect(end?.type).toBe("agent:turn-end");
    if (end?.type === "agent:turn-end") expect(end.stopReason).toBe("end_turn");
  });

  it("emits an error agent:turn-end when codex closes mid-turn (no turn/completed)", async () => {
    const { fire, sent, close } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    // codex process exits before turn/completed — the endpoint's stdout closes.
    close();
    const end = sent.find((m) => m.type === "agent:turn-end");
    expect(end?.type).toBe("agent:turn-end");
    if (end?.type === "agent:turn-end") {
      expect(end.turnId).toBe("tn1");
      expect(end.stopReason).toBe("error");
      expect(end.error).toBeDefined();
    }
  });

  it("does not emit a turn-end on close when idle (no active turn)", async () => {
    const { sent, close } = await startedDriver();
    close();
    expect(sent.find((m) => m.type === "agent:turn-end")).toBeUndefined();
  });

  it("emits agent:item-added on item/started and agent:item-updated on item/completed", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("item/started", { threadId: "th1", turnId: "tn1", item: { type: "agentMessage", id: "i1", text: "" } });
    fire("item/completed", { threadId: "th1", turnId: "tn1", item: { type: "agentMessage", id: "i1", text: "done" } });
    expect(sent.find((m) => m.type === "agent:item-added")).toBeDefined();
    const upd = sent.find((m) => m.type === "agent:item-updated");
    expect(upd?.type).toBe("agent:item-updated");
    if (upd?.type === "agent:item-updated") expect(upd.item.text).toBe("done");
  });

  it("emits agent:item-delta on agentMessage deltas in arrival order", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("item/agentMessage/delta", { itemId: "i1", turnId: "tn1", delta: "a" });
    fire("item/agentMessage/delta", { itemId: "i1", turnId: "tn1", delta: "b" });
    const deltas = sent.filter((m) => m.type === "agent:item-delta");
    expect(deltas.length).toBe(2);
    if (deltas[0].type === "agent:item-delta" && deltas[1].type === "agent:item-delta") {
      expect(deltas[0].textChunk).toBe("a");
      expect(deltas[1].textChunk).toBe("b");
    }
  });

  it("forwards commandExecution output deltas as agent:item-delta", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("item/commandExecution/outputDelta", { itemId: "i1", turnId: "tn1", delta: "build ok\n" });
    const delta = sent.find((m) => m.type === "agent:item-delta");
    expect(delta?.type).toBe("agent:item-delta");
    if (delta?.type === "agent:item-delta") {
      expect(delta.itemId).toBe("i1");
      expect(delta.textChunk).toBe("build ok\n");
    }
  });

  it("start() rejects with the spawn diagnosis when the endpoint dies with one", async () => {
    const { ep } = makeFakeEndpoint({
      onRequest: () => { throw new Error("endpoint disposed"); },
    });
    const driver = new CodexDriver({
      sessionId: "s1",
      endpoint: ep,
      sendMessage: () => {},
      cwd: "/x",
      diagnoseStartFailure: async () =>
        "Codex is already in use by another app. Close it and try again.",
    });
    await expect(driver.start()).rejects.toThrow(/already in use/);
  });

  it("start() rejects with the original error when there is no diagnosis", async () => {
    const { ep } = makeFakeEndpoint({
      onRequest: () => { throw new Error("endpoint disposed"); },
    });
    const driver = new CodexDriver({
      sessionId: "s1",
      endpoint: ep,
      sendMessage: () => {},
      cwd: "/x",
      diagnoseStartFailure: async () => null,
    });
    await expect(driver.start()).rejects.toThrow("endpoint disposed");
  });

  it("does NOT forward experimental item/plan/delta (would mismatch completed plan)", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("item/plan/delta", { itemId: "i1", turnId: "tn1", delta: "step 1" });
    expect(sent.filter((m) => m.type === "agent:item-delta")).toHaveLength(0);
  });

  it("forwards reasoning content deltas as agent:item-delta", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("item/reasoning/textDelta", { itemId: "r1", turnId: "tn1", delta: "think", contentIndex: 0 });
    const delta = sent.find((m) => m.type === "agent:item-delta");
    expect(delta?.type).toBe("agent:item-delta");
    if (delta?.type === "agent:item-delta") expect(delta.textChunk).toBe("think");
  });

  it("separates summary paragraphs from summaryIndex alone (no summaryPartAdded)", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    // codex may not emit summaryPartAdded; the blank line must still come from
    // the summaryIndex advancing on the text delta itself.
    fire("item/reasoning/summaryTextDelta", { turnId: "tn1", itemId: "r1", delta: "first", summaryIndex: 0 });
    fire("item/reasoning/summaryTextDelta", { turnId: "tn1", itemId: "r1", delta: "second", summaryIndex: 1 });
    const chunks = sent
      .filter((m) => m.type === "agent:item-delta")
      .map((m) => (m.type === "agent:item-delta" ? m.textChunk : ""));
    expect(chunks).toEqual(["first", "\n\n", "second"]);
  });

  it("drops summary deltas once the content channel has claimed an item", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("item/reasoning/textDelta", { turnId: "tn1", itemId: "r1", delta: "raw" });
    fire("item/reasoning/summaryTextDelta", { turnId: "tn1", itemId: "r1", delta: "summary", summaryIndex: 0 });
    const chunks = sent
      .filter((m) => m.type === "agent:item-delta")
      .map((m) => (m.type === "agent:item-delta" ? m.textChunk : ""));
    expect(chunks).toEqual(["raw"]);
  });

  it("drops content deltas once the summary channel has claimed an item", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    // Reverse of the above: summary streams first, so a late content delta must
    // be muted rather than interleaved (the snapshot reconciles the final text).
    fire("item/reasoning/summaryTextDelta", { turnId: "tn1", itemId: "r1", delta: "summary", summaryIndex: 0 });
    fire("item/reasoning/textDelta", { turnId: "tn1", itemId: "r1", delta: "raw" });
    const chunks = sent
      .filter((m) => m.type === "agent:item-delta")
      .map((m) => (m.type === "agent:item-delta" ? m.textChunk : ""));
    expect(chunks).toEqual(["summary"]);
  });

  it("clears the content-channel guard at turn end", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("item/reasoning/textDelta", { turnId: "tn1", itemId: "r1", delta: "raw" });
    fire("turn/completed", { turn: { id: "tn1", status: "completed" } });
    fire("turn/started", { threadId: "th1", turn: { id: "tn2" } });
    fire("item/reasoning/summaryTextDelta", { turnId: "tn2", itemId: "r1", delta: "next-turn summary", summaryIndex: 0 });
    const chunks = sent
      .filter((m) => m.type === "agent:item-delta")
      .map((m) => (m.type === "agent:item-delta" ? m.textChunk : ""));
    expect(chunks).toEqual(["raw", "next-turn summary"]);
  });

  it("emits agent:usage from thread/tokenUsage/updated (renames cached -> cacheRead)", async () => {
    const { fire, sent } = await startedDriver();
    fire("thread/tokenUsage/updated", {
      threadId: "th1", turnId: "tn1",
      tokenUsage: {
        total: { totalTokens: 100, inputTokens: 60, outputTokens: 40, cachedInputTokens: 20, reasoningOutputTokens: 5 },
        last: { totalTokens: 10, inputTokens: 6, outputTokens: 4, cachedInputTokens: 0, reasoningOutputTokens: 0 },
        modelContextWindow: 200000,
      },
    });
    const usage = sent.find((m) => m.type === "agent:usage");
    expect(usage?.type).toBe("agent:usage");
    if (usage?.type === "agent:usage") {
      expect(usage.total.totalTokens).toBe(100);
      expect(usage.total.cacheReadTokens).toBe(20);
      expect(usage.contextWindow).toBe(200000);
    }
  });

  it("emits a structured plan item from turn/plan/updated keyed by plan:<turnId>", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("turn/plan/updated", {
      threadId: "th1", turnId: "tn1", explanation: null,
      plan: [{ step: "scout", status: "completed" }, { step: "build", status: "inProgress" }],
    });
    const plan = sent.find((m) => m.type === "agent:item-updated");
    expect(plan?.type).toBe("agent:item-updated");
    if (plan?.type === "agent:item-updated") {
      expect(plan.itemId).toBe("plan:tn1");
      expect(plan.item.kind).toBe("plan");
      expect(plan.item.entries?.[0]).toEqual({ text: "scout", status: "completed" });
      expect(plan.item.entries?.[1].status).toBe("running");
    }
  });

  it("suppresses the text-blob plan item once a structured plan has arrived for the turn", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("turn/plan/updated", { threadId: "th1", turnId: "tn1", explanation: null, plan: [{ step: "a", status: "pending" }] });
    fire("item/completed", { threadId: "th1", turnId: "tn1", item: { type: "plan", id: "p1", text: "- a" } });
    const plans = sent.filter((m) => m.type === "agent:item-updated" && m.itemId === "plan:tn1");
    // one structured emission; the later text blob is ignored (no duplicate plan row)
    expect(plans).toHaveLength(1);
    expect(sent.some((m) => m.type === "agent:item-updated" && m.itemId === "p1")).toBe(false);
  });

  it("clears structured-plan suppression state on turn/completed (no unbounded growth)", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("turn/plan/updated", { threadId: "th1", turnId: "tn1", explanation: null, plan: [{ step: "a", status: "pending" }] });
    // While the turn is live the text blob is suppressed (structured wins).
    fire("item/completed", { threadId: "th1", turnId: "tn1", item: { type: "plan", id: "p1", text: "- a" } });
    expect(sent.filter((m) => m.type === "agent:item-updated" && m.itemId === "plan:tn1")).toHaveLength(1);
    // turn/completed must drop the turn's suppression entry, else the Set leaks.
    fire("turn/completed", { turn: { id: "tn1", status: "completed" } });
    fire("item/completed", { threadId: "th1", turnId: "tn1", item: { type: "plan", id: "p2", text: "- a" } });
    // Entry gone → the post-turn text blob is emitted, not swallowed by stale state.
    expect(sent.filter((m) => m.type === "agent:item-updated" && m.itemId === "plan:tn1")).toHaveLength(2);
  });

  it("turns a command approval request into agent:permission-request and resolves it", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/commandExecution/requestApproval")!;
    const replyPromise = handler({ threadId: "th1", turnId: "tn1", itemId: "i1", command: "rm -rf /" });
    const perm = sent.find((m) => m.type === "agent:permission-request");
    expect(perm?.type).toBe("agent:permission-request");
    let permissionId = "";
    if (perm?.type === "agent:permission-request") permissionId = perm.permissionId;
    driver.resolvePermission(permissionId, "ok");
    const reply = await replyPromise;
    expect(reply).toEqual({ decision: "accept" });
  });

  it("command approval keeps the title short and carries the command verbatim as detail", async () => {
    const { fire, reqHandlers, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const command = "/bin/zsh -lc \"cd site\ncat > index.html <<'EOF'\n<!doctype html>\n<html></html>\nEOF\"";
    void reqHandlers.get("item/commandExecution/requestApproval")!({ itemId: "i1", command });
    const perm = sent.find((m) => m.type === "agent:permission-request");
    if (perm?.type !== "agent:permission-request") throw new Error("no permission request");
    expect(perm.title).toBe("Run command?");
    expect(perm.detail).toBe(command);
  });

  it("command approval offers allow-for-session and maps it to acceptForSession", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/commandExecution/requestApproval")!;
    const replyPromise = handler({ itemId: "i1", command: "npm i" });
    const perm = sent.find((m) => m.type === "agent:permission-request");
    let permissionId = "";
    if (perm?.type === "agent:permission-request") {
      permissionId = perm.permissionId;
      expect(perm.options.map((o) => o.optionId)).toEqual(["ok", "always", "no"]);
      expect(perm.options.map((o) => o.kind)).toEqual(["allow_once", "allow_always", "reject"]);
    }
    driver.resolvePermission(permissionId, "always");
    expect(await replyPromise).toEqual({ decision: "acceptForSession" });
  });

  it("command approval maps deny to decline", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/commandExecution/requestApproval")!;
    const replyPromise = handler({ itemId: "i1", command: "rm -rf /" });
    const perm = sent.find((m) => m.type === "agent:permission-request");
    if (perm?.type === "agent:permission-request") driver.resolvePermission(perm.permissionId, "no");
    expect(await replyPromise).toEqual({ decision: "decline" });
  });

  // Production codex requests fileChange approval BEFORE emitting item/started
  // (approval → run), so the cached-title path below only engages if that
  // ordering ever changes; the fallback test after it is today's real behavior.
  it("file-change approval title lists the cached changed paths", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    fire("item/started", {
      turnId: "tn1",
      item: {
        type: "fileChange", id: "fc1", status: "inProgress",
        changes: [
          { path: "a.ts", kind: { type: "update" }, diff: "d1" },
          { path: "b.ts", kind: { type: "add" }, diff: "d2" },
        ],
      },
    });
    const handler = reqHandlers.get("item/fileChange/requestApproval")!;
    const replyPromise = handler({ itemId: "fc1" });
    const perm = sent.filter((m) => m.type === "agent:permission-request").at(-1);
    let permissionId = "";
    if (perm?.type === "agent:permission-request") {
      permissionId = perm.permissionId;
      expect(perm.title).toBe("Apply changes to 2 file(s): a.ts, b.ts");
    }
    driver.resolvePermission(permissionId, "ok");
    expect(await replyPromise).toEqual({ decision: "accept" });
  });

  it("file-change approval falls back to the generic title with no cached paths", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/fileChange/requestApproval")!;
    const replyPromise = handler({ itemId: "missing" });
    const perm = sent.find((m) => m.type === "agent:permission-request");
    if (perm?.type === "agent:permission-request") {
      expect(perm.title).toBe("Apply file changes?");
      driver.resolvePermission(perm.permissionId, "no");
    }
    await replyPromise;
  });

  it("permissions approval echoes the requested profile with turn scope on allow", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/permissions/requestApproval")!;
    const profile = { network: { enabled: true }, fileSystem: { write: true } };
    const replyPromise = handler({ itemId: "i1", reason: "needs net", permissions: profile });
    const perm = sent.find((m) => m.type === "agent:permission-request");
    let permissionId = "";
    if (perm?.type === "agent:permission-request") {
      permissionId = perm.permissionId;
      expect(perm.title).toBe("Grant permissions: network, file system");
      expect(perm.reason).toBe("needs net");
      expect(perm.options.map((o) => o.optionId)).toEqual(["ok", "always", "no"]);
    }
    driver.resolvePermission(permissionId, "ok");
    expect(await replyPromise).toEqual({ permissions: profile, scope: "turn" });
  });

  it("permissions approval uses session scope for allow-for-session", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/permissions/requestApproval")!;
    const replyPromise = handler({ itemId: "i1", permissions: { network: { enabled: true } } });
    const perm = sent.find((m) => m.type === "agent:permission-request");
    if (perm?.type === "agent:permission-request") driver.resolvePermission(perm.permissionId, "always");
    expect(await replyPromise).toEqual({ permissions: { network: { enabled: true } }, scope: "session" });
  });

  it("permissions approval denies with an empty grant", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/permissions/requestApproval")!;
    const replyPromise = handler({ itemId: "i1", permissions: { fileSystem: { write: true } } });
    const perm = sent.find((m) => m.type === "agent:permission-request");
    if (perm?.type === "agent:permission-request") {
      expect(perm.title).toBe("Grant permissions: file system");
      driver.resolvePermission(perm.permissionId, "no");
    }
    expect(await replyPromise).toEqual({ permissions: {}, scope: "turn" });
  });

  it("requestUserInput emits one agent:question per entry and replies once with all answers", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/tool/requestUserInput")!;
    const replyPromise = handler({
      itemId: "i1",
      questions: [
        { id: "cq1", header: "Branch", question: "Which branch?", isOther: false, isSecret: false,
          options: [{ label: "main", description: "" }, { label: "dev", description: "d" }] },
        { id: "cq2", header: "Note", question: "Any note?", isOther: false, isSecret: false, options: null },
      ],
    });
    const qs = sent.filter((m) => m.type === "agent:question");
    expect(qs).toHaveLength(2);
    const [q1, q2] = qs;
    if (q1?.type === "agent:question" && q2?.type === "agent:question") {
      expect(q1.kind).toBe("single_select");
      expect(q1.prompt).toBe("Which branch?");
      expect(q1.options?.map((o) => o.label)).toEqual(["main", "dev"]);
      expect(q2.kind).toBe("text");
      driver.resolveQuestion(q1.questionId, "1"); // synthetic index id -> label "dev"
      driver.resolveQuestion(q2.questionId, "looks good");
    }
    expect(await replyPromise).toEqual({
      answers: { cq1: { answers: ["dev"] }, cq2: { answers: ["looks good"] } },
    });
  });

  it("requestUserInput with isOther falls back to a text question", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/tool/requestUserInput")!;
    const replyPromise = handler({
      itemId: "i1",
      questions: [{ id: "cq1", header: "H", question: "Custom?", isOther: true, isSecret: false,
        options: [{ label: "a", description: "" }] }],
    });
    const q = sent.find((m) => m.type === "agent:question");
    if (q?.type === "agent:question") {
      expect(q.kind).toBe("text");
      driver.resolveQuestion(q.questionId, "my own value");
    }
    expect(await replyPromise).toEqual({ answers: { cq1: { answers: ["my own value"] } } });
  });

  it("requestUserInput marks secret questions on the wire", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/tool/requestUserInput")!;
    const replyPromise = handler({
      itemId: "i1",
      questions: [{ id: "cq1", header: "Token", question: "API token?", isOther: false, isSecret: true, options: null }],
    });
    const q = sent.find((m) => m.type === "agent:question");
    if (q?.type === "agent:question") {
      expect(q.isSecret).toBe(true);
      driver.resolveQuestion(q.questionId, "sk-123");
    }
    expect(await replyPromise).toEqual({ answers: { cq1: { answers: ["sk-123"] } } });
  });

  // See the claude-driver equivalent: a client whose turn-end was lost names a
  // finished turn, and interrupting the live one instead stops work the user
  // never asked to stop while leaving the phantom turn open forever.
  it("cancel() refuses a stale turnId: no turn/interrupt is issued", async () => {
    const { driver, fire, requests } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    expect(await driver.cancel("tn-stale")).toBe(false);
    expect(requests.find((r) => r.method === "turn/interrupt")).toBeUndefined();
    // Naming the live turn still works.
    expect(await driver.cancel("tn1")).toBe(true);
    expect(requests.find((r) => r.method === "turn/interrupt")?.params).toEqual({
      threadId: "th1", turnId: "tn1",
    });
  });

  it("cancel() calls turn/interrupt with the active turn id", async () => {
    const { driver, fire, requests } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    await driver.cancel();
    const intr = requests.find((r) => r.method === "turn/interrupt");
    expect(intr?.params).toEqual({ threadId: "th1", turnId: "tn1" });
  });

  it("surfaces a resume failure without creating a replacement thread", async () => {
    const { ep, requests } = makeFakeEndpoint({ onRequest: (method) => {
      if (method === "thread/resume") throw new Error("thread unavailable");
      return {};
    } });
    const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: () => {}, cwd: "/x" });
    await expect(driver.start("saved-thread")).rejects.toThrow("Could not resume Codex thread saved-thread: thread unavailable");
    expect(requests.map((r) => r.method)).toEqual(["initialize", "thread/resume"]);
  });

  // What codex 0.177 does with a paginated thread: the resume carries no turns
  // and the history comes back a page at a time.
  it("resumes with excludeTurns and replays the history paged from thread/turns/list", async () => {
    const sent: AbMessage[] = [];
    const turn = (id: string) => ({ id, status: "completed", items: [
      { id: `${id}-u`, type: "userMessage", content: [{ type: "text", text: `ask ${id}` }] },
      { id: `${id}-a`, type: "agentMessage", text: `answer ${id}` },
    ] });
    const { ep, requests } = makeFakeEndpoint({
      onRequest: (method, params) => {
        if (method === "thread/resume") return { thread: { id: "th-p", historyMode: "paginated", turns: [] } };
        if (method === "thread/turns/list") {
          return params.cursor === "c1"
            ? { data: [turn("t2")], nextCursor: null }
            : { data: [turn("t0"), turn("t1")], nextCursor: "c1" };
        }
        return {};
      },
    });
    const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: (m) => sent.push(m), cwd: "/x" });
    await driver.start("th-p");

    expect(requests.find((r) => r.method === "thread/resume")?.params).toEqual({ threadId: "th-p", excludeTurns: true });
    expect(requests.filter((r) => r.method === "thread/turns/list").map((r) => r.params)).toEqual([
      { threadId: "th-p", sortDirection: "asc", itemsView: "full", limit: 100 },
      { threadId: "th-p", sortDirection: "asc", itemsView: "full", limit: 100, cursor: "c1" },
    ]);
    expect(requests.some((r) => r.method === "thread/read")).toBe(false);
    const frames: any[] = (sent.find((m) => m.type === "agent:transcript-replay") as any).frames;
    expect(frames.filter((f) => f.type === "agent:turn-start").map((f) => f.turnId)).toEqual(["t0", "t1", "t2"]);
    expect(frames.filter((f) => f.type === "agent:item-added").map((f) => f.itemId)).toEqual(
      ["t0-u", "t0-a", "t1-u", "t1-a", "t2-u", "t2-a"],
    );
  });

  it("hydrates a resume through thread/read when codex lacks thread/turns/list", async () => {
    const sent: AbMessage[] = [];
    const { ep, requests } = makeFakeEndpoint({
      onRequest: (method) => {
        if (method === "thread/resume") return { thread: { id: "th-o", turns: [] } };
        if (method === "thread/turns/list") throw new Error("unknown variant `thread/turns/list`, expected one of `thread/start`");
        if (method === "thread/read") {
          return { thread: { id: "th-o", turns: [{ id: "t0", items: [{ id: "i1", type: "agentMessage", text: "prior" }] }] } };
        }
        return {};
      },
    });
    const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: (m) => sent.push(m), cwd: "/x" });
    await driver.start("th-o");

    expect(requests.find((r) => r.method === "thread/read")?.params).toEqual({ threadId: "th-o", includeTurns: true });
    const frames: any[] = (sent.find((m) => m.type === "agent:transcript-replay") as any).frames;
    expect(frames.filter((f) => f.type === "agent:item-added").map((f) => f.itemId)).toEqual(["i1"]);
  });

  it("fails the resume when paging the history fails for any other reason", async () => {
    const { ep, requests } = makeFakeEndpoint({
      onRequest: (method) => {
        if (method === "thread/resume") return { thread: { id: "th-p", turns: [] } };
        if (method === "thread/turns/list") throw new Error("request timed out");
        return {};
      },
    });
    const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: () => {}, cwd: "/x" });
    await expect(driver.start("th-p")).rejects.toThrow("Could not resume Codex thread th-p: request timed out");
    expect(requests.some((r) => r.method === "thread/read")).toBe(false);
  });

  // A codex build that predates excludeTurns ignores it.
  it("replays history the resume returns inline without paging it again", async () => {
    const sent: AbMessage[] = [];
    const { ep, requests } = makeFakeEndpoint({
      onRequest: (method) => {
        if (method === "initialize") return {};
        if (method === "thread/resume") {
          return {
            thread: {
              id: "th-resumed",
              turns: [{ id: "t0", items: [{ id: "i1", type: "agentMessage", text: "prior" }] }],
            },
          };
        }
        return {};
      },
    });
    const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: (m) => sent.push(m), cwd: "/x" });
    const id = await driver.start("th-resumed");
    expect(id).toBeUndefined();
    expect(requests.some((r) => r.method === "thread/resume" && r.params.threadId === "th-resumed")).toBe(true);
    expect(requests.some((r) => r.method === "thread/start")).toBe(false);
    expect(requests.some((r) => r.method === "thread/turns/list")).toBe(false);
    // Replayed history reaches the app as ONE batched frame: per-frame replay
    // exceeds the relay's rate limit, which drops the overflow (losing the
    // trailing turn-end) with no retransmit.
    const replays = sent.filter((m) => m.type === "agent:transcript-replay");
    expect(replays.length).toBe(1);
    expect((replays[0] as any).frames.map((f: any) => f.type)).toEqual(
      expect.arrayContaining(["agent:turn-start", "agent:item-added", "agent:turn-end"]),
    );
  });

  it("getTranscriptSnapshot returns [] before a thread exists", async () => {
    const { ep } = makeFakeEndpoint();
    const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: () => {}, cwd: "/x" });
    expect(await driver.getTranscriptSnapshot()).toEqual([]);
  });

  it("getTranscriptSnapshot re-derives completed turns via thread/turns/list, excluding the in-progress turn", async () => {
    const { ep, requests } = makeFakeEndpoint({
      onRequest: (method) => {
        if (method === "thread/start") return { thread: { id: "th1" } };
        if (method === "thread/turns/list") {
          return {
            data: [
              { id: "t0", status: "completed", items: [{ id: "i1", type: "agentMessage", text: "done" }] },
              { id: "t1", status: "inProgress", items: [{ id: "i2", type: "agentMessage", text: "streaming" }] },
            ],
            nextCursor: null,
          };
        }
        return {};
      },
    });
    const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: () => {}, cwd: "/x" });
    await driver.start();
    const frames = await driver.getTranscriptSnapshot();

    expect(requests.find((r) => r.method === "thread/turns/list")?.params).toEqual(
      { threadId: "th1", sortDirection: "asc", itemsView: "full", limit: 100 },
    );
    expect(requests.some((r) => r.method === "thread/read")).toBe(false);
    const turnStarts = frames.filter((m) => m.type === "agent:turn-start").map((m: any) => m.turnId);
    expect(turnStarts).toEqual(["t0"]);
    expect(frames.filter((m) => m.type === "agent:item-added").length).toBe(1);
  });

  it("getTranscriptSnapshot fails soft to [] when listing turns throws", async () => {
    const { ep, requests } = makeFakeEndpoint({
      onRequest: (method) => {
        if (method === "thread/start") return { thread: { id: "th1" } };
        if (method === "thread/turns/list") throw new Error("boom");
        return {};
      },
    });
    const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: () => {}, cwd: "/x" });
    await driver.start();
    expect(await driver.getTranscriptSnapshot()).toEqual([]);
    expect(requests.some((r) => r.method === "thread/read")).toBe(false);
  });

  // A driver whose thread holds turns t-a, t-b, t-c (seen live); `script`
  // answers every request after thread/start, undefined meaning `{}`.
  async function threeTurnDriver(script: (method: string, params: any) => any) {
    const sent: AbMessage[] = [];
    const { ep, requests, fire } = makeFakeEndpoint({
      onRequest: (method, params) => {
        if (method === "thread/start") return { thread: { id: "th1" } };
        return script(method, params) ?? {};
      },
    });
    const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: (m) => sent.push(m), cwd: "/x" });
    await driver.start();
    for (const id of ["t-a", "t-b", "t-c"]) {
      fire("turn/started", { threadId: "th1", turn: { id } });
      fire("turn/completed", { threadId: "th1", turn: { id, status: "completed" } });
    }
    return { driver, requests, sent };
  }

  const retainedTurn = (id: string, text: string) => ({
    id, status: "completed", itemsView: "full", startedAt: 1_700_000_000, completedAt: 1_700_000_005,
    items: [{ id: `${id}-msg`, type: "agentMessage", text }],
  });

  const replayedTurnIds = (sent: AbMessage[]) => {
    const replay = sent.find((m) => m.type === "agent:transcript-replay") as any;
    return (replay?.frames ?? []).filter((f: any) => f.type === "agent:turn-start").map((f: any) => f.turnId);
  };

  it("reverts via thread/revert before the target turn and replays the retained turns paged from thread/turns/list", async () => {
    const { driver, requests, sent } = await threeTurnDriver((method, params) => {
      if (method === "thread/revert") {
        return { thread: { id: "th1", turns: [] }, turnsBackwardsCursor: "tc-1", itemsBackwardsCursor: "ic-1" };
      }
      if (method === "thread/turns/list") {
        return params.cursor === undefined
          ? { data: [retainedTurn("t-a", "first answer")], nextCursor: "page-2", backwardsCursor: "bc-1" }
          : { data: [], nextCursor: null, backwardsCursor: null };
      }
      return undefined;
    });

    await driver.revert({ turnId: "t-b" });

    expect(requests.find((r) => r.method === "thread/revert")?.params).toEqual({ threadId: "th1", beforeTurnId: "t-b" });
    expect(requests.some((r) => r.method === "thread/rollback")).toBe(false);
    const pages = requests.filter((r) => r.method === "thread/turns/list").map((r) => r.params);
    expect(pages).toEqual([
      { threadId: "th1", sortDirection: "asc", itemsView: "full", limit: 100 },
      { threadId: "th1", sortDirection: "asc", itemsView: "full", limit: 100, cursor: "page-2" },
    ]);
    expect(sent.some((m) => m.type === "agent:session-reset")).toBe(true);
    expect(replayedTurnIds(sent)).toEqual(["t-a"]);
  });

  it("falls back to thread/rollback when codex predates thread/revert", async () => {
    const { driver, requests, sent } = await threeTurnDriver((method) => {
      if (method === "thread/revert") {
        throw new Error("Invalid request: unknown variant `thread/revert`, expected one of `initialize`, `thread/rollback`");
      }
      if (method === "thread/rollback") return { thread: { id: "th1", turns: [retainedTurn("t-a", "first answer")] } };
      return undefined;
    });

    await driver.revert({ turnId: "t-b" });

    expect(requests.find((r) => r.method === "thread/rollback")?.params).toEqual({ threadId: "th1", numTurns: 2 });
    expect(replayedTurnIds(sent)).toEqual(["t-a"]);
  });

  it("surfaces the thread/revert refusal when no rollback exists either, and never rolls back after other failures", async () => {
    const legacy = await threeTurnDriver((method) => {
      if (method === "thread/revert") throw new Error("thread/revert only supports paginated threads");
      if (method === "thread/rollback") throw new Error("Invalid request: unknown variant `thread/rollback`, expected one of `thread/revert`");
      return undefined;
    });
    await expect(legacy.driver.revert({ turnId: "t-b" })).rejects.toThrow("only supports paginated threads");
    expect(legacy.sent.some((m) => m.type === "agent:session-reset")).toBe(false);

    // A timed-out revert may still have landed; rolling back on top of it would drop turns twice.
    const timedOut = await threeTurnDriver((method) => {
      if (method === "thread/revert") throw new Error("json-rpc request timed out after 120000ms: thread/revert");
      return undefined;
    });
    await expect(timedOut.driver.revert({ turnId: "t-b" })).rejects.toThrow("timed out");
    expect(timedOut.requests.some((r) => r.method === "thread/rollback")).toBe(false);
  });

  it("elicitation form collects typed answers and accepts", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("mcpServer/elicitation/request")!;
    const replyPromise = handler({
      mode: "form", serverName: "srv", message: "Confirm?",
      requestedSchema: { type: "object", properties: { confirmed: { type: "boolean" } } },
    });
    const q = sent.find((m) => m.type === "agent:question");
    expect(q?.type).toBe("agent:question");
    if (q?.type === "agent:question") {
      expect(q.kind).toBe("single_select");
      driver.resolveQuestion(q.questionId, "yes");
    }
    expect(await replyPromise).toEqual({ action: "accept", content: { confirmed: true } });
  });

  // The shape codex 0.177 sends for its own MCP tool-call approval (captured
  // live); the browser plugin's origin approvals arrive the same way.
  const toolApproval = {
    threadId: "th1", turnId: "tn1", serverName: "node_repl", mode: "form",
    message: 'Allow the node_repl MCP server to run tool "js"?',
    requestedSchema: { type: "object", properties: {} },
    _meta: { codex_approval_kind: "mcp_tool_call", persist: ["session", "always"], tool_name: "js" },
  };

  it("an MCP tool approval is a permission prompt whose scope rides back in _meta.persist", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("mcpServer/elicitation/request")!;
    const answer = async (optionId: string) => {
      const reply = handler(toolApproval);
      const perm = sent.filter((m) => m.type === "agent:permission-request").at(-1);
      if (perm?.type !== "agent:permission-request") throw new Error("no permission-request");
      expect(perm.title).toBe(toolApproval.message);
      expect(perm.options.map((o) => o.optionId)).toEqual(["ok", "session", "always", "no"]);
      driver.resolvePermission(perm.permissionId, optionId);
      return reply;
    };
    expect(await answer("ok")).toEqual({ action: "accept", content: {} });
    expect(await answer("session")).toEqual({ action: "accept", content: {}, _meta: { persist: "session" } });
    expect(await answer("always")).toEqual({ action: "accept", content: {}, _meta: { persist: "always" } });
    expect(await answer("no")).toEqual({ action: "decline" });
    expect(sent.some((m) => m.type === "agent:question")).toBe(false);
  });

  it("an approval without persist scopes offers only Allow and Deny", async () => {
    const { fire, reqHandlers, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    void reqHandlers.get("mcpServer/elicitation/request")!({ ...toolApproval, _meta: {} });
    const perm = sent.find((m) => m.type === "agent:permission-request");
    if (perm?.type !== "agent:permission-request") throw new Error("no permission-request");
    expect(perm.options.map((o) => o.optionId)).toEqual(["ok", "no"]);
  });

  it("elicitation url mode accepts on done and declines on decline", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("mcpServer/elicitation/request")!;
    const replyPromise = handler({ mode: "url", serverName: "srv", message: "Open", url: "https://x.test" });
    const q = sent.find((m) => m.type === "agent:question");
    if (q?.type === "agent:question") driver.resolveQuestion(q.questionId, "decline");
    expect(await replyPromise).toEqual({ action: "decline" });
  });

  it("elicitation json fallback parses the reply and declines with agent:error on bad JSON", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("mcpServer/elicitation/request")!;
    const ok = handler({ mode: "openai/form", serverName: "srv", message: "m", requestedSchema: {} });
    const q1 = sent.filter((m) => m.type === "agent:question").at(-1);
    if (q1?.type === "agent:question") driver.resolveQuestion(q1.questionId, '{"a":1}');
    expect(await ok).toEqual({ action: "accept", content: { a: 1 } });

    const bad = handler({ mode: "openai/form", serverName: "srv", message: "m", requestedSchema: {} });
    const q2 = sent.filter((m) => m.type === "agent:question").at(-1);
    if (q2?.type === "agent:question") driver.resolveQuestion(q2.questionId, "not json");
    expect(await bad).toEqual({ action: "decline" });
    const err = sent.find((m) => m.type === "agent:error");
    expect(err?.type).toBe("agent:error");
  });

  const verification = {
    threadId: "th1", turnId: "tn1", serverName: "pay", mode: "openai/userVerification", _meta: null,
    title: "Approve payment", description: "Send $5 to Ada", challenge: "AQID",
  };

  // Drives one verification card to an answer; verify scripts codex's
  // userVerification/verify RPC.
  async function answerVerification(optionId: string, verify: (params: any) => Promise<unknown>) {
    const d = await startedDriver();
    const base = d.ep.request;
    d.ep.request = async (method, params) =>
      method === "userVerification/verify" ? (d.requests.push({ method, params }), verify(params)) : base(method, params);
    d.fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const reply = d.reqHandlers.get("mcpServer/elicitation/request")!(verification);
    const perm = d.sent.find((m) => m.type === "agent:permission-request");
    if (perm?.type !== "agent:permission-request") throw new Error("no permission-request");
    d.driver.resolvePermission(perm.permissionId, optionId);
    return { ...d, perm, reply: await reply };
  }

  it("a user verification is a title, description and challenge card that accepts with codex's proof", async () => {
    const proof = { credentialId: "cred-1", signature: "MEUC" };
    const { perm, reply, requests, sent } = await answerVerification("verify", async () => ({ proof, biometricType: "fingerprint" }));
    expect(perm.title).toBe("Approve payment");
    expect(perm.reason).toBe("Send $5 to Ada");
    expect(perm.detail).toBe("AQID");
    expect(perm.options.map((o) => [o.optionId, o.kind])).toEqual([["verify", "allow_once"], ["decline", "reject"]]);
    expect(requests.find((r) => r.method === "userVerification/verify")?.params)
      .toEqual({ challenge: "AQID", title: "Approve payment", description: "Send $5 to Ada" });
    expect(reply).toEqual({ action: "accept", content: proof });
    expect(sent.some((m) => m.type === "agent:question")).toBe(false);
  });

  it("a declined or failed verification sends codex a reason and no proof", async () => {
    const declined = await answerVerification("decline", async () => { throw new Error("must not sign"); });
    expect(declined.reply).toEqual({ action: "decline", _meta: { "openai/userVerificationReason": "userDeclined" } });
    expect(declined.requests.some((r) => r.method === "userVerification/verify")).toBe(false);

    const failed = await answerVerification("verify", async () => {
      throw Object.assign(new Error("no key"), { data: { type: "failed", reason: "credentialMissing" } });
    });
    expect(failed.reply).toEqual({ action: "cancel", _meta: { "openai/userVerificationReason": "credentialMissing" } });
  });

  it("serverRequest/resolved cancels a pending approval and emits agent:request-retracted", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/commandExecution/requestApproval")!;
    const replyPromise = handler({ itemId: "i1", command: "x" }, 42);
    fire("serverRequest/resolved", { threadId: "th1", requestId: 42 });
    expect(await replyPromise).toEqual({ decision: "cancel" });
    const perm = sent.find((m) => m.type === "agent:permission-request");
    const retracted = sent.find((m) => m.type === "agent:request-retracted");
    if (perm?.type === "agent:permission-request" && retracted?.type === "agent:request-retracted") {
      expect(retracted.permissionId).toBe(perm.permissionId);
    } else {
      throw new Error("missing permission-request or request-retracted frame");
    }
    // A late answer is a no-op — the pending entry is gone.
    if (perm?.type === "agent:permission-request") driver.resolvePermission(perm.permissionId, "ok");
  });

  it("serverRequest/resolved with no requestId retracts nothing", async () => {
    const { fire, reqHandlers, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/commandExecution/requestApproval")!;
    void handler({ itemId: "i1", command: "x" }, 42);
    // A malformed resolution (missing id) must not collapse to the "" key and
    // fire an unrelated retractor.
    fire("serverRequest/resolved", { threadId: "th1" });
    expect(sent.some((m) => m.type === "agent:request-retracted")).toBe(false);
  });

  it("turn/completed retracts pending questions with a partial answers reply", async () => {
    const { fire, reqHandlers, sent } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const handler = reqHandlers.get("item/tool/requestUserInput")!;
    const replyPromise = handler({
      itemId: "i1",
      questions: [{ id: "cq1", header: "H", question: "Q?", isOther: false, isSecret: false, options: null }],
    }, 7);
    fire("turn/completed", { turn: { id: "tn1", status: "interrupted" } });
    expect(await replyPromise).toEqual({ answers: { cq1: { answers: [] } } });
    const q = sent.find((m) => m.type === "agent:question");
    const retracted = sent.find((m) => m.type === "agent:request-retracted");
    if (q?.type === "agent:question" && retracted?.type === "agent:request-retracted") {
      expect(retracted.questionId).toBe(q.questionId);
    } else {
      throw new Error("missing question or request-retracted frame");
    }
  });

  it("dispose retracts and cancels everything still pending", async () => {
    const { fire, reqHandlers, sent, driver } = await startedDriver();
    fire("turn/started", { threadId: "th1", turn: { id: "tn1" } });
    const cmd = reqHandlers.get("item/commandExecution/requestApproval")!({ itemId: "i1", command: "x" }, 1);
    const elic = reqHandlers.get("mcpServer/elicitation/request")!({ mode: "url", message: "m", url: "u" }, 2);
    await driver.dispose();
    expect(await cmd).toEqual({ decision: "cancel" });
    expect(await elic).toEqual({ action: "cancel" });
    expect(sent.filter((m) => m.type === "agent:request-retracted")).toHaveLength(2);
  });
});

describe("capabilities discovery", () => {
  const tick = () => new Promise((r) => setTimeout(r, 0));
  const capsOf = (sent: AbMessage[]) => sent.filter((m) => m.type === "agent:capabilities").at(-1) as any;

  it("emits a not-ready frame on start, then a ready frame once discovery lands", async () => {
    const { sent } = await startedDriver();
    const first = sent.find((m) => m.type === "agent:capabilities") as any;
    expect(first.ready).toBe(false);
    expect(first.models).toEqual([]); // catalog not discovered yet
    expect(first.canRevert).toBe(true);
    await tick();
    const last = capsOf(sent);
    expect(last.ready).toBe(true);
    expect(last.models.length).toBeGreaterThan(0);
  });

  it("emits agent:capabilities with normalized models, modes, and commands", async () => {
    const { sent } = await startedDriver();
    await tick();
    const caps = capsOf(sent);
    expect(caps).toBeDefined();
    expect(caps.models).toEqual([
      { id: "gpt-5.2", name: "GPT-5.2", efforts: ["low", "high"], defaultEffort: "medium" },
    ]); // hidden model filtered
    // allowed:false filtered; full access gets a display name, its id unchanged.
    expect(caps.modes).toEqual([
      { id: ":workspace", name: ":workspace" },
      { id: ":danger-full-access", name: "Full access" },
    ]);
    expect(caps.commands.map((c: any) => c.id)).toEqual(["skill:code-review", "builtin:compact", "builtin:review"]);
  });

  it("seeds current ids from the thread/start response", async () => {
    const { sent } = await startedDriver();
    await tick();
    const caps = capsOf(sent);
    expect(caps.currentModelId).toBe("gpt-5.2");
    expect(caps.currentEffortId).toBe("medium");
    expect(caps.currentModeId).toBe(":workspace");
  });

  it("is fail-soft: a failing discovery query only omits its section", async () => {
    const { ep, fire, reqHandlers } = makeFakeEndpoint({
      onRequest: (method) => {
        if (method === "model/list") throw new Error("unsupported");
        if (method === "thread/start") return { thread: { id: "th1" } };
        if (method === "permissionProfile/list") return { data: [{ id: ":workspace", allowed: true }] };
        if (method === "skills/list") return { data: [] };
        return {};
      },
    });
    const sent: AbMessage[] = [];
    const driver = new CodexDriver({ sessionId: "s1", endpoint: ep, sendMessage: (m) => sent.push(m), cwd: "/x" });
    await driver.start();
    await tick();
    const caps = capsOf(sent);
    expect(caps.models).toEqual([]);
    expect(caps.modes).toEqual([{ id: ":workspace", name: ":workspace" }]);
    expect(caps.commands.map((c: any) => c.id)).toEqual(["builtin:compact", "builtin:review"]);
  });

  it("setConfig stores advertised ids, re-emits, and applies them on turn/start", async () => {
    const { driver, requests, sent } = await startedDriver();
    await tick();
    driver.setConfig("model", "gpt-5.2");
    driver.setConfig("effort", "high");
    driver.setConfig("mode", ":workspace");
    const caps = capsOf(sent);
    expect(caps.currentEffortId).toBe("high");
    await driver.prompt("go");
    const turn = requests.findLast((r) => r.method === "turn/start");
    expect(turn?.params.model).toBe("gpt-5.2");
    expect(turn?.params.effort).toBe("high");
    expect(turn?.params.permissions).toBe(":workspace");
  });

  it("setConfig ignores ids that were not advertised", async () => {
    const { driver, sent } = await startedDriver();
    await tick();
    const before = sent.filter((m) => m.type === "agent:capabilities").length;
    driver.setConfig("model", "made-up-model");
    driver.setConfig("effort", "ultra");
    expect(sent.filter((m) => m.type === "agent:capabilities").length).toBe(before); // no echo
  });

  it("queues picks that race ahead of discovery and applies them once it lands", async () => {
    // A resumed session replays yesterday's populated pickers to the app
    // instantly, so a pick can arrive while the lists are still empty.
    const { driver, sent } = await startedDriver();
    driver.setConfig("model", "gpt-5.2");
    driver.setConfig("effort", "high");
    await tick();
    const caps = capsOf(sent);
    expect(caps.currentModelId).toBe("gpt-5.2");
    expect(caps.currentEffortId).toBe("high");
  });

  it("routes builtin:compact to thread/compact/start and builtin:review to review/start", async () => {
    const { driver, requests } = await startedDriver();
    await tick();
    await driver.prompt("", "builtin:compact");
    expect(requests.some((r) => r.method === "thread/compact/start")).toBe(true);
    await driver.prompt("focus on perf", "builtin:review");
    const review = requests.findLast((r) => r.method === "review/start");
    expect(review?.params.target).toEqual({ type: "custom", instructions: "focus on perf" });
    await driver.prompt("", "builtin:review");
    expect(requests.findLast((r) => r.method === "review/start")?.params.target).toEqual({ type: "uncommittedChanges" });
  });

  it("routes skill commands as a skill input part with the discovered path", async () => {
    const { driver, requests } = await startedDriver();
    await tick();
    await driver.prompt("this module", "skill:code-review");
    const turn = requests.findLast((r) => r.method === "turn/start");
    expect(turn?.params.input).toEqual([
      { type: "skill", name: "code-review", path: "/x/.codex/skills/code-review" },
      { type: "text", text: "this module" },
    ]);
  });

  it("falls back to plain text for an unknown commandId", async () => {
    const { driver, requests } = await startedDriver();
    await tick();
    await driver.prompt("hello", "cmd:not-codex");
    const turn = requests.findLast((r) => r.method === "turn/start");
    expect(turn?.params.input).toEqual([{ type: "text", text: "hello" }]);
  });
});

describe("CodexDriver capability discovery", () => {
  const tick = () => new Promise((r) => setTimeout(r, 0));

  it("contains a discovery failure instead of taking the whole host down", async () => {
    // start() fire-and-forgets discoverCapabilities(). allSettled covers its
    // RPCs, but the post-processing tail can still throw — a failing transport
    // write is the realistic way. Unguarded, that rejection reaches the host's
    // unhandledRejection hook and shuts down every project on the machine.
    const { ep } = makeFakeEndpoint();
    const unhandled: unknown[] = [];
    const onUnhandled = (e: unknown) => unhandled.push(e);
    process.on("unhandledRejection", onUnhandled);
    // start() emits its own early "loading" frame first and is awaited by the
    // manager (so it surfaces as agent:error); only fail the later frame, which
    // is the one discovery emits.
    let caps = 0;
    try {
      const driver = new CodexDriver({
        sessionId: "s1",
        endpoint: ep,
        sendMessage: (m) => { if (m.type === "agent:capabilities" && ++caps > 1) throw new Error("transport closed"); },
        cwd: "/x",
      });
      await driver.start();
      await tick();
      await tick();
    } finally {
      process.off("unhandledRejection", onUnhandled);
    }
    expect(unhandled).toEqual([]);
  });
});

describe("CodexDriver memory guidance", () => {
  const GUIDE = "MEMORY GUIDE";
  function run(opts: {
    guidance?: () => Promise<string | undefined>;
    resumeId?: string;
    configRead?: () => any;
    inject?: () => any;
  }) {
    const { ep, requests } = makeFakeEndpoint({
      onRequest: (method) => {
        if (method === "thread/start") return { thread: { id: "th1" } };
        if (method === "thread/resume") return { thread: { id: "th-r", turns: [] } };
        if (method === "config/read") return opts.configRead ? opts.configRead() : { config: {} };
        if (method === "thread/inject_items") return opts.inject ? opts.inject() : {};
        return {};
      },
    });
    const driver = new CodexDriver({
      sessionId: "s1", endpoint: ep, sendMessage: () => {}, cwd: "/x", memoryGuidance: opts.guidance,
    });
    return { start: () => driver.start(opts.resumeId), requests };
  }

  it("memory off sends no config/read and no developerInstructions", async () => {
    const { start, requests } = run({ guidance: async () => undefined });
    await start();
    expect(requests.some((r) => r.method === "config/read")).toBe(false);
    expect(requests.find((r) => r.method === "thread/start")?.params).toEqual({ cwd: "/x" });
  });

  it("a thread without a provider adds no round trips", async () => {
    const { start, requests } = run({});
    await start();
    expect(requests.some((r) => r.method === "config/read")).toBe(false);
  });

  it("sends only the guidance when the user has no developer_instructions", async () => {
    const { start, requests } = run({ guidance: async () => GUIDE });
    await start();
    const call = requests.find((r) => r.method === "config/read");
    expect(call?.params).toEqual({ cwd: "/x" });
    expect(requests.find((r) => r.method === "thread/start")?.params.developerInstructions).toBe(GUIDE);
  });

  it("puts the user's developer_instructions before the guidance", async () => {
    const { start, requests } = run({
      guidance: async () => GUIDE,
      configRead: () => ({ config: { developer_instructions: "USER RULES" } }),
    });
    await start();
    expect(requests.find((r) => r.method === "thread/start")?.params.developerInstructions).toBe(`USER RULES\n\n${GUIDE}`);
  });

  it("sends no developerInstructions when config/read fails", async () => {
    const { start, requests } = run({
      guidance: async () => GUIDE,
      configRead: () => { throw new Error("nope"); },
    });
    await start();
    expect(requests.find((r) => r.method === "thread/start")?.params.developerInstructions).toBeUndefined();
  });

  it("resume sends developerInstructions and injects one developer message", async () => {
    const { start, requests } = run({ guidance: async () => GUIDE, resumeId: "th-r" });
    await start();
    expect(requests.find((r) => r.method === "thread/resume")?.params).toEqual({ threadId: "th-r", excludeTurns: true, developerInstructions: GUIDE });
    const inject = requests.find((r) => r.method === "thread/inject_items");
    expect(inject?.params).toEqual({
      threadId: "th-r",
      items: [{ type: "message", role: "developer", content: [{ type: "input_text", text: GUIDE }] }],
    });
  });

  it("a failed inject does not fail the start", async () => {
    const { start } = run({
      guidance: async () => GUIDE, resumeId: "th-r",
      inject: () => { throw new Error("unsupported"); },
    });
    await expect(start()).resolves.toBeUndefined();
  });

  it("resume without guidance does not inject", async () => {
    const { start, requests } = run({ guidance: async () => undefined, resumeId: "th-r" });
    await start();
    expect(requests.some((r) => r.method === "thread/inject_items")).toBe(false);
    expect(requests.find((r) => r.method === "thread/resume")?.params).toEqual({ threadId: "th-r", excludeTurns: true });
  });
});

describe("createDriver memory guidance", () => {
  async function started(memoryGuidance: (() => Promise<string | undefined>) | undefined, order: string[] = []) {
    const { ep, requests } = makeFakeEndpoint({
      onRequest: (m) => (m === "thread/start" ? { thread: { id: "th1" } } : {}),
    });
    const driver = createDriver({
      sessionId: "s1", projectPath: "/x", approvalPolicy: "default", send: () => {},
      onAgentSession: () => {}, emitUpdateCheck: () => {},
      chatAugment: () => { order.push("augment"); return { args: [], env: {} }; },
      memoryGuidance: memoryGuidance && (() => { order.push("guidance"); return memoryGuidance(); }),
    } as any, () => { order.push("spawn"); return { endpoint: ep, failureDiagnosis: Promise.resolve(null), kill: async () => {} }; });
    await driver.start();
    return requests;
  }

  it("asks for guidance after the augmentation and before the spawn", async () => {
    const order: string[] = [];
    await started(async () => undefined, order);
    expect(order).toEqual(["augment", "guidance", "spawn"]);
  });

  it("sends the context's guidance", async () => {
    const requests = await started(async () => MEMORY_AGENT_GUIDANCE);
    expect(requests.find((r) => r.method === "thread/start")?.params.developerInstructions).toBe(MEMORY_AGENT_GUIDANCE);
  });

  it("without a guidance provider: no config/read", async () => {
    const requests = await started(undefined);
    expect(requests.some((r) => r.method === "config/read")).toBe(false);
    expect(requests.find((r) => r.method === "thread/start")?.params.developerInstructions).toBeUndefined();
  });
});

describe("CodexDriver process exit", () => {
  async function exiting(opts?: { lead?: boolean; endpoint?: ReturnType<typeof makeFakeEndpoint> }) {
    const fake = opts?.endpoint ?? makeFakeEndpoint();
    const sent: AbMessage[] = [];
    const exits: Array<{ exitCode: number | null }> = [];
    const violations: string[] = [];
    const driver = new CodexDriver({
      sessionId: "s1", endpoint: fake.ep, sendMessage: (m) => sent.push(m), cwd: "/x",
      onExited: (e) => exits.push(e),
      ...(opts?.lead ? { lead: { instructions: "LEAD", onReadOnlyViolation: (d: string) => violations.push(d) } } : {}),
    });
    return { driver, fake, sent, exits, violations };
  }
  const turnEnds = (sent: AbMessage[]) => sent.filter((m) => m.type === "agent:turn-end");

  it("closes an open turn with the exit message and reports the code when stdout never closed", async () => {
    const { driver, fake, sent, exits } = await exiting();
    await driver.start();
    await driver.prompt("go");
    fake.fire("turn/started", { turn: { id: "tn1" } });
    driver.processExited(137);
    const ends = turnEnds(sent);
    expect(ends).toHaveLength(1);
    const end = ends[0]!;
    expect(end.type === "agent:turn-end" && end.stopReason).toBe("error");
    expect(end.type === "agent:turn-end" && end.error?.message).toBe("codex session ended unexpectedly (exit 137)");
    expect(exits).toEqual([{ exitCode: 137 }]);
  });

  it("reports once when the endpoint's close already ended the turn", async () => {
    const { driver, fake, sent, exits } = await exiting();
    await driver.start();
    await driver.prompt("go");
    fake.fire("turn/started", { turn: { id: "tn1" } });
    fake.close();
    driver.processExited(1);
    expect(turnEnds(sent)).toHaveLength(1);
    expect(exits).toEqual([{ exitCode: 1 }]);
  });

  it("is silent after dispose()", async () => {
    const { driver, sent, exits } = await exiting();
    await driver.start();
    await driver.dispose();
    const before = sent.length;
    driver.processExited(1);
    expect(sent.length).toBe(before);
    expect(exits).toEqual([]);
  });

  it("is silent for a running Lead that failed its read-only check", async () => {
    const leadEcho = {
      thread: { id: "th1" }, sandbox: { type: "readOnly", networkAccess: false }, approvalPolicy: "on-request",
      approvalsReviewer: "auto_review", model: "gpt-5.2", activePermissionProfile: { id: ":read-only" },
    };
    const endpoint = makeFakeEndpoint({
      onRequest: (m) => {
        if (m === "config/read") {
          return { config: { mcp_servers: { antgrid_lead: {} } }, layers: [], origins: {} };
        }
        if (m === "thread/start") return leadEcho;
        return {};
      },
    });
    const { driver, fake, exits, violations } = await exiting({ lead: true, endpoint });
    await driver.start();
    expect(violations).toEqual([]);
    fake.fire("mcpServer/startupStatus/updated", { name: "codex_apps", status: "starting" });
    expect(violations).toHaveLength(1);
    driver.processExited(1);
    expect(exits).toEqual([]);
  });

  describe("createDriver", () => {
    function build(exited: Promise<number>) {
      const { ep } = makeFakeEndpoint({ onRequest: (m) => (m === "thread/start" ? { thread: { id: "th1" } } : {}) });
      const exits: Array<{ exitCode: number | null }> = [];
      const driver = createDriver({
        sessionId: "s1", projectPath: "/x", approvalPolicy: "default", send: () => {},
        onAgentSession: () => {}, emitUpdateCheck: () => {}, onExited: (e: { exitCode: number | null }) => exits.push(e),
        chatAugment: () => ({ args: [], env: {} }),
      } as any, () => ({ endpoint: ep, failureDiagnosis: Promise.resolve(null), kill: async () => {}, exited }));
      return { driver, exits };
    }

    it("forwards a process that exits after start to onExited", async () => {
      let exit!: (code: number) => void;
      const { driver, exits } = build(new Promise<number>((r) => { exit = r; }));
      await driver.start();
      exit(1);
      await new Promise((r) => setTimeout(r, 0));
      expect(exits).toEqual([{ exitCode: 1 }]);
    });

    it("reports nothing when the process exits during the driver's own dispose()", async () => {
      let exit!: (code: number) => void;
      const { driver, exits } = build(new Promise<number>((r) => { exit = r; }));
      await driver.start();
      const disposing = driver.dispose();
      exit(0);
      await disposing;
      await new Promise((r) => setTimeout(r, 0));
      expect(exits).toEqual([]);
    });
  });
});

// Codex 0.180.0 reviews approvals itself by default. Shapes recorded from its app-server.
describe("CodexDriver with Codex's own approval review", () => {
  const refuse = (fire: (m: string, p: any) => void, itemId: string, completed: string, exitCode: number | null = null) => {
    const command = { type: "commandExecution", id: itemId, command: "echo probe", cwd: "/x", commandActions: [] };
    const action = { type: "command", source: "unifiedExec", command: "echo probe", cwd: "/x" };
    const review = { threadId: "th1", turnId: "tn1", reviewId: `r-${itemId}`, targetItemId: itemId, action };
    fire("item/started", { turnId: "tn1", item: { ...command, status: "inProgress" } });
    fire("item/autoApprovalReview/started", { ...review, review: { status: "inProgress", rationale: null } });
    fire("guardianWarning", { threadId: "th1", message: "Automatic approval review denied (risk: high): writes outside the project" });
    fire("item/autoApprovalReview/completed", {
      ...review, decisionSource: "agent", review: { status: "denied", riskLevel: "high", rationale: "writes outside the project" },
    });
    fire("item/completed", { turnId: "tn1", item: { ...command, status: completed, exitCode } });
  };
  const stop = "Automatic approval review rejected too many approval requests for this turn (3 consecutive, 3 in the last 50 reviews); interrupting the turn.";
  const lastItem = (sent: AbMessage[]) => {
    const m = sent.filter((x) => x.type === "agent:item-updated").at(-1);
    return m?.type === "agent:item-updated" ? m.item : undefined;
  };
  const turnEnd = (sent: AbMessage[]) => {
    const m = sent.find((x) => x.type === "agent:turn-end");
    return m?.type === "agent:turn-end" ? m : undefined;
  };

  it("leaves the reviewer to Codex and the user's own config", async () => {
    const { driver, requests } = await startedDriver();
    await driver.prompt("hello");
    for (const method of ["thread/start", "turn/start"]) {
      const params = requests.find((r) => r.method === method)?.params;
      expect(params).toBeDefined();
      expect(params).not.toHaveProperty("approvalsReviewer");
    }
  });

  it("says why the reviewer refused a command", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { turn: { id: "tn1" } });
    refuse(fire, "c1", "declined");
    expect(lastItem(sent)?.error?.message).toBe("Codex's automatic review rejected this: writes outside the project");
    fire("turn/completed", { turn: { id: "tn1", status: "completed" } });
    expect(turnEnd(sent)?.stopReason).toBe("end_turn");
    expect(turnEnd(sent)?.error).toBeUndefined();
  });

  it("does not mark a command that ran, when only input to it was refused", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { turn: { id: "tn1" } });
    refuse(fire, "c1", "completed", 0);
    expect(lastItem(sent)?.status).toBe("completed");
    expect(lastItem(sent)?.error).toBeUndefined();
    refuse(fire, "c2", "failed", 1);
    expect(lastItem(sent)?.status).toBe("error");
    expect(lastItem(sent)?.error).toBeUndefined();
  });

  it("says so when the review timed out, which leaves the command failed", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { turn: { id: "tn1" } });
    fire("item/autoApprovalReview/completed", {
      threadId: "th1", turnId: "tn1", targetItemId: "c1",
      review: { status: "timedOut", rationale: "Automatic approval review timed out while evaluating the requested approval." },
    });
    fire("item/completed", {
      turnId: "tn1", item: { type: "commandExecution", id: "c1", command: "echo probe", cwd: "/x", commandActions: [], status: "failed", exitCode: null },
    });
    expect(lastItem(sent)?.error?.message).toBe("Codex's automatic review timed out.");
  });

  it("says why the reviewer refused an MCP call, which ends failed", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { turn: { id: "tn1" } });
    fire("item/autoApprovalReview/completed", {
      threadId: "th1", turnId: "tn1", targetItemId: "m1", review: { status: "denied", rationale: "sends data out" },
    });
    fire("item/completed", { turnId: "tn1", item: { type: "mcpToolCall", id: "m1", server: "s", tool: "t", arguments: {}, status: "failed" } });
    expect(lastItem(sent)?.error?.message).toBe("Codex's automatic review rejected this: sends data out");
  });

  it("says so when repeated refusals end the turn", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { turn: { id: "tn1" } });
    refuse(fire, "c1", "declined");
    fire("guardianWarning", { threadId: "th1", message: stop });
    fire("turn/completed", { turn: { id: "tn1", status: "interrupted", error: null } });
    expect(turnEnd(sent)?.stopReason).toBe("error");
    expect(turnEnd(sent)?.error?.message).toBe(stop);
  });

  it("still says so when the stop cancels another review in flight", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { turn: { id: "tn1" } });
    refuse(fire, "c1", "declined");
    fire("guardianWarning", { threadId: "th1", message: stop });
    fire("item/autoApprovalReview/completed", { threadId: "th1", turnId: "tn1", targetItemId: "c2", review: { status: "aborted", rationale: null } });
    fire("turn/completed", { turn: { id: "tn1", status: "interrupted", error: null } });
    expect(turnEnd(sent)?.stopReason).toBe("error");
    expect(turnEnd(sent)?.error?.message).toBe(stop);
  });

  it("does not take another warning, or a subagent's stop, for this turn's", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { turn: { id: "tn1" } });
    fire("guardianWarning", { threadId: "th1", message: "Automatic approval review approved (risk: low): reads one file" });
    fire("guardianWarning", { threadId: "th-sub", message: stop });
    fire("turn/completed", { turn: { id: "tn1", status: "interrupted", error: null } });
    expect(turnEnd(sent)?.stopReason).toBe("cancelled");
    expect(turnEnd(sent)?.error).toBeUndefined();
  });

  it("keeps the user's own stop a cancel, after a refusal or not", async () => {
    const { driver, fire, sent } = await startedDriver();
    fire("turn/started", { turn: { id: "tn1" } });
    refuse(fire, "c1", "declined");
    fire("guardianWarning", { threadId: "th1", message: stop });
    await driver.cancel("tn1");
    fire("turn/completed", { turn: { id: "tn1", status: "interrupted", error: null } });
    expect(turnEnd(sent)?.stopReason).toBe("cancelled");
    expect(turnEnd(sent)?.error).toBeUndefined();
  });

  it("does not blame one refusal for an interrupt from elsewhere", async () => {
    const { fire, sent } = await startedDriver();
    fire("turn/started", { turn: { id: "tn1" } });
    refuse(fire, "c1", "declined");
    fire("turn/completed", { turn: { id: "tn1", status: "interrupted", error: null } });
    expect(turnEnd(sent)?.stopReason).toBe("cancelled");
  });
});
