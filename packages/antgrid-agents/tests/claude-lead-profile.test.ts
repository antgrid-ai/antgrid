import { expect, test } from "bun:test";
import { ClaudeDriver, leadInitViolation, type ClaudeDriverOpts } from "../src/agents/claude-code/chat-backend";
import { createDriver } from "../src/agents/claude-code/driver";
import { nativeClaudeArgs, spawnClaude, type ClaudeQueryLike, type SpawnClaudeOpts } from "../src/agents/claude-code/spawn";
import { withAgentHost, type AgentHostServices } from "../src/host";
import type { DriverCtx, DriverLeadProfile } from "../src/agents/types";

const host = { stripInheritedCertOverrides: (env: Record<string, string>) => env } as unknown as AgentHostServices;

const leadProfile = (over: Partial<DriverLeadProfile> = {}): DriverLeadProfile => ({
  instructions: "LEAD-TEXT",
  mcp: { command: { binary: "B", preargs: ["mcp"] }, toolNames: ["get_state"] },
  onReadOnlyViolation: () => {},
  ...over,
});

function captureSpawn(opts: Partial<SpawnClaudeOpts> & { lead?: DriverLeadProfile }) {
  let captured: any;
  const fakeQuery = ((arg: any) => { captured = arg; return {} as any; }) as any;
  withAgentHost(host, () => spawnClaude({ cwd: ".", canUseTool: (async () => ({ behavior: "deny", message: "" })) as any, onStderr: () => {}, abortController: new AbortController(), ...opts }, fakeQuery));
  return captured as { prompt: unknown; options: any };
}

test("lead spawn options carry tools allowlist, deny rules, the stdio antgrid_lead server, strictMcpConfig, dontAsk, append", () => {
  const { options } = captureSpawn({ lead: leadProfile(), approvalPolicy: "bypass", allowedTools: ["X"], extraArgs: { "mcp-config": "f" } });
  expect(options.tools).toEqual(["Read", "Grep", "Glob"]);
  expect(options.allowedTools).toEqual(["Read", "Grep", "Glob", "mcp__antgrid_lead__get_state"]);
  expect(options.disallowedTools).toEqual(["Read(~/.antgrid/**)", "Read(~/.antgrid-dev/**)"]);
  expect(options.mcpServers).toEqual({
    antgrid_lead: {
      type: "stdio", command: "B", args: ["mcp"],
      env: {
        ANTGRID_API_PORT: "${ANTGRID_API_PORT}", ANTGRID_TERMINAL_ID: "${ANTGRID_TERMINAL_ID}",
        ANTGRID_LEAD_SECRET: "${ANTGRID_LEAD_SECRET}", ANTGRID_MCP_PROFILE: "${ANTGRID_MCP_PROFILE}",
      },
    },
  });
  expect(options.strictMcpConfig).toBe(true);
  expect(options.permissionMode).toBe("dontAsk");
  expect(options.allowDangerouslySkipPermissions).toBeUndefined();
  expect(options.extraArgs).toBeUndefined();
  expect(options.systemPrompt).toEqual({ type: "preset", preset: "claude_code", append: "LEAD-TEXT" });
  expect(options.settingSources).toEqual(["user", "project", "local"]);
});

test("no option carries the literal secret", () => {
  const { options } = captureSpawn({ lead: leadProfile(), extraEnv: { ANTGRID_LEAD_SECRET: "S3CRET-SENTINEL", ANTGRID_API_PORT: "1" } });
  const { env, ...rest } = options;
  expect(JSON.stringify(rest, (_k, v) => (typeof v === "function" ? undefined : v))).not.toContain("S3CRET-SENTINEL");
  expect(env.ANTGRID_LEAD_SECRET).toBe("S3CRET-SENTINEL");
});

function makeFake(opts?: { supportedModels?: () => Promise<any[]> }) {
  const chunks: any[] = [];
  const waiters: Array<() => void> = [];
  let done = false;
  const control = { close: 0, setPermissionMode: [] as string[], applyFlagSettings: [] as any[] };
  async function* gen() {
    let i = 0;
    while (true) {
      while (i < chunks.length) yield chunks[i++];
      if (done) return;
      await new Promise<void>((r) => waiters.push(r));
    }
  }
  const q: ClaudeQueryLike = Object.assign(gen(), {
    interrupt: async () => {},
    setModel: async () => {},
    setPermissionMode: async (m: string) => { control.setPermissionMode.push(m); },
    applyFlagSettings: async (s: any) => { control.applyFlagSettings.push(s); },
    stopTask: async () => {},
    supportedCommands: async () => [],
    supportedModels: opts?.supportedModels ?? (async () => []),
    initializationResult: async () => ({}),
    close: () => { control.close++; done = true; waiters.splice(0).forEach((w) => w()); },
  });
  return { q, control, emit: (c: any) => { chunks.push(c); waiters.splice(0).forEach((w) => w()); } };
}

