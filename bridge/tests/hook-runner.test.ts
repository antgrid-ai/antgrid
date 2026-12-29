import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { PassThrough, Readable } from "node:stream";
import {
  MAX_HOOK_STDIN_BYTES,
  readHookStdin,
  runHookInvocation,
  type HookPost,
} from "../src/hook-runner";
import { MAX_NOTIFICATION_BODY_LEN } from "../src/transcript-tail";
import { augmentAgentLaunch } from "../src/agent-runtime";

const pluginDirs: string[] = [];
afterEach(() => { for (const d of pluginDirs.splice(0)) try { rmSync(d, { recursive: true, force: true }); } catch {} });

function harness(opts: {
  agent: string;
  event: string;
  stdin?: string;
  payload?: string;
  env?: Record<string, string | undefined>;
  files?: Record<string, string>;
}) {
  const posts: HookPost[] = [];
  return {
    posts,
    run: () =>
      runHookInvocation(
        { agent: opts.agent, event: opts.event, payload: opts.payload },
        {
          env: {
            ANTGRID_API_PORT: "43123",
            ANTGRID_TERMINAL_ID: "term-1",
            ...opts.env,
          },
          readStdin: async () => opts.stdin ?? "",
          readFile: (path) => {
            const value = opts.files?.[path];
            if (value === undefined) throw new Error("missing");
            return value;
          },
          post: async (post) => {
            posts.push(post);
          },
        },
      ),
  };
}

