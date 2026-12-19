// The declarations every hook profile now carries — `posts` and
// `turnBoundaryEvents` — and the two cross-agent answers derived from them.
// Pinned per agent because the whole point of pushing them into the profiles is
// that a per-agent change cannot silently move a cross-agent verdict.
import { describe, expect, test } from "bun:test";
import { AGENTS, handlerObservable, needsKeystrokeTurnStart, transcriptInterruptFor } from "../../packages/antgrid-agents/src/agents/registry";
import { injectsHookAliveProbe, opensProvisionalTurn } from "../src/agent-runtime";
import type { AgentKey } from "../../packages/antgrid-agents/src/agents/types";

const AGENT_KEYS = [
  "claude-code", "codex", "opencode", "cursor-agent",
  "github-copilot", "antigravity", "kilo", "kimi", "mistral-vibe",
] as const;

/** Compile-time completeness: a table missing a key fails to typecheck. */
type PerAgent<T> = Record<AgentKey, T>;

describe("hook profile declarations", () => {
  test("every declared turn boundary is an event the agent actually dispatches", () => {
    for (const key of AGENT_KEYS) {
      const hooks = AGENTS[key].hooks;
      if (!hooks) continue;
      for (const event of [...hooks.turnBoundaryEvents.start, ...hooks.turnBoundaryEvents.end]) {
        expect(hooks.events).toContain(event);
      }
    }
  });

  test("only the agents with an installed integration declare posts", () => {
    const expected: PerAgent<readonly string[] | null> = {
      "claude-code": ["/session-title", "/turn-start", "/turn-activity", "/notify", "/handler-event", "/memory/bootstrap"],
      codex: ["/session-title", "/handler-event", "/notify", "/hook-alive", "/turn-activity", "/turn-start", "/memory/bootstrap"],
      // Posted from inside opencode's own runtime, so this list is deliberately
      // NOT derivable from its (empty) `events`.
      opencode: ["/session-title", "/turn-start", "/turn-activity", "/notify", "/handler-event", "/memory/bootstrap"],
      "cursor-agent": ["/session-title", "/notify"],
      "github-copilot": ["/session-title", "/turn-start", "/turn-activity", "/handler-event"],
      // Posted by the bare-`node` hook script agy's global hooks.json runs, so
      // this list is not derivable from its (empty) `events` either.
      antigravity: ["/session-title", "/notify"],
      kilo: ["/session-title"],
      kimi: ["/session-title"],
      "mistral-vibe": ["/session-title"],
    };
    for (const key of AGENT_KEYS) {
      expect(AGENTS[key].hooks?.posts ?? null).toEqual(expected[key] as never);
    }
  });

  test("copilot alone declares the api.port fallback", () => {
    for (const key of AGENT_KEYS) {
      expect(AGENTS[key].hooks?.portFileFallback).toBe(
        key === "github-copilot" ? true : (undefined as never),
      );
    }
  });
});

describe("needsKeystrokeTurnStart", () => {
  test("true only for agents that report turn ends and no turn start", () => {
    const expected: PerAgent<boolean> = {
      "claude-code": false,
      // Codex (UserPromptSubmit) and Copilot (userPromptSubmitted) report
      // their own turn start, so neither is in the inferred set.
      codex: false,
      opencode: false,
      "cursor-agent": true,
      "github-copilot": false,
      antigravity: false,
      kilo: false,
      kimi: false,
      "mistral-vibe": false,
    };
    for (const key of AGENT_KEYS) expect(needsKeystrokeTurnStart(key)).toBe(expected[key]);
  });

  test("an unknown tool and an unnamed one both decline the inference", () => {
    expect(needsKeystrokeTurnStart("some-shell")).toBe(false);
    expect(needsKeystrokeTurnStart(undefined)).toBe(false);
  });

  // expireTurns exempts these sessions from the idle decay because nothing can
  // re-assert a falsely decayed turn; an agent here that gained a tool hook
  // would make that exemption unnecessary.
  test("no keystroke-inferred agent posts /turn-activity", () => {
    for (const key of AGENT_KEYS) {
      if (needsKeystrokeTurnStart(key)) expect(AGENTS[key].hooks?.posts).not.toContain("/turn-activity");
    }
  });
});

describe("opensProvisionalTurn", () => {
  test("codex and copilot open a submitted prompt's turn ahead of their start hook", () => {
    for (const key of AGENT_KEYS) {
      expect(opensProvisionalTurn(key)).toBe(key === "codex" || key === "github-copilot");
    }
  });
});

describe("injectsHookAliveProbe", () => {
  test("codex alone probes the hook channel at session start", () => {
    for (const key of AGENT_KEYS) expect(injectsHookAliveProbe(key)).toBe(key === "codex");
    expect(injectsHookAliveProbe("some-shell")).toBe(false);
  });
});

describe("handlerObservable", () => {
  test("terminal mode needs an integration that posts /handler-event", () => {
    const expected: PerAgent<boolean> = {
      "claude-code": true,
      codex: true,
      opencode: true,
      "cursor-agent": false,
      "github-copilot": false,
      antigravity: false,
      kilo: false,
      kimi: false,
      "mistral-vibe": false,
    };
    for (const key of AGENT_KEYS) expect(handlerObservable(key, "terminal")).toBe(expected[key]);
  });

  test("chat mode needs only a driver — the engine taps its frames in-process", () => {
    const expected: PerAgent<boolean> = {
      "claude-code": true,
      codex: true,
      opencode: true,
      "cursor-agent": false,
      "github-copilot": false,
      antigravity: false,
      kilo: false,
      kimi: false,
      "mistral-vibe": false,
    };
    for (const key of AGENT_KEYS) expect(handlerObservable(key, "chat")).toBe(expected[key]);
  });

  test("an unknown tool and an unnamed one are unobservable in both modes", () => {
    for (const mode of ["terminal", "chat"] as const) {
      expect(handlerObservable("some-shell", mode)).toBe(false);
      expect(handlerObservable(undefined, mode)).toBe(false);
    }
  });
});

describe("transcriptInterruptFor", () => {
  test("claude and codex are the only agents that declare a transcript-interrupt predicate", () => {
    for (const key of AGENT_KEYS) {
      const predicate = transcriptInterruptFor(key);
      if (key === "claude-code" || key === "codex") expect(typeof predicate).toBe("function");
      else expect(predicate).toBeUndefined();
    }
  });

  test("an unknown tool and an unnamed one both decline", () => {
    expect(transcriptInterruptFor("some-shell")).toBeUndefined();
    expect(transcriptInterruptFor(undefined)).toBeUndefined();
  });

  test("claude's predicate matches the transcript's own interrupted-turn entry", () => {
    const predicate = transcriptInterruptFor("claude-code")!;
    expect(predicate({
      type: "user",
      message: { role: "user", content: [{ type: "text", text: "[Request interrupted by user]" }] },
    })).toBe(true);
    expect(predicate({
      type: "user",
      message: { role: "user", content: [{ type: "text", text: "hello" }] },
    })).toBe(false);
  });

  test("codex's predicate matches turn_aborted/interrupted", () => {
    const predicate = transcriptInterruptFor("codex")!;
    expect(predicate({ type: "event_msg", payload: { type: "turn_aborted", reason: "interrupted" } })).toBe(true);
    expect(predicate({ type: "event_msg", payload: { type: "agent_message" } })).toBe(false);
  });
});