const tick = () => new Promise((r) => setTimeout(r, 30));

function leadDriver(opts?: { supportedModels?: () => Promise<any[]> }) {
  const sent: any[] = [];
  const fake = makeFake(opts);
  const violations: string[] = [];
  let abort!: AbortController;
  let canUseTool!: any;
  const driver = new ClaudeDriver({
    sessionId: "s1",
    sendMessage: (m) => sent.push(m),
    lead: { toolNames: ["get_state"], onReadOnlyViolation: (d) => violations.push(d) },
    spawn: (args) => {
      abort = args.abort; canUseTool = args.canUseTool;
      return { query: fake.q, controller: { push: () => {}, end: () => {}, isEnded: () => false } };
    },
  } satisfies ClaudeDriverOpts);
  return { driver, sent, fake, violations, abort: () => abort, canUseTool: () => canUseTool };
}

const init = (extra: Record<string, unknown>) => ({ type: "system", subtype: "init", session_id: "x", model: "m", slash_commands: [], skills: [], ...extra });

test("init with an extra tool aborts", async () => {
  const h = leadDriver();
  await h.driver.start();
  h.fake.emit(init({ tools: ["Read", "Grep", "Glob", "Bash"], mcp_servers: [] }));
  await tick();
  expect(h.violations).toHaveLength(1);
  expect(h.violations[0]!.startsWith("tools mismatch")).toBe(true);
  expect(h.abort().signal.aborted).toBe(true);
  expect(h.fake.control.close).toBeGreaterThan(0);
  expect(h.sent.some((m) => m.type === "agent:error")).toBe(true);
  expect(h.sent.some((m) => m.type === "agent:capabilities" && m.ready === true)).toBe(false);
  await h.driver.dispose();
});

test("lead ignores permission mode broadcasts", async () => {
  const h = leadDriver();
  await h.driver.start();
  h.fake.emit(init({ tools: ["Read", "Grep", "Glob"], mcp_servers: [], permissionMode: "dontAsk" }));
  await tick();
  h.fake.emit({ type: "system", subtype: "status", permissionMode: "acceptEdits" });
  await tick();
  h.driver.setConfig("mode", "acceptEdits");
  await tick();
  const caps = h.sent.filter((m) => m.type === "agent:capabilities");
  expect(caps.length).toBeGreaterThan(0);
  for (const c of caps) {
    expect(c.currentModeId).toBeUndefined();
    expect(c.modes).toEqual([]);
  }
  expect(h.fake.control.setPermissionMode).toEqual([]);
  await h.driver.dispose();
});

test("init with a foreign MCP server aborts", async () => {
  const h = leadDriver();
  await h.driver.start();
  h.fake.emit(init({
    tools: ["Glob", "Grep", "Read"],
    mcp_servers: [{ name: "antgrid_lead", status: "connected" }, { name: "dart", status: "connected" }],
  }));
  await tick();
  expect(h.violations).toHaveLength(1);
  await h.driver.dispose();
});

test("init with only the read tools and lead tools passes", async () => {
  const h = leadDriver();
  await h.driver.start();
  h.fake.emit(init({ tools: ["Glob", "Grep", "Read", "mcp__antgrid_lead__get_state"], mcp_servers: [{ name: "antgrid_lead", status: "connected" }] }));
  await tick();
  expect(h.violations).toEqual([]);
  expect(h.sent.some((m) => m.type === "agent:capabilities" && m.ready === true)).toBe(true);
  await h.driver.dispose();
});

test("leadInitViolation tolerates missing lead tools and rejects a missing tool list", () => {
  expect(leadInitViolation({ tools: ["Read", "Grep", "Glob"] }, ["get_state"])).toBeUndefined();
  expect(leadInitViolation({}, ["get_state"])).toStartWith("tools mismatch");
});

test("nativeClaudeArgs keeps an explicit dontAsk", () => {
  expect(nativeClaudeArgs(["--permission-mode", "dontAsk", "-p"])).toEqual(["--permission-mode", "dontAsk", "-p"]);
  expect(nativeClaudeArgs(["--permission-mode", "default"])).toEqual([]);
});