describe("Claude hooks", () => {
  test("all posts from an invocation carry the launching run identity", async () => {
    const h = harness({ agent: "claude", event: "user-prompt", stdin: JSON.stringify({ session_id: "native", prompt: "hello" }), env: { ANTGRID_RUN_ID: "launch-2" } });
    await h.run();
    expect(h.posts.length).toBeGreaterThan(0);
    for (const post of h.posts) expect(post.body.runId).toBe("launch-2");
  });
  test("session-start captures session id and transcript", async () => {
    const h = harness({
      agent: "claude",
      event: "session-start",
      stdin: JSON.stringify({ session_id: "s1", transcript_path: "/tmp/t.jsonl", extra: true }),
    });
    await h.run();
    expect(h.posts).toEqual([
      {
        port: 43123,
        path: "/session-title",
        body: { terminalId: "term-1", sessionId: "s1", transcriptPath: "/tmp/t.jsonl", agent: "claude" },
      },
    ]);
  });

  test("user-prompt posts a turn-start and a title request (fresh turn → working)", async () => {
    const h = harness({
      agent: "claude",
      event: "user-prompt",
      stdin: JSON.stringify({ session_id: "s1", transcript_path: "/tmp/t.jsonl", prompt: "hi" }),
    });
    await h.run();
    expect(h.posts).toEqual([
      { port: 43123, path: "/turn-start", body: { terminalId: "term-1" } },
      {
        port: 43123,
        path: "/session-title",
        body: {
          terminalId: "term-1",
          sessionId: "s1",
          agent: "claude",
          prompt: "hi",
          transcriptPath: "/tmp/t.jsonl",
        },
      },
    ]);
  });

  test("stop sends title, completion, and handler events", async () => {
    const h = harness({
      agent: "claude",
      event: "stop",
      stdin: JSON.stringify({ session_id: "s2", transcript_path: "/tmp/stop.jsonl" }),
    });
    await h.run();
    expect(h.posts).toEqual(expect.arrayContaining([
      { port: 43123, path: "/notify", body: { type: "task_complete", agent: "claude", terminalId: "term-1", transcriptPath: "/tmp/stop.jsonl" } },
      {
        port: 43123,
        path: "/handler-event",
        body: { terminalId: "term-1", agent: "claude", event: "turn_end", transcriptPath: "/tmp/stop.jsonl", sessionId: "s2" },
      },
      {
        port: 43123,
        path: "/session-title",
        body: { terminalId: "term-1", sessionId: "s2", transcriptPath: "/tmp/stop.jsonl", agent: "claude" },
      },
    ]));
  });

  test("permission notification sends handler plus message", async () => {
    const h = harness({
      agent: "claude",
      event: "notification",
      stdin: JSON.stringify({ message: "Claude needs permission", session_id: "s3", transcript_path: "/t" }),
    });
    await h.run();
    expect(h.posts).toEqual(expect.arrayContaining([
      { port: 43123, path: "/notify", body: { type: "permission_request", terminalId: "term-1", message: "Claude needs permission" } },
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1", agent: "claude", event: "awaiting_input",
          transcriptPath: "/t", sessionId: "s3", idleNudge: false,
        },
      },
    ]));
  });

  test("a null transcript_path does not drop the whole event", async () => {
    // Rust/serde agents serialize an absent optional field as JSON `null`, not
    // omission. `.optional()` alone rejects null → the parse fails → every post
    // for the event is silently dropped. Guards the `.nullish()` schemas.
    const h = harness({
      agent: "claude",
      event: "stop",
      stdin: JSON.stringify({ session_id: "s4", transcript_path: null }),
    });
    await h.run();
    expect(h.posts).toEqual(expect.arrayContaining([
      { port: 43123, path: "/notify", body: { type: "task_complete", agent: "claude", terminalId: "term-1" } },
      {
        port: 43123,
        path: "/session-title",
        body: { terminalId: "term-1", sessionId: "s4", agent: "claude" },
      },
    ]));
    expect(h.posts.length).toBe(3);
  });

  test("a missing terminal id omits the field rather than sending an empty string", async () => {
    const h = harness({
      agent: "claude",
      event: "stop",
      stdin: JSON.stringify({ session_id: "s5", transcript_path: "/tmp/t.jsonl" }),
      env: { ANTGRID_TERMINAL_ID: undefined },
    });
    await h.run();
    const notify = h.posts.find((p) => p.path === "/notify");
    expect(notify?.body).toEqual({ type: "task_complete", agent: "claude", transcriptPath: "/tmp/t.jsonl" });
  });

  test("stop-failure maps a rate limit to limit_hit", async () => {
    const h = harness({
      agent: "claude",
      event: "stop-failure",
      stdin: JSON.stringify({
        session_id: "s6",
        transcript_path: "/tmp/fail.jsonl",
        hook_event_name: "StopFailure",
        error: "rate_limit",
      }),
    });
    await h.run();
    expect(h.posts).toEqual([
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1",
          agent: "claude",
          event: "limit_hit",
          transcriptPath: "/tmp/fail.jsonl",
          sessionId: "s6",
          errorClass: "rate_limit",
        },
      },
      { port: 43123, path: "/notify", body: { type: "error", terminalId: "term-1" } },
    ]);
  });

  test("stop-failure maps every non-limit error to turn_failed", async () => {
    for (const error of ["overloaded", "server_error", "unknown", "something_new_upstream"]) {
      const h = harness({
        agent: "claude",
        event: "stop-failure",
        stdin: JSON.stringify({ session_id: "s7", transcript_path: "/t", error }),
      });
      await h.run();
      expect(h.posts).toEqual([
        {
          port: 43123,
          path: "/handler-event",
          body: {
            terminalId: "term-1",
            agent: "claude",
            event: "turn_failed",
            transcriptPath: "/t",
            sessionId: "s7",
            errorClass: error,
          },
        },
        { port: 43123, path: "/notify", body: { type: "error", terminalId: "term-1" } },
      ]);
    }
  });

  test("stop-failure reports a fatal error as a plain turn_end, not a transient", async () => {
    // No wait fixes a bad key or a billing hold, so these must surface
    // immediately as a turn end rather than as a transient to wait out.
    for (const error of [
      "authentication_failed", "oauth_org_not_allowed", "billing_error",
      "invalid_request", "model_not_found", "max_output_tokens",
      "account_on_hold", "verification_required", "cloud_credential_error",
    ]) {
      const h = harness({
        agent: "claude",
        event: "stop-failure",
        stdin: JSON.stringify({ session_id: "s7", transcript_path: "/t", error }),
      });
      await h.run();
      expect(h.posts).toHaveLength(2);
      expect(h.posts[0]!.body).toMatchObject({ event: "turn_end", errorClass: error });
      // StopFailure fires INSTEAD of Stop, so this is the only thing that ever
      // answers the "working" UserPromptSubmit set — without it the session
      // reads as actively working while the agent sits dead at its prompt.
      // Posted for every error class; whether a phone also hears it is decided
      // downstream, by push-dispatcher.ts.
      expect(h.posts[1]!.path).toBe("/notify");
      expect(h.posts[1]!.body).toMatchObject({ type: "error", terminalId: "term-1" });
    }
  });

  test("stop-failure without an error field still reports a transient failure", async () => {
    const h = harness({
      agent: "claude",
      event: "stop-failure",
      stdin: JSON.stringify({ session_id: "s8", transcript_path: null, error: null }),
    });
    await h.run();
    expect(h.posts).toEqual([
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1",
          agent: "claude",
          event: "turn_failed",
          transcriptPath: "",
          sessionId: "s8",
          errorClass: "unknown",
        },
      },
      { port: 43123, path: "/notify", body: { type: "error", terminalId: "term-1" } },
    ]);
  });

  test("stop-failure without a terminal id posts nothing", async () => {
    const h = harness({
      agent: "claude",
      event: "stop-failure",
      stdin: JSON.stringify({ session_id: "s9", error: "rate_limit" }),
      env: { ANTGRID_TERMINAL_ID: undefined },
    });
    await h.run();
    expect(h.posts).toEqual([]);
  });

  test("stop-failure stays claude-only — another agent's allowlist drops it", async () => {
    const h = harness({
      agent: "codex",
      event: "stop-failure",
      stdin: JSON.stringify({ error: "rate_limit" }),
    });
    await h.run();
    expect(h.posts).toEqual([]);
  });

  test("waiting notification posts awaiting_input, not permission_request, plus the handler event", async () => {
    const h = harness({
      agent: "claude",
      event: "notification",
      stdin: JSON.stringify({ message: "Claude is waiting for your input" }),
    });
    await h.run();
    expect(h.posts).toEqual(expect.arrayContaining([
      { port: 43123, path: "/notify", body: { type: "awaiting_input", terminalId: "term-1", message: "Claude is waiting for your input" } },
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1", agent: "claude", event: "awaiting_input",
          transcriptPath: "", sessionId: "", idleNudge: true,
        },
      },
    ]));
  });

  test("a question tool call posts the question event and its own notification", async () => {
    const h = harness({
      agent: "claude",
      event: "question",
      stdin: JSON.stringify({
        tool_name: "AskUserQuestion",
        tool_use_id: "toolu_1",
        tool_input: { questions: [{ question: "Which env?", options: [{ label: "prod" }] }] },
        session_id: "s9",
        transcript_path: "/t",
      }),
    });
    await h.run();
    expect(h.posts).toEqual(expect.arrayContaining([
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1", agent: "claude", event: "question",
          detail: "Which env?", promptId: "toolu_1", promptTool: "AskUserQuestion",
          transcriptPath: "/t", sessionId: "s9",
        },
      },
      { port: 43123, path: "/notify", body: { type: "question", terminalId: "term-1", message: "Which env?" } },
    ]));
  });

  test("a question payload with no question text still names the block from its header", async () => {
    const h = harness({
      agent: "claude",
      event: "question",
      stdin: JSON.stringify({
        tool_use_id: "toolu_2",
        tool_input: { questions: [{ header: "Deploy target" }] },
      }),
    });
    await h.run();
    expect(h.posts.map((p) => p.path)).toEqual(["/handler-event", "/notify"]);
    expect(h.posts[0]!.body.detail).toBe("Deploy target");
    expect(h.posts[1]!.body.message).toBe("Deploy target");
  });

  test("a question without a terminal id posts nothing", async () => {
    // No slot, no supervision: an escalation nobody can route to a session is a
    // stuck row, not a report.
    const h = harness({
      agent: "claude",
      event: "question",
      stdin: JSON.stringify({ tool_use_id: "toolu_3", tool_input: { questions: [{ question: "?" }] } }),
      env: { ANTGRID_TERMINAL_ID: undefined },
    });
    await h.run();
    expect(h.posts).toEqual([]);
  });

  test("the answered question posts its retraction and no notification", async () => {
    const h = harness({
      agent: "claude",
      event: "question-answered",
      stdin: JSON.stringify({
        tool_name: "AskUserQuestion",
        tool_use_id: "toolu_1",
        tool_response: { answers: {} },
        session_id: "s9",
        transcript_path: "/t",
      }),
    });
    await h.run();
    expect(h.posts).toEqual([
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1", agent: "claude", event: "prompt_answered",
          promptId: "toolu_1", transcriptPath: "/t", sessionId: "s9",
        },
      },
    ]);
  });

  test("notification_type classifies the nudge and the block without reading the message", async () => {
    // The verdict must no longer hang on the word "waiting": the CLI names what
    // it is announcing, and the two shapes carry whatever text it likes.
    const nudge = harness({
      agent: "claude",
      event: "notification",
      stdin: JSON.stringify({ notification_type: "idle_prompt", message: "anything at all" }),
    });
    await nudge.run();
    expect(nudge.posts).toEqual(expect.arrayContaining([
      { port: 43123, path: "/notify", body: { type: "awaiting_input", terminalId: "term-1", message: "anything at all" } },
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1", agent: "claude", event: "awaiting_input",
          transcriptPath: "", sessionId: "", idleNudge: true,
        },
      },
    ]));

    const block = harness({
      agent: "claude",
      event: "notification",
      stdin: JSON.stringify({ notification_type: "permission_prompt", message: "anything at all" }),
    });
    await block.run();
    expect(block.posts).toEqual(expect.arrayContaining([
      { port: 43123, path: "/notify", body: { type: "permission_request", terminalId: "term-1", message: "anything at all" } },
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1", agent: "claude", event: "awaiting_input",
          transcriptPath: "", sessionId: "", idleNudge: false,
        },
      },
    ]));
  });

  test.each(["elicitation_dialog", "elicitation_url_dialog"])(
    "%s classifies as a block, same as a permission prompt",
    async (notification_type) => {
      // An MCP elicitation form/link stalls the main turn on the user exactly
      // like a permission prompt does, so it must not fall through to silence.
      const h = harness({
        agent: "claude",
        event: "notification",
        stdin: JSON.stringify({ notification_type, message: "Claude Code needs your input" }),
      });
      await h.run();
      expect(h.posts).toEqual(expect.arrayContaining([
        { port: 43123, path: "/notify", body: { type: "permission_request", terminalId: "term-1", message: "Claude Code needs your input" } },
        {
          port: 43123,
          path: "/handler-event",
          body: {
            terminalId: "term-1", agent: "claude", event: "awaiting_input",
            transcriptPath: "", sessionId: "", idleNudge: false,
          },
        },
      ]));
    },
  );

  test("a notification_type the CLI added but does not classify posts nothing", async () => {
    // A present type outside the allow-list is a real, named event — not a
    // gap the message text should be asked to fill.
    const h = harness({
      agent: "claude",
      event: "notification",
      stdin: JSON.stringify({ notification_type: "agent_needs_input", message: "Claude is waiting for your input" }),
    });
    await h.run();
    expect(h.posts).toEqual([]);
  });

  test("a background agent finishing posts nothing", async () => {
    // A background agent's own completion is not this slot stalling; its
    // message text ("<label> finished") must never be read as a block.
    const h = harness({
      agent: "claude",
      event: "notification",
      stdin: JSON.stringify({ notification_type: "agent_completed", message: "reviewer finished" }),
    });
    await h.run();
    expect(h.posts).toEqual([]);
  });

  test("every other present notification_type posts nothing", async () => {
    for (const notification_type of [
      "worker_permission_prompt", "push_notification", "auth_success",
      "elicitation_complete", "elicitation_response", "computer_use_exit",
    ]) {
      const h = harness({
        agent: "claude",
        event: "notification",
        stdin: JSON.stringify({ notification_type, message: "anything at all" }),
      });
      await h.run();
      expect(h.posts).toEqual([]);
    }
  });

  test("a failed question call reports the same completion as an answered one", async () => {
    // PostToolUseFailure fires INSTEAD of PostToolUse when the call itself
    // fails, so it is the only completion that question ever gets. An Esc at the
    // dialog fires neither; the Interrupt hook below retires that one.
    const h = harness({
      agent: "claude",
      event: "question-answered",
      stdin: JSON.stringify({
        tool_name: "AskUserQuestion",
        tool_use_id: "toolu_9",
        error: "Tool execution failed",
      }),
    });
    await h.run();
    expect(h.posts).toEqual([
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1", agent: "claude", event: "prompt_answered",
          promptId: "toolu_9", transcriptPath: "", sessionId: "",
        },
      },
    ]);
  });

  test("an Interrupt ends the turn without a push", async () => {
    // Shape observed from Claude 2.1.337 when Esc dismissed an AskUserQuestion:
    // no PostToolUseFailure and no Stop came before it.
    const h = harness({
      agent: "claude",
      event: "interrupt",
      stdin: JSON.stringify({
        session_id: "sess-1",
        transcript_path: "/tmp/t.jsonl",
        cwd: "/tmp/project",
        prompt_id: "prompt-1",
        permission_mode: "default",
        hook_event_name: "Interrupt",
        source: "user",
        reason: "permission_denied",
        via: "terminal",
      }),
    });
    await h.run();
    expect(h.posts).toEqual([
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1", agent: "claude", event: "turn_interrupted",
          transcriptPath: "/tmp/t.jsonl", sessionId: "sess-1",
        },
      },
    ]);
  });

  test("a tool call with no id of its own omits promptId rather than sending an empty one", async () => {
    // "" and absent are different facts downstream: an id-less retraction means
    // EVERY prompt on the session is gone, so a question minted with "" and a
    // completion spelled undefined would take an unrelated row with it.
    const asked = harness({
      agent: "claude",
      event: "question",
      stdin: JSON.stringify({ tool_input: { questions: [{ question: "Which env?" }] } }),
    });
    await asked.run();
    expect(asked.posts[0]!.body).not.toHaveProperty("promptId");

    const answered = harness({ agent: "claude", event: "question-answered", stdin: "{}" });
    await answered.run();
    expect(answered.posts[0]!.body).not.toHaveProperty("promptId");
  });

  test("a permission notification carries the tool its sentence names", async () => {
    // The only place the CLI says WHICH call it is blocked on — the Notification
    // payload is {message, title, notification_type} and nothing else — and what
    // keeps a parallel batch's Bash approval from being swallowed as a
    // re-announcement of the question beside it.
    const h = harness({
      agent: "claude",
      event: "notification",
      stdin: JSON.stringify({
        notification_type: "permission_prompt",
        message: "Claude needs your permission to use Bash",
      }),
    });
    await h.run();
    const byPath = Object.fromEntries(h.posts.map((post) => [post.path, post.body]));
    expect(byPath["/handler-event"]!.promptTool).toBe("Bash");
    expect(byPath["/notify"]!.promptTool).toBe("Bash");
  });

  test("the idle nudge names no tool, and neither does a sentence that changed shape", async () => {
    // Absent has to mean "cannot say which prompt this is about", which the host
    // answers by forwarding: a wrong tool name would silence a real block.
    const nudge = harness({
      agent: "claude",
      event: "notification",
      stdin: JSON.stringify({ notification_type: "idle_prompt", message: "Claude is waiting for your input" }),
    });
    await nudge.run();
    for (const post of nudge.posts) expect(post.body).not.toHaveProperty("promptTool");

    const reworded = harness({
      agent: "claude",
      event: "notification",
      stdin: JSON.stringify({ notification_type: "permission_prompt", message: "Approve this tool call?" }),
    });
    await reworded.run();
    for (const post of reworded.posts) expect(post.body).not.toHaveProperty("promptTool");
  });

  test("the Notification group is matched to only the types toPosts classifies", () => {
    // Claude matches a Notification hook's `matcher` against `notification_type`,
    // so this is the other half of the silence above: it keeps the hook process
    // from spawning at all for a type `toPosts` throws away, rather than
    // spawning it and posting nothing.
    const abDir = mkdtempSync(join(tmpdir(), "ab-hookrunner-"));
    pluginDirs.push(abDir);
    const a = augmentAgentLaunch("claude-code", {
      abDir,
      self: { compiled: true, binary: "C:\\Program Files\\Antgrid\\antgrid-bridge.exe" },
    });
    const hooks = JSON.parse(readFileSync(join(a.args[1]!, "hooks", "hooks.json"), "utf8"));
    expect(hooks.hooks.Notification[0].matcher).toBe(
      "permission_prompt|idle_prompt|elicitation_dialog|elicitation_url_dialog",
    );
  });

  test("PostToolUse carries both the AskUserQuestion group and an async catch-all, and only the catch-all is async", () => {
    // The catch-all re-asserts a status the turn already has, so it may run
    // off the critical path; the AskUserQuestion pair orders against the
    // Notification Claude schedules afterward and must stay synchronous.
    const abDir = mkdtempSync(join(tmpdir(), "ab-hookrunner-"));
    pluginDirs.push(abDir);
    const a = augmentAgentLaunch("claude-code", {
      abDir,
      self: { compiled: true, binary: "C:\\Program Files\\Antgrid\\antgrid-bridge.exe" },
    });
    const hooks = JSON.parse(readFileSync(join(a.args[1]!, "hooks", "hooks.json"), "utf8"));
    const groups = hooks.hooks.PostToolUse;
    expect(groups).toHaveLength(2);
    expect(groups[0].matcher).toBe("AskUserQuestion");
    expect(groups[0].hooks[0].async).toBeUndefined();
    expect(groups[1].matcher).toBe("");
    expect(groups[1].hooks[0].async).toBe(true);
  });

  test("tool-done posts /turn-activity", async () => {
    const h = harness({
      agent: "claude",
      event: "tool-done",
      stdin: JSON.stringify({ session_id: "s1" }),
    });
    await h.run();
    expect(h.posts).toEqual([
      { port: 43123, path: "/turn-activity", body: { terminalId: "term-1" } },
    ]);
  });

  test("tool-failed posts /turn-activity — a failed tool is still activity", async () => {
    const h = harness({
      agent: "claude",
      event: "tool-failed",
      stdin: JSON.stringify({ session_id: "s1" }),
    });
    await h.run();
    expect(h.posts).toEqual([
      { port: 43123, path: "/turn-activity", body: { terminalId: "term-1" } },
    ]);
  });

  test("PostToolUseFailure carries both the AskUserQuestion group and an async catch-all, and only the catch-all is async", () => {
    // Same shape as PostToolUse's catch-all: the re-assert reports a fact off
    // the critical path, not an ordering the synchronous AskUserQuestion pair
    // depends on.
    const abDir = mkdtempSync(join(tmpdir(), "ab-hookrunner-"));
    pluginDirs.push(abDir);
    const a = augmentAgentLaunch("claude-code", {
      abDir,
      self: { compiled: true, binary: "C:\\Program Files\\Antgrid\\antgrid-bridge.exe" },
    });
    const hooks = JSON.parse(readFileSync(join(a.args[1]!, "hooks", "hooks.json"), "utf8"));
    const groups = hooks.hooks.PostToolUseFailure;
    expect(groups).toHaveLength(2);
    expect(groups[0].matcher).toBe("AskUserQuestion");
    expect(groups[0].hooks[0].async).toBeUndefined();
    expect(groups[1].matcher).toBe("");
    expect(groups[1].hooks[0].async).toBe(true);
  });
});

