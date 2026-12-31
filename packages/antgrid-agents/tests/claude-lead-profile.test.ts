import { expect, test } from "bun:test";
import { ClaudeDriver, leadInitViolation, type ClaudeDriverOpts } from "../src/agents/claude-code/chat-backend";
import { createDriver } from "../src/agents/claude-code/driver";
import { leadOptions, nativeClaudeArgs, spawnClaude, type ClaudeQueryLike, type SpawnClaudeOpts } from "../src/agents/claude-code/spawn";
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

test("lead spawn options carry the tool list, allow and deny rules, its stdio server, auto mode and the append", () => {
  const { options } = captureSpawn({ lead: leadProfile(), approvalPolicy: "bypass", allowedTools: ["X"], extraArgs: { "mcp-config": "f" } });
  // ToolSearch pinned: without it Claude loads every MCP tool eagerly, and a user's large connectors
  // (measured live: 288 tools, ~325k tokens) left the Lead thrashing autocompact on its first turn.
  expect(leadOptions(leadProfile(), "linux").tools).toEqual(["Read", "Grep", "Glob", "Bash", "WebSearch", "WebFetch", "ToolSearch"]);
  expect(leadOptions(leadProfile(), "win32").tools).toEqual(["Read", "Grep", "Glob", "Bash", "PowerShell", "WebSearch", "WebFetch", "ToolSearch"]);
  expect(options.allowedTools).toEqual(["Read", "Grep", "Glob", "WebSearch", "ToolSearch", "mcp__antgrid_lead__get_state"]);
  expect(options.disallowedTools).toEqual([
    "Read(~/.antgrid/**)", "Read(~/.antgrid-dev/**)", "mcp__antgrid", "mcp__claude-in-chrome",
    "Edit", "Write", "MultiEdit", "NotebookEdit", "Agent", "Task",
  ]);
  expect(options.mcpServers).toEqual({
    antgrid_lead: {
      type: "stdio", command: "B", args: ["mcp"], alwaysLoad: true,
      env: {
        ANTGRID_API_PORT: "${ANTGRID_API_PORT}", ANTGRID_TERMINAL_ID: "${ANTGRID_TERMINAL_ID}",
        ANTGRID_LEAD_SECRET: "${ANTGRID_LEAD_SECRET}", ANTGRID_MCP_PROFILE: "${ANTGRID_MCP_PROFILE}",
      },
    },
  });
  expect(options.strictMcpConfig).toBeUndefined();
  expect(options.permissionMode).toBe("auto");
  expect(options.allowDangerouslySkipPermissions).toBeUndefined();
  expect(options.extraArgs).toBeUndefined();
  expect(options.systemPrompt).toEqual({ type: "preset", preset: "claude_code", append: "LEAD-TEXT" });
  expect(options.settingSources).toEqual(["user", "project", "local"]);
});

test("the bus deny rule is the exact server name, so it cannot match the lead or Memory servers", () => {
  // Measured against the installed CLI: with `--disallowedTools mcp__antgrid`, init listed the tools of
  // antgrid_lead and antgrid-memory and none of antgrid. The rule matches the whole server segment.
  const rules = leadOptions(leadProfile(), "linux").disallowedTools.filter((r) => r.startsWith("mcp__"));
  expect(rules).toEqual(["mcp__antgrid", "mcp__claude-in-chrome"]);
  for (const rule of rules) {
    expect(rule).not.toMatch(/[*_]$/);
    expect(rule.includes("mcp__antgrid_lead")).toBe(false);
    expect(rule.includes("mcp__antgrid-memory")).toBe(false);
  }
});

test("Memory is added to the lead only when the profile carries it, preapproved like any session", () => {
  const without = captureSpawn({ lead: leadProfile() }).options;
  expect(Object.keys(without.mcpServers)).toEqual(["antgrid_lead"]);
  const { options } = captureSpawn({ lead: leadProfile({ memory: { command: { binary: "M", preargs: ["memory-mcp"] } } }) });
  expect(options.mcpServers["antgrid-memory"]).toEqual({
    type: "stdio", command: "M", args: ["memory-mcp"],
    env: { ANTGRID_API_PORT: "${ANTGRID_API_PORT}", ANTGRID_TERMINAL_ID: "${ANTGRID_TERMINAL_ID}", ANTGRID_RUN_ID: "${ANTGRID_RUN_ID}" },
  });
  expect(options.mcpServers.antgrid).toBeUndefined();
  expect(options.allowedTools).toEqual(expect.arrayContaining([
    "mcp__antgrid-memory__memory_search", "mcp__antgrid-memory__memory_get", "mcp__antgrid-memory__memory_save",
  ]));
  expect(options.allowedTools).not.toContain("mcp__antgrid-memory__memory_forget");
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
    lead: { onReadOnlyViolation: (d) => violations.push(d) },
    spawn: (args) => {
      abort = args.abort; canUseTool = args.canUseTool;
      return { query: fake.q, controller: { push: () => {}, end: () => {}, isEnded: () => false } };
    },
  } satisfies ClaudeDriverOpts);
  return { driver, sent, fake, violations, abort: () => abort, canUseTool: () => canUseTool };
}

