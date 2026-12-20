import { describe, expect, test } from "bun:test";
import { programStatusSignal } from "../src/program-status";
import { routeScannerEvent } from "../src/terminal-session";
import { agentSpec } from "../src/agent-runtime";

describe("programStatusSignal", () => {
  test("working opens a turn", () => {
    expect(programStatusSignal({ state: "working" })).toEqual({ kind: "turn-start" });
  });

  test("done is a completion carrying the agent's own words", () => {
    expect(programStatusSignal({ state: "done", msg: "Fixed it" }))
      .toEqual({ kind: "notify", notificationType: "task_complete", message: "Fixed it" });
    expect(programStatusSignal({ state: "done" }))
      .toEqual({ kind: "notify", notificationType: "task_complete", message: "Task complete" });
  });

  test("idle closes an open turn without a push", () => {
    expect(programStatusSignal({ state: "idle" })).toEqual({ kind: "turn-end" });
  });

  test("blocked maps each kind to its attention type", () => {
    expect(programStatusSignal({ state: "blocked", kind: "permission" }))
      .toMatchObject({ notificationType: "permission_request" });
    expect(programStatusSignal({ state: "blocked", kind: "question", msg: "Which?" }))
      .toEqual({ kind: "notify", notificationType: "question", message: "Which?" });
    expect(programStatusSignal({ state: "blocked", kind: "auth" }))
      .toMatchObject({ notificationType: "awaiting_input" });
    // No kind is still a block that needs the user.
    expect(programStatusSignal({ state: "blocked" })).toMatchObject({ notificationType: "permission_request" });
  });

  test("error is an error notification and clear is an answer", () => {
    expect(programStatusSignal({ state: "error" })).toMatchObject({ notificationType: "error" });
    expect(programStatusSignal({ state: "clear" })).toEqual({ kind: "answered" });
  });
});

describe("status routing", () => {
  test("a status event reaches only the status sink", () => {
    const seen: string[] = [];
    routeScannerEvent({ kind: "status", status: { state: "done" } },
      () => seen.push("title"), () => seen.push("notification"), (s) => seen.push(`status:${s.state}`));
    expect(seen).toEqual(["status:done"]);
  });
});

describe("which agents are read", () => {
  test("agy and vibe declare program status", () => {
    expect(agentSpec("antigravity")?.programStatus).toBe(true);
    expect(agentSpec("mistral-vibe")?.programStatus).toBe(true);
  });

  test("agents whose hooks already report these facts do not", () => {
    for (const tool of ["claude-code", "codex", "github-copilot", "opencode"]) {
      expect(agentSpec(tool)?.programStatus).not.toBe(true);
    }
  });
});