describe("Codex hooks", () => {
  test("after-agent accepts the argv payload and posts title plus turn-end", async () => {
    const h = harness({
      agent: "codex",
      event: "after-agent",
      payload: JSON.stringify({ "thread-id": "thread-1" }),
    });
    await h.run();
    expect(h.posts).toEqual(expect.arrayContaining([
      { port: 43123, path: "/session-title", body: { terminalId: "term-1", sessionId: "thread-1", agent: "codex" } },
      { port: 43123, path: "/handler-event", body: { terminalId: "term-1", agent: "codex", event: "turn_end" } },
    ]));
  });

  test("after-agent accepts the underscore thread id alias", async () => {
    const h = harness({ agent: "codex", event: "after-agent", payload: JSON.stringify({ thread_id: "thread-2" }) });
    await h.run();
    expect(h.posts[0]?.body).toMatchObject({ sessionId: "thread-2" });
  });

  test("permission hooks do not announce an escalation before its reviewer decides", async () => {
    const h = harness({ agent: "codex", event: "permission-request", stdin: JSON.stringify({
      session_id: "thread-1", permission_mode: "default",
      tool_name: "Bash", tool_input: { command: "git status" },
    }) });
    await h.run();
    expect(h.posts).toEqual([]);
  });

  test("an Interrupt ends the turn without a push, and answers the hook-alive probe", async () => {
    // Stdin shape measured on codex 0.177.4 when Esc aborted a running turn.
    const h = harness({
      agent: "codex",
      event: "interrupt",
      stdin: JSON.stringify({
        session_id: "thread-1",
        turn_id: "turn-1",
        transcript_path: "/tmp/rollout.jsonl",
        cwd: "/tmp/project",
        hook_event_name: "Interrupt",
        model: "gpt-5",
        permission_mode: "default",
      }),
    });
    await h.run();
    expect(h.posts).toEqual([
      { port: 43123, path: "/hook-alive", body: { terminalId: "term-1" } },
      {
        port: 43123,
        path: "/handler-event",
        body: {
          terminalId: "term-1", agent: "codex", event: "turn_interrupted",
          transcriptPath: "/tmp/rollout.jsonl", sessionId: "thread-1",
        },
      },
    ]);
  });

  test("legacy permission hook is silent while stop and session-start retain their routes", async () => {
    const permission = harness({ agent: "codex", event: "permission-request", stdin: "{}" });
    const stop = harness({ agent: "codex", event: "stop", stdin: "{}" });
    const start = harness({ agent: "codex", event: "session-start", stdin: "{}" });
    await Promise.all([permission.run(), stop.run(), start.run()]);
    expect(permission.posts).toEqual([]);
    expect(stop.posts).toEqual([
      { port: 43123, path: "/hook-alive", body: { terminalId: "term-1" } },
      { port: 43123, path: "/notify", body: { type: "task_complete", terminalId: "term-1" } },
    ]);
    expect(start.posts).toEqual([{ port: 43123, path: "/hook-alive", body: { terminalId: "term-1" } }]);
  });

  test("session-start forwards transcript_path via session-title, alongside hook-alive", async () => {
    const h = harness({
      agent: "codex",
      event: "session-start",
      stdin: JSON.stringify({ session_id: "s1", transcript_path: "/home/u/.codex/sessions/rollout-s1.jsonl" }),
    });
    await h.run();
    expect(h.posts).toEqual(expect.arrayContaining([
      { port: 43123, path: "/hook-alive", body: { terminalId: "term-1" } },
      {
        port: 43123, path: "/session-title",
        body: {
          terminalId: "term-1", sessionId: "s1", agent: "codex",
          transcriptPath: "/home/u/.codex/sessions/rollout-s1.jsonl",
        },
      },
    ]));
  });

  test("session-start with no transcript_path posts only hook-alive", async () => {
    const h = harness({ agent: "codex", event: "session-start", stdin: JSON.stringify({ session_id: "s1" }) });
    await h.run();
    expect(h.posts).toEqual([{ port: 43123, path: "/hook-alive", body: { terminalId: "term-1" } }]);
  });

  test("codex stop forwards last_assistant_message as the notification body", async () => {
    const h = harness({
      agent: "codex",
      event: "stop",
      stdin: JSON.stringify({
        session_id: "s1",
        turn_id: "t1",
        transcript_path: null,
        cwd: "/tmp",
        hook_event_name: "Stop",
        model: "gpt-5.6-sol",
        permission_mode: "bypassPermissions",
        stop_hook_active: false,
        last_assistant_message: "Refactored the parser",
      }),
    });
    await h.run();
    expect(h.posts.find((p) => p.path === "/notify")?.body).toEqual({
      type: "task_complete",
      terminalId: "term-1",
      message: "Refactored the parser",
    });
  });

  test("codex stop still notifies when last_assistant_message is null", async () => {
    const h = harness({
      agent: "codex",
      event: "stop",
      stdin: JSON.stringify({ session_id: "s1", last_assistant_message: null }),
    });
    await h.run();
    expect(h.posts.find((p) => p.path === "/notify")?.body).toEqual({
      type: "task_complete",
      terminalId: "term-1",
    });
  });

  test("codex stop caps an overlong message at MAX_NOTIFICATION_BODY_LEN", async () => {
    const h = harness({
      agent: "codex",
      event: "stop",
      stdin: JSON.stringify({ last_assistant_message: "x".repeat(MAX_NOTIFICATION_BODY_LEN + 50) }),
    });
    await h.run();
    const body = h.posts.find((p) => p.path === "/notify")?.body as { message: string };
    expect(body.message).toHaveLength(MAX_NOTIFICATION_BODY_LEN);
  });

  test("codex stop notifies even when its stdin is not valid json", async () => {
    const h = harness({ agent: "codex", event: "stop", stdin: "not json at all" });
    await h.run();
    expect(h.posts.find((p) => p.path === "/notify")?.body).toEqual({
      type: "task_complete",
      terminalId: "term-1",
    });
  });

  test("post-tool-use posts /turn-activity", async () => {
    const h = harness({ agent: "codex", event: "post-tool-use", stdin: "{}" });
    await h.run();
    expect(h.posts).toEqual([
      { port: 43123, path: "/hook-alive", body: { terminalId: "term-1" } },
      { port: 43123, path: "/turn-activity", body: { terminalId: "term-1" } },
    ]);
  });

  test("post-tool-use posts nothing without a terminal id", async () => {
    const h = harness({ agent: "codex", event: "post-tool-use", stdin: "{}", env: { ANTGRID_TERMINAL_ID: undefined } });
    await h.run();
    expect(h.posts).toEqual([]);
  });

  test("user-prompt posts a turn-start and a title request", async () => {
    const h = harness({
      agent: "codex",
      event: "user-prompt",
      stdin: JSON.stringify({ session_id: "s1", transcript_path: "/tmp/t.jsonl", prompt: "hi" }),
    });
    await h.run();
    expect(h.posts).toEqual([
      { port: 43123, path: "/hook-alive", body: { terminalId: "term-1" } },
      { port: 43123, path: "/turn-start", body: { terminalId: "term-1" } },
      {
        port: 43123,
        path: "/session-title",
        body: {
          terminalId: "term-1",
          sessionId: "s1",
          agent: "codex",
          prompt: "hi",
          transcriptPath: "/tmp/t.jsonl",
        },
      },
    ]);
  });

  test("user-prompt withholds the prompt from a slash command, but still opens the turn", async () => {
    const h = harness({
      agent: "codex",
      event: "user-prompt",
      stdin: JSON.stringify({ session_id: "s1", prompt: "/compact" }),
    });
    await h.run();
    expect(h.posts).toEqual([
      { port: 43123, path: "/hook-alive", body: { terminalId: "term-1" } },
      { port: 43123, path: "/turn-start", body: { terminalId: "term-1" } },
      { port: 43123, path: "/session-title", body: { terminalId: "term-1", sessionId: "s1", agent: "codex" } },
    ]);
  });

  test("user-prompt posts nothing without a terminal id beyond the turn-start-less title", async () => {
    const h = harness({
      agent: "codex", event: "user-prompt", stdin: JSON.stringify({ prompt: "hi" }),
      env: { ANTGRID_TERMINAL_ID: undefined },
    });
    await h.run();
    expect(h.posts).toEqual([]);
  });
});

