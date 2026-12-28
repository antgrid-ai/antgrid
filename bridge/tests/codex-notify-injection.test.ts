import { expect, test } from "bun:test";
import { augmentAgentLaunch } from "../src/agent-runtime";
import { buildCodexNotifyInjection } from "../../packages/antgrid-agents/src/agents/codex/hooks";
import { computeCommandHookHash, hookStateKey, EVENT_LABELS } from "../../packages/antgrid-agents/src/agents/codex/hook-fingerprint";

const HOOK_COMMAND = { binary: "/Applications/O'Brien/Antgrid App/antgrid-bridge", preargs: ["hook"] };

// The single self-invocation decision `augmentAgentLaunch` derives both the
// hook command and the MCP command from; resolves to HOOK_COMMAND above.
const BRIDGE_SELF = { compiled: true, binary: HOOK_COMMAND.binary };

test("injects hook defs and a matching pre-seeded trusted_hash", () => {
  const args = buildCodexNotifyInjection(HOOK_COMMAND);
  const joined = args.join(" ");
  expect(joined).not.toContain("hooks.PermissionRequest=");
  expect(joined).toContain("hooks.Stop=");
  expect(joined).toContain("hooks.state=");
  const cmdMatch = joined.match(/hooks\.Stop=.*?command="((?:\\.|[^"\\])*)"/);
  expect(cmdMatch).not.toBeNull();
  const stopCmd = cmdMatch![1].replace(/\\(["\\])/g, "$1");
  const stopHash = computeCommandHookHash({ eventLabel: EVENT_LABELS.Stop, command: stopCmd, timeoutSec: 600 });
  expect(joined).toContain(stopHash);
  expect(joined).toContain(hookStateKey(EVENT_LABELS.Stop, 0, 0));
});

test("the Interrupt hook asks for codex's 3 s maximum and is trusted with it", () => {
  // Codex clamps an Interrupt timeout to 1-3 s before hashing it, so only a
  // hash over the clamped value is trusted (hooks/list on 0.177.4 and 0.180.0).
  const args = buildCodexNotifyInjection(HOOK_COMMAND);
  const def = args.find((a) => a.startsWith("hooks.Interrupt="));
  expect(def).toBeDefined();
  expect(def).toContain(",timeout=3}");
  const cmd = def!.match(/command="((?:\\.|[^"\\])*)"/)![1].replace(/\\(["\\])/g, "$1");
  const state = args.find((a) => a.startsWith("hooks.state="))!;
  const hash = computeCommandHookHash({ eventLabel: EVENT_LABELS.Interrupt, command: cmd, timeoutSec: 3 });
  expect(state).toContain(`'${hookStateKey(EVENT_LABELS.Interrupt, 0, 0)}'={trusted_hash="${hash}"}`);
});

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

test("codex hooks.state keys are TOML literal strings", () => {
  const stateArg = buildCodexNotifyInjection(HOOK_COMMAND).find((a) => a.startsWith("hooks.state="));
  expect(stateArg).toBeDefined();
  const stopKey = hookStateKey(EVENT_LABELS.Stop, 0, 0);
  expect(stateArg).toContain(`'${stopKey}'={trusted_hash=`);
  expect(stateArg).not.toContain(`"${stopKey}"=`);
});
