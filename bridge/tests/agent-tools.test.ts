import { expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createMessage, parseMessage, AbMessageSchema } from "../src/protocol";
import { HostServer } from "../src/host-server";
import { buildAgentCatalog } from "../src/agent-catalog";
import { AGENTS } from "../../packages/antgrid-agents/src/agents/registry";

test("agent:tools round-trips through the schema", () => {
  const msg = createMessage("agent:tools", {
    tools: [
      { tool: "claude-code", path: "/usr/bin/claude", chatCapable: true, label: "Claude Code" },
    ],
  });
  expect(msg.type).toBe("agent:tools");
  const parsed = parseMessage(JSON.stringify(msg));
  expect(parsed).not.toBeNull();
  expect((parsed as any).tools[0].tool).toBe("claude-code");
  expect((parsed as any).tools[0].chatCapable).toBe(true);
  // The schema is what parseMessage keeps: an unlisted field is stripped here
  // and the app's picker silently loses the name it renders.
  expect((parsed as any).tools[0].label).toBe("Claude Code");
});

test("agent:tools accepts entries without chatCapable (back-compat)", () => {
  const msg = createMessage("agent:tools", {
    tools: [{ tool: "claude-code", path: "/usr/bin/claude" }],
  });
  const parsed = parseMessage(JSON.stringify(msg));
  expect(parsed).not.toBeNull();
  expect((parsed as any).tools[0].chatCapable).toBeUndefined();
});

test("buildToolsAdvertisement returns detected tools stamped with chatCapable", async () => {
  // PATH override is the seam detectInstalledTools already exposes; here we just
  // assert the host wraps detectInstalledTools() output with the chatCapable flag.
  // Discovery also searches per-user install folders (pip --user Scripts, ~/.claude/local),
  // so point them at an empty directory or a tool installed on this machine leaks in.
  const empty = mkdtempSync(join(tmpdir(), "agent-tools-empty-"));
  const saved = { APPDATA: process.env.APPDATA, HOME: process.env.HOME, USERPROFILE: process.env.USERPROFILE };
  Object.assign(process.env, { APPDATA: empty, HOME: empty, USERPROFILE: empty });
  try {
    const host = Object.create(HostServer.prototype) as HostServer;
    const payload = await (host as any).buildToolsAdvertisement({
      pathOverride: "", // empty PATH → no tools found → []
    });
    expect(Array.isArray(payload)).toBe(true);
    expect(payload.length).toBe(0);
  } finally {
    for (const [k, v] of Object.entries(saved)) { if (v === undefined) delete process.env[k]; else process.env[k] = v; }
    rmSync(empty, { recursive: true, force: true });
  }
});

test("buildAgentCatalog describes the whole registry in declaration order", () => {
  const catalog = buildAgentCatalog(undefined, { leadOn: false });
  expect(catalog.map((d) => d.tool)).toEqual(Object.keys(AGENTS));
  const byKey = Object.fromEntries(catalog.map((d) => [d.tool, d]));
  expect(byKey["claude-code"]).toEqual({
    tool: "claude-code",
    label: "Claude Code",
    installUrl: AGENTS["claude-code"].installUrl,
    chatCapable: true,
    judgeCapable: false,
    handler: { terminal: false, chat: false },
    approvalPolicies: { terminal: ["default", "bypass"], chat: ["default", "bypass"] },
    approvalPolicyRisk: "bypasses-approvals",
    leadCapable: false,
    leadUnavailable: "no_read_only",
  });
  expect(byKey["kilo"]).toEqual({
    tool: "kilo",
    label: "Kilo",
    installUrl: AGENTS.kilo.installUrl,
    chatCapable: false,
    judgeCapable: false,
    handler: { terminal: false, chat: false },
    approvalPolicies: { terminal: ["default", "bypass"], chat: ["default"] },
    approvalPolicyRisk: "bypasses-approvals",
    leadCapable: false,
    leadUnavailable: "no_read_only",
  });
  expect(byKey["cursor-agent"]).toEqual({
    tool: "cursor-agent",
    label: "Cursor",
    installUrl: AGENTS["cursor-agent"].installUrl,
    chatCapable: false,
    judgeCapable: false,
    handler: { terminal: false, chat: false },
    approvalPolicies: { terminal: ["default", "bypass"], chat: ["default"] },
    approvalPolicyRisk: "bypasses-approvals",
    leadCapable: false,
    leadUnavailable: "no_read_only",
  });
  expect(byKey["kimi"]).toEqual({
    tool: "kimi",
    label: "Kimi",
    chatCapable: false,
    judgeCapable: false,
    handler: { terminal: false, chat: false },
    approvalPolicies: { terminal: ["default", "bypass"], chat: ["default"] },
    approvalPolicyRisk: "bypasses-approvals",
    leadCapable: false,
    leadUnavailable: "no_read_only",
  });
});

test("every descriptor reports judgeCapable false and handler false/false", () => {
  // Apps that predate the Handler's removal still parse both fields, so the
  // stub must say "no" for every agent rather than vanish.
  for (const d of buildAgentCatalog(undefined, { leadOn: false })) {
    expect([d.tool, d.judgeCapable, d.handler]).toEqual([d.tool, false, { terminal: false, chat: false }]);
  }
});

test("agent:tools carries the descriptor array through the schema", () => {
  const msg = createMessage("agent:tools", { tools: [], agents: buildAgentCatalog() });
  const parsed = parseMessage(JSON.stringify(msg)) as any;
  expect(parsed).not.toBeNull();
  // The schema is what parseMessage keeps: an unlisted field is stripped here
  // and the app's picker silently loses the capability it gates on.
  expect(parsed.agents).toEqual(buildAgentCatalog());
});

test("agent:tools accepts a frame with no agents array (older bridge)", () => {
  const r = AbMessageSchema.safeParse({
    type: "agent:tools",
    id: crypto.randomUUID(),
    timestamp: 1,
    tools: [{ tool: "claude-code", path: "/usr/bin/claude" }],
  });
  expect(r.success).toBe(true);
  expect((r as any).data.agents).toBeUndefined();
});

test("agent:tools rejects a partial descriptor", () => {
  // Every field is required WITHIN a descriptor — a bridge that sends the array
  // has answered all of it, so a half-filled row is a bug, not back-compat.
  const r = AbMessageSchema.safeParse({
    type: "agent:tools",
    id: crypto.randomUUID(),
    timestamp: 1,
    tools: [],
    agents: [{ tool: "claude-code", label: "Claude Code", chatCapable: true }],
  });
  expect(r.success).toBe(false);
});

test("agent:tools is in the discriminated union", () => {
  const r = AbMessageSchema.safeParse({
    type: "agent:tools",
    id: crypto.randomUUID(),
    timestamp: 1,
    tools: [],
  });
  expect(r.success).toBe(true);
});


test("leadCapable is true for claude-code and codex with the flag on, false with not_yet for github-copilot", () => {
  const byKey = Object.fromEntries(buildAgentCatalog(undefined, { leadOn: true }).map((d) => [d.tool, d]));
  expect(byKey["claude-code"]).toMatchObject({ leadCapable: true, leadHandOver: true });
  expect(byKey["claude-code"].leadUnavailable).toBeUndefined();
  expect(byKey["codex"].leadCapable).toBe(true);
  expect(byKey["github-copilot"]).toMatchObject({ leadCapable: false, leadUnavailable: "not_yet" });
  expect(byKey["github-copilot"].leadHandOver).toBeUndefined();
  expect(byKey["kimi"]).toMatchObject({ leadCapable: false, leadUnavailable: "no_read_only" });
});