describe("session capture hooks", () => {
  test("Cursor strips a BOM and only notifies for completed stops", async () => {
    const start = harness({ agent: "cursor", event: "session-start", stdin: `\uFEFF${JSON.stringify({ session_id: "cursor-1" })}` });
    const complete = harness({ agent: "cursor", event: "stop", stdin: `\uFEFF${JSON.stringify({ status: "completed" })}` });
    const aborted = harness({ agent: "cursor", event: "stop", stdin: JSON.stringify({ status: "aborted" }) });
    await Promise.all([start.run(), complete.run(), aborted.run()]);
    expect(start.posts[0]?.body).toEqual({ terminalId: "term-1", sessionId: "cursor-1", agent: "cursor" });
    expect(complete.posts).toEqual([{ port: 43123, path: "/notify", body: { type: "task_complete", terminalId: "term-1" } }]);
    expect(aborted.posts).toEqual([]);
  });

  test("Copilot supports session id aliases, title-only stop, and port-file fallback", async () => {
    const dir = "C:/Users/test/.antgrid";
    const h = harness({
      agent: "github-copilot",
      event: "agent-stop",
      stdin: JSON.stringify({ session: { sessionId: "copilot-1" } }),
      env: { ANTGRID_API_PORT: "", ANTGRID_DIR: dir },
      files: { [`${dir}/api.port`]: "43124\n" },
    });
    await h.run();
    expect(h.posts).toEqual([
      { port: 43124, path: "/handler-event", body: { terminalId: "term-1", agent: "github-copilot", event: "turn_end", closesPrompts: true } },
      {
        port: 43124,
        path: "/session-title",
        body: { terminalId: "term-1", sessionId: "copilot-1", agent: "github-copilot", titleOnly: true },
      },
    ]);
  });
});

