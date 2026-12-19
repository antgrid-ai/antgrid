import { expect, test } from "bun:test";
import { createAgentRuntime } from "antgrid-agents/runtime";
import { createAgentRegistry } from "antgrid-agents/registry";
import type { AgentDefinition } from "antgrid-agents/runtime";
import type { AgentHostServices, AgentLogger } from "antgrid-agents/host";
import { AGENTS, builtinRegistry } from "../src/agents/registry";
import { leadViolation, leadViolationCode } from "../src/agents/lead-profile";
import { serviceAdapter } from "./fixtures/service-adapter";

const logger: AgentLogger = { child: () => logger, debug() {}, info() {}, warn() {}, error() {} };
const host: AgentHostServices = {
  logger, stateDirectory: () => "lead-registry", hookCommand: () => ({ binary: "unused", preargs: [] }),
  killChildTree: async () => {}, stripInheritedCertOverrides: (env) => env,
};

test("claude-code and codex are lead-capable lead workers", () => {
  for (const id of ["claude-code", "codex"] as const) {
    expect(AGENTS[id].lead).toEqual({ capable: true });
    expect(AGENTS[id].leadWorker).toBe(true);
  }
});

test("github-copilot is not yet lead-capable and not a worker", () => {
  expect(AGENTS["github-copilot"].lead).toEqual({ capable: false, reason: "not_yet" });
  expect(AGENTS["github-copilot"].leadWorker).toBeUndefined();
});

test("opencode is neither a lead nor a lead worker", () => {
  expect(AGENTS.opencode.lead).toBeUndefined();
  expect(AGENTS.opencode.leadWorker).toBeUndefined();
});

test("other agents are absent and read as no_read_only", () => {
  const runtime = createAgentRuntime({ registry: builtinRegistry, host });
  expect(runtime.leadCapable("opencode")).toBe(false);
  expect(runtime.leadUnavailable("opencode")).toBe("no_read_only");
  expect(runtime.leadUnavailable("github-copilot")).toBe("not_yet");
  expect(runtime.leadUnavailable("claude-code")).toBeUndefined();
  expect(runtime.leadUnavailable("nope")).toBe("no_read_only");
});

test("the registration schema rejects a malformed lead flag", () => {
  const build = (extra: object) => () => {
    const base = serviceAdapter();
    const adapter: AgentDefinition = { ...base, create: (h) => ({ ...base.create(h), ...extra }) };
    return createAgentRuntime({ registry: createAgentRegistry([["service", adapter]]), host });
  };
  expect(build({ lead: { capable: false } })).toThrow();
  expect(build({ leadWorker: false })).toThrow();
});

test("leadViolationCode maps each prefix", () => {
  expect(leadViolationCode(leadViolation("configUnreadable", "x"))).toBe("LEAD_CONFIG_UNREADABLE");
  expect(leadViolationCode(leadViolation("configConflict", "x"))).toBe("LEAD_CONFIG_CONFLICT");
  expect(leadViolationCode(leadViolation("sandboxNotReadOnly", "x"))).toBe("LEAD_SANDBOX_NOT_READ_ONLY");
  expect(leadViolationCode(leadViolation("toolsMismatch", "x"))).toBe("LEAD_SANDBOX_NOT_READ_ONLY");
  expect(leadViolationCode("garbage")).toBe("LEAD_SANDBOX_NOT_READ_ONLY");
});