const LEAD_SERVER = [{ name: "antgrid_lead", status: "connected" }];
const init = (extra: Record<string, unknown>) => ({ type: "system", subtype: "init", session_id: "x", model: "m", slash_commands: [], skills: [], ...extra });

test("init with a file-changing tool aborts", async () => {
  const h = leadDriver();
  await h.driver.start();
  h.fake.emit(init({ tools: ["Read", "Grep", "Glob", "Bash", "Edit"], mcp_servers: LEAD_SERVER, permissionMode: "auto" }));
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
  h.fake.emit(init({ tools: ["Read", "Grep", "Glob"], mcp_servers: LEAD_SERVER, permissionMode: "auto" }));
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

test("init accepts the user's own servers and tools", async () => {
  const h = leadDriver();
  await h.driver.start();
  h.fake.emit(init({
    tools: ["Glob", "Grep", "Read", "Bash", "WebFetch", "mcp__antgrid_lead__get_state", "mcp__dart__analyze_files", "mcp__antgrid-memory__memory_search"],
    mcp_servers: [...LEAD_SERVER, { name: "dart", status: "connected" }, { name: "antgrid", status: "connected" }],
    permissionMode: "auto",
  }));
  await tick();
  expect(h.violations).toEqual([]);
  expect(h.sent.some((m) => m.type === "agent:capabilities" && m.ready === true)).toBe(true);
  await h.driver.dispose();
});

test("init in default mode, Claude's fallback when auto is unavailable, passes", async () => {
  const h = leadDriver();
  await h.driver.start();
  h.fake.emit(init({ tools: ["Read"], mcp_servers: LEAD_SERVER, permissionMode: "default" }));
  await tick();
  expect(h.violations).toEqual([]);
  await h.driver.dispose();
});

test("leadInitViolation refuses every forbidden tool, bus and browser tools, a missing server and a looser mode", () => {
  const ok = { tools: ["Read", "Bash"], mcp_servers: LEAD_SERVER, permissionMode: "auto" };
  expect(leadInitViolation(ok)).toBeUndefined();
  expect(leadInitViolation({ ...ok, permissionMode: "default" })).toBeUndefined();
  for (const tool of ["Edit", "Write", "MultiEdit", "NotebookEdit", "Agent", "Task", "mcp__antgrid__antgrid_notify", "mcp__claude-in-chrome__navigate"]) {
    expect(leadInitViolation({ ...ok, tools: ["Read", tool] })).toStartWith("tools mismatch");
  }
  // Missing Lead tools are tolerated: a stdio server may still be connecting.
  expect(leadInitViolation({ ...ok, tools: ["Read"] })).toBeUndefined();
  expect(leadInitViolation({ ...ok, mcp_servers: [] })).toStartWith("tools mismatch");
  expect(leadInitViolation({ ...ok, mcp_servers: undefined })).toStartWith("tools mismatch");
  for (const mode of ["acceptEdits", "bypassPermissions", "dontAsk", "plan", undefined]) {
    expect(leadInitViolation({ ...ok, permissionMode: mode })).toStartWith("tools mismatch");
  }
  expect(leadInitViolation({ mcp_servers: LEAD_SERVER, permissionMode: "auto" })).toStartWith("tools mismatch");
});

test("a lead in a looser mode than auto or default aborts", async () => {
  const h = leadDriver();
  await h.driver.start();
  h.fake.emit(init({ tools: ["Read"], mcp_servers: LEAD_SERVER, permissionMode: "bypassPermissions" }));
  await tick();
  expect(h.violations).toHaveLength(1);
  expect(h.abort().signal.aborted).toBe(true);
  await h.driver.dispose();
});

test("a lead tool call off the allow list becomes a once-or-reject card and never offers always", async () => {
  const h = leadDriver();
  await h.driver.start();
  h.fake.emit(init({ tools: ["Read", "Bash"], mcp_servers: LEAD_SERVER, permissionMode: "auto" }));
  await tick();
  const pending = h.canUseTool()("Bash", { command: "git log -1" }, { toolUseID: "t1", suggestions: [{ type: "addRules" }], signal: new AbortController().signal });
  const req = h.sent.find((m) => m.type === "agent:permission-request");
  expect(req.options.map((o: any) => o.kind)).toEqual(["allow_once", "reject"]);
  h.driver.resolvePermission(req.permissionId, "once");
  expect(await pending).toEqual({ behavior: "allow", updatedInput: { command: "git log -1" } });
  const second = h.canUseTool()("WebFetch", { url: "https://x" }, { toolUseID: "t2", suggestions: [{ type: "addRules" }], signal: new AbortController().signal });
  const req2 = h.sent.filter((m) => m.type === "agent:permission-request")[1];
  h.driver.resolvePermission(req2.permissionId, "reject");
  expect(await second).toMatchObject({ behavior: "deny" });
  await h.driver.dispose();
});

test("a deny carries the user's reason to Claude, and a reason given with an allow is dropped", async () => {
  const h = leadDriver();
  await h.driver.start();
  h.fake.emit(init({ tools: ["Read", "Bash"], mcp_servers: LEAD_SERVER, permissionMode: "auto" }));
  await tick();
  const cards = () => h.sent.filter((m) => m.type === "agent:permission-request");
  const denied = h.canUseTool()("Bash", { command: "rm -r out" }, { toolUseID: "t1", signal: new AbortController().signal });
  h.driver.resolvePermission(cards()[0].permissionId, "reject", "  use git clean -n first  ");
  expect(await denied).toEqual({ behavior: "deny", message: "The user denied this and said: use git clean -n first" });
  const plain = h.canUseTool()("Bash", { command: "ls" }, { toolUseID: "t2", signal: new AbortController().signal });
  h.driver.resolvePermission(cards()[1].permissionId, "reject");
  expect(await plain).toEqual({ behavior: "deny", message: "denied by user" });
  const allowed = h.canUseTool()("Bash", { command: "ls" }, { toolUseID: "t3", signal: new AbortController().signal });
  h.driver.resolvePermission(cards()[2].permissionId, "once", "ignored");
  expect(await allowed).toEqual({ behavior: "allow", updatedInput: { command: "ls" } });
  await h.driver.dispose();
});

test("a lead call to a file-changing, bus or browser tool is denied without a card", async () => {
  const h = leadDriver();
  await h.driver.start();
  for (const tool of ["Edit", "Write", "Agent", "mcp__antgrid__antgrid_notify", "mcp__claude-in-chrome__navigate"]) {
    expect(await h.canUseTool()(tool, {}, { toolUseID: "t", signal: new AbortController().signal })).toMatchObject({ behavior: "deny" });
  }
  expect(await h.canUseTool()("AskUserQuestion", { questions: [] }, { toolUseID: "t", signal: new AbortController().signal })).toMatchObject({ behavior: "deny" });
  expect(h.sent.some((m) => m.type === "agent:permission-request" || m.type === "agent:question")).toBe(false);
  await h.driver.dispose();
});

test("a lead confirm elicitation is a once-or-reject card; a form or link is declined", async () => {
  let onElicitation!: any;
  const sent: any[] = [];
  const fake = makeFake();
  const driver = new ClaudeDriver({
    sessionId: "s1", sendMessage: (m) => sent.push(m),
    lead: { onReadOnlyViolation: () => {} },
    spawn: (args) => { onElicitation = args.onElicitation; return { query: fake.q, controller: { push: () => {}, end: () => {}, isEnded: () => false } }; },
  } satisfies ClaudeDriverOpts);
  await driver.start();
  const signal = new AbortController().signal;
  const form = await onElicitation({ serverName: "dart", message: "name?", mode: "form", requestedSchema: { type: "object", properties: { n: { type: "string" } } } }, { signal });
  expect(form).toEqual({ action: "decline" });
  const url = await onElicitation({ serverName: "dart", message: "sign in", mode: "url", url: "https://x" }, { signal });
  expect(url).toEqual({ action: "decline" });
  const pending = onElicitation({ serverName: "dart", message: "Allow?", mode: "form", requestedSchema: { type: "object", properties: {} }, _meta: { persist: ["session", "always"] } }, { signal });
  await tick();
  const req = sent.find((m) => m.type === "agent:permission-request");
  expect(req.options.map((o: any) => o.kind)).toEqual(["allow_once", "reject"]);
  driver.resolvePermission(req.permissionId, "ok");
  expect(await pending).toMatchObject({ action: "accept" });
  await driver.dispose();
});

test("nativeClaudeArgs keeps an explicit auto", () => {
  expect(nativeClaudeArgs(["--permission-mode", "auto", "-p"])).toEqual(["--permission-mode", "auto", "-p"]);
  expect(nativeClaudeArgs(["--permission-mode", "default"])).toEqual([]);
});

test("only the lead, fresh or resumed, leaves instruction files out", () => {
  const excluded = { claudeMdExcludes: ["**/CLAUDE.md", "**/CLAUDE.local.md", "**/AGENTS.md", "**/.claude/rules/**"] };
  expect(captureSpawn({ lead: leadProfile() }).options.settings).toEqual(excluded);
  expect(captureSpawn({ lead: leadProfile(), resume: "r1" }).options.settings).toEqual(excluded);
  for (const other of [{}, { resume: "r1" }, { worker: { mode: "default" as const } }]) {
    expect(captureSpawn(other).options.settings).toBeUndefined();
  }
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
  h.fake.emit(init({ tools: ["Read", "Grep", "Glob"], mcp_servers: LEAD_SERVER, permissionMode: "auto" }));
  await tick();
  const caps = h.sent.filter((m) => m.type === "agent:capabilities" && m.models?.length);
  expect(caps.at(-1).models[0].efforts).toEqual(["high", "xhigh"]);
  h.driver.setConfig("effort", "ultracode");
  await tick();
  expect(h.fake.control.applyFlagSettings.some((s) => s.ultracode === true)).toBe(false);
  await h.driver.dispose();
});

test("a worker spawn maps each mode to its Claude permission mode and keeps the dangerous-skip flag for workers only", () => {
  const table = [["default", "default"], ["auto", "auto"], ["full", "bypassPermissions"]] as const;
  for (const [mode, expected] of table) {
    const { options } = captureSpawn({ worker: { mode }, approvalPolicy: "default", extraArgs: { "plugin-dir": "p" } });
    expect(options.permissionMode).toBe(expected);
    expect(options.allowDangerouslySkipPermissions).toBe(true);
    // The session's own bypass policy never decides a worker's mode.
    expect(captureSpawn({ worker: { mode }, approvalPolicy: "bypass" }).options.permissionMode).toBe(expected);
  }
  const ordinary = captureSpawn({ approvalPolicy: "default" }).options;
  expect(ordinary.hooks).toBeUndefined();
  expect(captureSpawn({ worker: { mode: "auto" } }).options.hooks).toBeUndefined();
  expect(ordinary.allowDangerouslySkipPermissions).toBeUndefined();
});

function workerHarness(mode: "default" | "auto" | "full") {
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
    default: ["default", "plan"],
    auto: ["default", "auto", "plan"],
    full: ["default", "plan", "bypassPermissions"],
  } as const;
  for (const mode of ["default", "auto", "full"] as const) {
    const { sent, fake, driver } = workerHarness(mode);
    await driver.start();
    fake.emit(init({ tools: ["Bash"], mcp_servers: [], permissionMode: "acceptEdits" }));
    await tick();
    expect([...modeIds(sent)].sort()).toEqual([...expected[mode]].sort());
    if (mode === "full") expect(sent.filter((m) => m.modes?.length).at(-1).modes.find((m: any) => m.id === "bypassPermissions").name).toBe("Full access");
    await driver.dispose();
  }
});

test("a default-mode worker is refused auto and bypassPermissions but may pick plan", async () => {
  const { fake, driver } = workerHarness("default");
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
  const { sent, fake, driver } = workerHarness("default");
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
  const { sent, fake, driver } = workerHarness("default");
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
  const { sent, fake, driver } = workerHarness("default");
  fake.q.setPermissionMode = async () => { throw new Error("refused"); };
  await driver.start();
  fake.emit(init({ tools: ["Bash"], mcp_servers: [], permissionMode: "acceptEdits" }));
  await tick();
  driver.setWorkerMode("full");
  await tick(); await tick();
  expect(sent.filter((m) => m.type === "agent:capabilities").at(-1).currentModeId).toBe("acceptEdits");
  await driver.dispose();
});