describe("fail-open boundaries", () => {
  test("malformed payload, invalid port, missing environment, and unknown event post nothing", async () => {
    const cases = [
      harness({ agent: "claude", event: "session-start", stdin: "not json" }),
      harness({ agent: "claude", event: "stop", stdin: "{}", env: { ANTGRID_API_PORT: "70000" } }),
      harness({ agent: "cursor", event: "stop", stdin: JSON.stringify({ status: "completed" }), env: { ANTGRID_API_PORT: "", ANTGRID_DIR: "" } }),
      harness({ agent: "claude", event: "unknown", stdin: "{}" }),
    ];
    await Promise.all(cases.map((h) => h.run()));
    for (const h of cases) expect(h.posts).toEqual([]);
  });

  test("post failures are swallowed", async () => {
    await expect(
      runHookInvocation(
        { agent: "codex", event: "stop" },
        {
          env: { ANTGRID_API_PORT: "43123" },
          readStdin: async () => "{}",
          readFile: () => "",
          post: async () => { throw new Error("offline"); },
        },
      ),
    ).resolves.toBeUndefined();
  });

  test("posts for one event start concurrently", async () => {
    let started = 0;
    let release!: () => void;
    const gate = new Promise<void>((resolve) => {
      release = resolve;
    });
    await runHookInvocation(
      { agent: "claude", event: "stop" },
      {
        env: { ANTGRID_API_PORT: "43123", ANTGRID_TERMINAL_ID: "term-1" },
        readStdin: async () => JSON.stringify({ session_id: "s1" }),
        readFile: () => "",
        post: async () => {
          started += 1;
          if (started === 3) release();
          await gate;
        },
      },
    );
    expect(started).toBe(3);
  });

  test("stdin reader truncates at the fixed byte limit", async () => {
    const raw = "x".repeat(MAX_HOOK_STDIN_BYTES + 100);
    const value = await readHookStdin(Readable.from([raw]), 500);
    expect(Buffer.byteLength(value)).toBe(MAX_HOOK_STDIN_BYTES);
  });

  test("stdin reader returns at its drain deadline", async () => {
    const stdin = new PassThrough();
    stdin.write("partial");
    expect(await readHookStdin(stdin, 10)).toBe("partial");
    stdin.destroy();
  });
});
