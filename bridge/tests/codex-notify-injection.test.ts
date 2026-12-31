import { expect, test } from "bun:test";
import { augmentAgentLaunch } from "../src/agent-runtime";
import { buildCodexNotifyInjection } from "../../packages/antgrid-agents/src/agents/codex/hooks";

const HOOK_COMMAND = { binary: "/Applications/O'Brien/Antgrid App/antgrid-bridge", preargs: ["hook"] };

// The single self-invocation decision `augmentAgentLaunch` derives both the
// hook command and the MCP command from; resolves to HOOK_COMMAND above.
const BRIDGE_SELF = { compiled: true, binary: HOOK_COMMAND.binary };

test("codex hook command defs contain no raw backslash", () => {
  const defs = buildCodexNotifyInjection(HOOK_COMMAND).filter((a) =>
    /^hooks\.(PermissionRequest|Stop|SessionStart)=/.test(a),
  );
  expect(defs.length).toBe(2);
  for (const def of defs) {
    expect(def.replace(/\\"/g, "")).not.toContain("\\");
  }
});

test("codex notify value contains bridge argv and no Node runtime", () => {
  const { args } = augmentAgentLaunch("codex", { abDir: "/tmp/abdir", self: BRIDGE_SELF });
  const notifyArg = args.find((a) => a.startsWith("notify="));
  expect(notifyArg).toBeDefined();
  expect(notifyArg).not.toContain("\\");
  expect(notifyArg).toContain("antgrid-bridge");
  expect(notifyArg).not.toMatch(/\bnode(?:\.exe)?\b/i);
});
