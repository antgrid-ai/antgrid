import { describe, expect, test } from "bun:test";
import {
  isCurrentLead, PersistedLeadRoleSchema, PersistedLeadTaskIdSchema,
  type LeadErrorCode, type LeadGuardContext, type LeadGuardVerb, type LeadRowFields,
} from "../../src/lead/contracts";
import { leadVerbRefusal } from "../../src/lead/session-guards";

const LEAD: LeadRowFields & { tool?: string } = { id: "lead1", role: "lead", tool: "claude-code" };
const WORKER: LeadRowFields & { tool?: string } = { id: "w1", leadTaskId: "t1", tool: "claude-code" };
const PLAIN: LeadRowFields & { tool?: string } = { id: "p1", tool: "claude-code" };
const LOCAL = { local: true };
const PHONE = { local: false };

function ctx(over: Partial<LeadGuardContext> = {}): LeadGuardContext {
  return {
    taskClosed: () => false,
    gatedChatMode: (tool, id) => tool === "claude-code" && (id === "default" || id === "plan"),
    workerLaunchMode: () => "acceptEdits",
    permissionOptionKind: (_s, _p, o) => (o === "always" ? "allow_always" : o === "once" ? "allow_once" : undefined),
    ...over,
  };
}
const code = (e: LeadRowFields & { tool?: string }, verb: LeadGuardVerb, detail?: Parameters<typeof leadVerbRefusal>[2], client = LOCAL, c = ctx()) =>
  leadVerbRefusal(e, verb, detail, client, c)?.code ?? null;

describe("the lead row", () => {
  test("agent:prompt is LEAD_USE_SAY with or without a command", () => {
    expect(code(LEAD, "agent:prompt")).toBe("LEAD_USE_SAY");
    expect(code(LEAD, "agent:prompt", undefined, PHONE)).toBe("LEAD_USE_SAY");
    expect(leadVerbRefusal(LEAD, "agent:prompt", undefined, LOCAL, ctx())?.message).toBe("Send it in the orchestrator chat.");
  });

  test("set-config model and effort are allowed, anything else is locked", () => {
    expect(code(LEAD, "agent:set-config", { key: "model", value: "x" })).toBeNull();
    expect(code(LEAD, "agent:set-config", { key: "effort", value: "high" })).toBeNull();
    expect(code(LEAD, "agent:set-config", { key: "mode", value: "default" })).toBe("LEAD_ROW_LOCKED");
    expect(code(LEAD, "agent:set-config", { key: "fast", value: true })).toBe("LEAD_ROW_LOCKED");
    expect(code(LEAD, "agent:set-config")).toBe("LEAD_ROW_LOCKED");
  });

  test("the chat's Stop is allowed", () => {
    expect(code(LEAD, "agent:cancel")).toBeNull();
    expect(code(LEAD, "agent:task-stop")).toBeNull();
  });

  test("the lead has no prompts to resolve", () => {
    expect(code(LEAD, "agent:permission-resolve")).toBe("LEAD_ROW_LOCKED");
    expect(code(LEAD, "agent:question-resolve")).toBe("LEAD_ROW_LOCKED");
  });

  test("compact and revert are locked", () => {
    expect(code(LEAD, "agent:session-action")).toBe("LEAD_ROW_LOCKED");
  });

  test.each([
    "session:start", "session:stop", "session:restart", "session:rename", "session:archive", "session:unarchive",
    "session:delete", "session:setup", "session:set-mode", "session:fork",
  ] as const)("%s is locked", (verb) => {
    expect(code(LEAD, verb)).toBe("LEAD_ROW_LOCKED");
  });

  test.each(["terminal:start", "terminal:stop", "terminal:forget", "terminal:input", "terminal:resize"] as const)("%s is locked", (verb) => {
    expect(code(LEAD, verb)).toBe("LEAD_ROW_LOCKED");
  });
});