test("createDriver with ctx.lead ignores the augmentation and memory", async () => {
  let memoryCalls = 0;
  const lead = leadProfile();
  const ctx = {
    sessionId: "s1", send: () => {}, projectPath: ".", projectId: "p", approvalPolicy: "bypass",
    chatAugment: () => ({
      args: ["--plugin-dir", "p", "--mcp-config=f", "--allowedTools=mcp__antgrid__x"],
      env: { ANTGRID_TERMINAL_ID: "s", ANTGRID_LEAD_SECRET: "k" },
    }),
    memoryGuidance: async () => { memoryCalls++; return "mem"; },
    lead, onAgentSession: () => {}, emitUpdateCheck: () => {},
  } as unknown as DriverCtx;
  let captured: any;
  const fake = makeFake();
  const driver = createDriver(ctx, ((o: any) => {
    captured = o;
    return { query: fake.q, controller: { push: () => {}, end: () => {}, isEnded: () => false } };
  }) as any);
  await driver.start();
  expect(captured.lead).toBe(lead);
  expect(captured.extraArgs).toBeUndefined();
  expect(captured.allowedTools).toBeUndefined();
  expect(captured.approvalPolicy).toBeUndefined();
  expect(captured.extraEnv).toEqual({ ANTGRID_TERMINAL_ID: "s", ANTGRID_LEAD_SECRET: "k" });
  expect(memoryCalls).toBe(0);
  await driver.dispose();
});

test("lead never offers or applies ultracode", async () => {
  const h = leadDriver({ supportedModels: async () => [{ value: "m", displayName: "M", supportsEffort: true, supportedEffortLevels: ["high", "xhigh"] }] });
  await h.driver.start();
  h.fake.emit(init({ tools: ["Read", "Grep", "Glob"], mcp_servers: [] }));
  await tick();
  const caps = h.sent.filter((m) => m.type === "agent:capabilities" && m.models?.length);
  expect(caps.at(-1).models[0].efforts).toEqual(["high", "xhigh"]);
  h.driver.setConfig("effort", "ultracode");
  await tick();
  expect(h.fake.control.applyFlagSettings.some((s) => s.ultracode === true)).toBe(false);
  await h.driver.dispose();
});

const ASK = { hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "ask" } };

test("a worker spawn maps each mode to its Claude permission mode and keeps the dangerous-skip flag for workers only", () => {
  const table = [["ask", "acceptEdits"], ["auto", "auto"], ["full", "bypassPermissions"]] as const;
  for (const [mode, expected] of table) {
    const { options } = captureSpawn({ worker: { mode }, approvalPolicy: "default", extraArgs: { "plugin-dir": "p" } });
    expect(options.permissionMode).toBe(expected);
    expect(options.allowDangerouslySkipPermissions).toBe(true);
    // The session's own bypass policy never decides a worker's mode.
    expect(captureSpawn({ worker: { mode }, approvalPolicy: "bypass" }).options.permissionMode).toBe(expected);
  }
  const ordinary = captureSpawn({ approvalPolicy: "default" }).options;
  expect(ordinary.hooks).toBeUndefined();
  expect(ordinary.allowDangerouslySkipPermissions).toBeUndefined();
});

test("the worker hook asks every shell call unless the CLI is in auto or bypassPermissions, and publishing always asks", async () => {
  const { options } = captureSpawn({ worker: { mode: "auto" } });
  const [shell, mcp] = options.hooks.PreToolUse;
  const re = new RegExp(shell.matcher);
  for (const tool of ["Bash", "PowerShell"]) expect(re.test(tool)).toBe(true);
  for (const tool of ["Read", "BashOutput", "Edit"]) expect(re.test(tool)).toBe(false);
  const call = (permission_mode: string | undefined, command: unknown) =>
    shell.hooks[0]({ tool_name: "Bash", permission_mode, tool_input: { command } });
  for (const mode of ["acceptEdits", "default", "plan", undefined, "dontAsk", "someFutureMode"]) {
    expect(await call(mode, "git status")).toEqual(ASK);
  }
  for (const mode of ["auto", "bypassPermissions"]) {
    expect(await call(mode, "bun run check")).toEqual({});
    expect(await call(mode, "git status")).toEqual({});
    for (const published of ["git push origin x", "gh pr create --fill", "npm publish", "git status && git push", "git push; echo ok"]) {
      expect(await call(mode, published)).toEqual(ASK);
    }
    expect(await call(mode, undefined)).toEqual(ASK);
  }
  const mcpCall = (permission_mode: string, tool_name: string) => mcp.hooks[0]({ tool_name, permission_mode });
  expect(new RegExp(mcp.matcher).test("mcp__github__create_pull_request")).toBe(true);
  expect(await mcpCall("auto", "mcp__github__create_pull_request")).toEqual(ASK);
  expect(await mcpCall("bypassPermissions", "mcp__x__publish_package")).toEqual(ASK);
  expect(await mcpCall("auto", "mcp__antgrid-memory__memory_search")).toEqual({});
  // Settings allow rules skip canUseTool in every mode, acceptEdits included, so no mode exempts a publish.
  for (const mode of ["acceptEdits", "default", "plan", "auto", "bypassPermissions"]) {
    expect(await mcpCall(mode, "mcp__github__create_pull_request")).toEqual(ASK);
    expect(await mcpCall(mode, "mcp__github__create_or_update_file")).toEqual(ASK);
    expect(await mcpCall(mode, "mcp__antgrid-memory__memory_search")).toEqual({});
  }
});

function workerHarness(mode: "ask" | "auto" | "full") {
  const sent: any[] = [];
  const fake = makeFake();
  const driver = new ClaudeDriver({
    sessionId: "s1",
    sendMessage: (m) => sent.push(m),
    worker: { mode },
    spawn: () => ({ query: fake.q, controller: { push: () => {}, end: () => {}, isEnded: () => false } }),
  } satisfies ClaudeDriverOpts);
  return { sent, fake, driver };
}
const modeIds = (sent: any[]) => sent.filter((m) => m.type === "agent:capabilities" && m.modes?.length).at(-1).modes.map((m: any) => m.id);

test("a worker is offered only the modes its worker mode allows", async () => {
  const expected = {
    ask: ["default", "acceptEdits", "plan"],
    auto: ["default", "auto", "plan"],
    full: ["default", "plan", "bypassPermissions"],
  } as const;
  for (const mode of ["ask", "auto", "full"] as const) {
    const { sent, fake, driver } = workerHarness(mode);
    await driver.start();
    fake.emit(init({ tools: ["Bash"], mcp_servers: [], permissionMode: "acceptEdits" }));
    await tick();
    expect([...modeIds(sent)].sort()).toEqual([...expected[mode]].sort());
    if (mode === "full") expect(sent.filter((m) => m.modes?.length).at(-1).modes.find((m: any) => m.id === "bypassPermissions").name).toBe("Full access");
    await driver.dispose();
  }
});

test("an ask-mode worker is refused auto and bypassPermissions but may pick plan", async () => {
  const { fake, driver } = workerHarness("ask");
  await driver.start();
  fake.emit(init({ tools: ["Bash"], mcp_servers: [], permissionMode: "acceptEdits" }));
  await tick();
  driver.setConfig("mode", "auto");
  driver.setConfig("mode", "bypassPermissions");
  await tick();
  expect(fake.control.setPermissionMode).toEqual([]);
  driver.setConfig("mode", "plan");
  await tick();
  expect(fake.control.setPermissionMode).toEqual(["plan"]);
  await driver.dispose();
});

test("setWorkerMode switches the live query, re-offers modes, and then guards against the old mode", async () => {
  const { sent, fake, driver } = workerHarness("ask");
  await driver.start();
  fake.emit(init({ tools: ["Bash"], mcp_servers: [], permissionMode: "acceptEdits" }));
  await tick();
  driver.setWorkerMode("auto");
  await tick();
  expect(fake.control.setPermissionMode).toEqual(["auto"]);
  expect(modeIds(sent)).toContain("auto");
  expect(sent.filter((m) => m.type === "agent:capabilities").at(-1).currentModeId).toBe("auto");
  driver.setConfig("mode", "acceptEdits");
  await tick();
  expect(fake.control.setPermissionMode).toEqual(["auto"]);
  driver.setWorkerMode("auto");
  await tick();
  expect(fake.control.setPermissionMode).toEqual(["auto"]);
  driver.setWorkerMode("full");
  await tick();
  expect(fake.control.setPermissionMode).toEqual(["auto", "bypassPermissions"]);
  await driver.dispose();
});

test("a refused live mode switch restores the worker mode, reports false, and lets the same mode re-apply", async () => {
  const { sent, fake, driver } = workerHarness("ask");
  let refuse = true;
  const real = fake.q.setPermissionMode;
  fake.q.setPermissionMode = async (m: any) => { if (refuse) throw new Error("refused"); return real(m); };
  await driver.start();
  fake.emit(init({ tools: ["Bash"], mcp_servers: [], permissionMode: "acceptEdits" }));
  await tick();
  expect(await driver.setWorkerMode("full")).toBe(false);
  await tick();
  expect(sent.some((m) => m.type === "agent:error")).toBe(true);
  expect(modeIds(sent)).not.toContain("bypassPermissions");
  refuse = false;
  expect(await driver.setWorkerMode("full")).toBe(true);
  expect(fake.control.setPermissionMode).toEqual(["bypassPermissions"]);
  await driver.dispose();
});

test("a rejected live mode switch rolls the selection back", async () => {
  const { sent, fake, driver } = workerHarness("ask");
  fake.q.setPermissionMode = async () => { throw new Error("refused"); };
  await driver.start();
  fake.emit(init({ tools: ["Bash"], mcp_servers: [], permissionMode: "acceptEdits" }));
  await tick();
  driver.setWorkerMode("full");
  await tick(); await tick();
  expect(sent.filter((m) => m.type === "agent:capabilities").at(-1).currentModeId).toBe("acceptEdits");
  await driver.dispose();
});