describe("a lead-made worker row", () => {
  test("a prompt from loopback is allowed and one from a phone is refused", () => {
    expect(code(WORKER, "agent:prompt", undefined, LOCAL)).toBeNull();
    expect(code(WORKER, "agent:prompt", undefined, PHONE)).toBe("LEAD_REMOTE_PROMPT");
    expect(leadVerbRefusal(WORKER, "agent:prompt", undefined, PHONE, ctx())?.message).toBe("Step in on your computer.");
  });

  test("the user acting directly is allowed", () => {
    for (const verb of ["agent:question-resolve", "agent:cancel", "agent:task-stop"] as const) expect(code(WORKER, verb)).toBeNull();
    expect(code(WORKER, "agent:permission-resolve", { permissionId: "p", optionId: "once" })).toBeNull();
    expect(code(WORKER, "agent:permission-resolve", { permissionId: "p", optionId: "unknown" })).toBeNull();
    expect(code(WORKER, "agent:permission-resolve")).toBeNull();
  });

  test("a direct allow_always resolve is refused", () => {
    expect(code(WORKER, "agent:permission-resolve", { permissionId: "p", optionId: "always" })).toBe("LEAD_WORKER_GATED");
    expect(code(WORKER, "agent:permission-resolve", { permissionId: "p", optionId: "always" }, PHONE)).toBe("LEAD_WORKER_GATED");
  });

  test("set-config model and effort are allowed", () => {
    expect(code(WORKER, "agent:set-config", { key: "model", value: "x" })).toBeNull();
    expect(code(WORKER, "agent:set-config", { key: "effort", value: "low" })).toBeNull();
  });

  test("set-config mode is allowed only for a gated mode or the launch mode", () => {
    expect(code(WORKER, "agent:set-config", { key: "mode", value: "default" })).toBeNull();
    expect(code(WORKER, "agent:set-config", { key: "mode", value: "plan" })).toBeNull();
    expect(code(WORKER, "agent:set-config", { key: "mode", value: "acceptEdits" })).toBeNull();
    expect(code(WORKER, "agent:set-config", { key: "mode", value: "bypassPermissions" })).toBe("LEAD_WORKER_GATED");
    expect(code(WORKER, "agent:set-config", { key: "mode", value: "auto" })).toBe("LEAD_WORKER_GATED");
    expect(code(WORKER, "agent:set-config", { key: "mode", value: 3 })).toBe("LEAD_WORKER_GATED");
    expect(code({ ...WORKER, tool: "codex" }, "agent:set-config", { key: "mode", value: "default" })).toBe("LEAD_WORKER_GATED");
    expect(code({ ...WORKER, tool: "codex" }, "agent:set-config", { key: "mode", value: "acceptEdits" }, LOCAL,
      ctx({ workerLaunchMode: () => undefined }))).toBe("LEAD_WORKER_GATED");
  });

  test("set-mode to terminal, fork and start are gated", () => {
    expect(code(WORKER, "session:set-mode")).toBe("LEAD_WORKER_GATED");
    expect(code(WORKER, "session:fork")).toBe("LEAD_WORKER_GATED");
    expect(code(WORKER, "session:start")).toBe("LEAD_WORKER_GATED");
  });

  test("delete and archive wait for the task to close", () => {
    const open = ctx({ taskClosed: () => false });
    const closed = ctx({ taskClosed: () => true });
    for (const verb of ["session:delete", "session:archive"] as const) {
      expect(code(WORKER, verb, undefined, LOCAL, open)).toBe("LEAD_WORKER_GATED");
      expect(code(WORKER, verb, undefined, LOCAL, closed)).toBeNull();
    }
  });

  test("delete of a worker whose task is unknown is refused", () => {
    const unknown = ctx({ taskClosed: () => undefined });
    expect(code(WORKER, "session:delete", undefined, LOCAL, unknown)).toBe("LEAD_WORKER_GATED");
    expect(code(WORKER, "session:archive", undefined, LOCAL, unknown)).toBe("LEAD_WORKER_GATED");
    const damaged = { ...WORKER, leadTaskId: "unreadable" };
    expect(code(damaged, "session:delete", undefined, LOCAL, ctx({ taskClosed: (id) => (id === "unreadable" ? undefined : true) }))).toBe("LEAD_WORKER_GATED");
  });

  test("stop, rename and restart are allowed", () => {
    for (const verb of ["session:stop", "session:rename", "session:restart"] as const) expect(code(WORKER, verb)).toBeNull();
  });
});

describe("other rows and internal calls", () => {
  test("an ordinary row is never refused", () => {
    for (const verb of ["agent:prompt", "session:delete", "session:start", "session:fork", "bus:start"] as const) {
      expect(code(PLAIN, verb, undefined, PHONE)).toBeNull();
    }
  });

  test("an internal call skips the tables", () => {
    expect(leadVerbRefusal(LEAD, "session:start", undefined, LOCAL, ctx(), { internal: true })).toBeNull();
    expect(leadVerbRefusal(WORKER, "session:delete", undefined, LOCAL, ctx(), { internal: true })).toBeNull();
    expect(leadVerbRefusal(WORKER, "session:start", undefined, PHONE, ctx(), { internal: true })).toBeNull();
  });

  test("bus:start on a lead row or a lead-made worker is refused, including a damaged marker", () => {
    expect(code(LEAD, "bus:start")).toBe("LEAD_ROW_LOCKED");
    expect(code(WORKER, "bus:start")).toBe("LEAD_WORKER_GATED");
    expect(code({ id: "x", role: "unreadable" }, "bus:start")).toBe("LEAD_ROW_LOCKED");
    expect(code({ id: "x", leadTaskId: "unreadable" }, "bus:start")).toBe("LEAD_WORKER_GATED");
  });

  test("bus:start on a worker is refused", () => {
    expect(code(WORKER, "bus:start")).toBe("LEAD_WORKER_GATED");
    expect(code(LEAD, "bus:start")).toBe("LEAD_ROW_LOCKED");
  });

  test("a damaged role field reads as the marker and the row is never started", () => {
    const role = PersistedLeadRoleSchema.parse(42);
    const taskId = PersistedLeadTaskIdSchema.parse("");
    expect(role).toBe("unreadable");
    expect(taskId).toBe("unreadable");
    const row = { id: "r1", role } as LeadRowFields;
    expect(code(row, "session:start")).toBe("LEAD_ROW_LOCKED");
    expect(code(row, "bus:start")).toBe("LEAD_ROW_LOCKED");
    // The marker is never the current lead, so an internal start has to refuse it too.
    expect(isCurrentLead(row, { lead: { sessionId: "r1", tool: "claude-code", concurrency: 3, workerMode: "auto", cleanupAfterDays: 7, status: "running", openedAt: 1 } })).toBe(false);
    expect(code({ id: "r2", leadTaskId: taskId }, "session:start")).toBe("LEAD_WORKER_GATED");
  });

  test("every refusal carries a sentence for the Lead and a known code", () => {
    const codes = new Set<LeadErrorCode>();
    for (const e of [LEAD, WORKER]) {
      for (const verb of ["agent:prompt", "session:start", "session:delete"] as const) {
        const r = leadVerbRefusal(e, verb, undefined, PHONE, ctx());
        if (r) {
          codes.add(r.code);
          expect(r.message.length).toBeGreaterThan(0);
        }
      }
    }
    expect([...codes].sort()).toEqual(["LEAD_REMOTE_PROMPT", "LEAD_ROW_LOCKED", "LEAD_USE_SAY", "LEAD_WORKER_GATED"]);
  });
});
