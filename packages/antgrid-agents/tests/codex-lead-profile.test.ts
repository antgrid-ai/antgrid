import { describe, expect, it } from "bun:test";
import { join } from "node:path";
import { CodexDriver, type CodexEndpoint } from "../src/agents/codex/chat-backend";
import { createDriver, codexWorkerWritableRoots } from "../src/agents/codex/driver";
import { codexLeadMcpArgs } from "../src/agents/codex/mcp";
import type { DriverCtx } from "../src/agents/types";
import { createAgentRunScope } from "../src/run-scope";

type Call = { method: string; params: any };

const LEAD_ECHO = {
  thread: { id: "th" }, sandbox: { type: "readOnly", networkAccess: false }, approvalPolicy: "never",
  model: "gpt", activePermissionProfile: { id: ":read-only" },
};
const COMMON = join("/", "r", ".git");
const WORKER_ECHO = {
  thread: { id: "th" }, model: "gpt", approvalPolicy: "on-request", approvalsReviewer: "user",
  sandbox: { type: "workspaceWrite", networkAccess: false, writableRoots: [join(COMMON, "objects"), "/checkout"] },
};

const LAYERS = [
  { name: { type: "sessionFlags" }, config: { mcp_servers: { antgrid_lead: {} } }, disabledReason: null },
  { name: { type: "user", file: "u", profile: null }, config: { mcp_servers: { dart: {}, "carbon-mcp": {} } }, disabledReason: null },
];

function fakeEndpoint(over: Record<string, (params: any) => unknown> = {}) {
  const calls: Call[] = [];
  const handlers = new Map<string, Array<(p: any) => void>>();
  const echo = LEAD_ECHO;
  const canned: Record<string, (params: any) => unknown> = {
    initialize: () => ({}),
    "config/read": () => ({
      config: { mcp_servers: { antgrid_lead: {}, dart: {}, "carbon-mcp": {} } },
      layers: LAYERS, origins: {},
    }),
    "thread/start": () => echo,
    "thread/resume": () => ({ ...echo, thread: { id: "th-r", turns: [] } }),
    "turn/start": () => ({ turn: { id: "t" } }),
    "model/list": () => ({ data: [] }),
    "skills/list": () => ({ data: [] }),
    "permissionProfile/list": () => ({ data: [] }),
    ...over,
  };
  const endpoint: CodexEndpoint = {
    request: async (method, params) => {
      calls.push({ method, params });
      const h = canned[method];
      if (!h) return {};
      return h(params);
    },
    notify: () => {},
    onNotification: (m, h) => { handlers.set(m, [...(handlers.get(m) ?? []), h]); },
    onRequest: (m, h) => { handlers.set(`req:${m}`, [...(handlers.get(`req:${m}`) ?? []), h as any]); },
    onClose: () => {},
    dispose: () => { disposed.count++; },
  };
  const disposed = { count: 0 };
  const fire = (m: string, p: unknown) => { for (const h of handlers.get(m) ?? []) h(p); };
  return { endpoint, calls, fire, disposed, handlers };
}

function leadDriver(over: Record<string, (params: any) => unknown> = {}, platform: NodeJS.Platform = "win32") {
  const fake = fakeEndpoint(over);
  const violations: string[] = [];
  const sent: any[] = [];
  const driver = new CodexDriver({
    sessionId: "s", endpoint: fake.endpoint, sendMessage: (m) => sent.push(m), cwd: "/p",
    lead: { instructions: "LEAD", onReadOnlyViolation: (d) => violations.push(d) },
    platform,
  });
  return { ...fake, driver, violations, sent };
}

const LEAD_CONFIG = {
  "windows.sandbox": "unelevated",
  "features.apps": false,
  "features.plugins": false,
  "features.shell_tool": false,
  "features.unified_exec": false,
  "features.multi_agent": false,
  "features.browser_use": false,
  "features.in_app_browser": false,
  "features.computer_use": false,
  "features.image_generation": false,
  "web_search": "disabled",
  "mcp_servers.dart.enabled": false,
  "mcp_servers.carbon-mcp.enabled": false,
};

describe("codex lead", () => {
  it("config/read failure refuses start", async () => {
    const t = leadDriver({ "config/read": () => { throw new Error("boom"); } });
    await expect(t.driver.start()).rejects.toThrow();
    expect(t.violations[0]!.startsWith("config unreadable")).toBe(true);
    expect(t.calls.some((c) => c.method === "thread/start")).toBe(false);

    const t2 = leadDriver({ "config/read": () => ({ config: {}, layers: null }) });
    await expect(t2.driver.start()).rejects.toThrow();
    expect(t2.violations[0]!.startsWith("config unreadable")).toBe(true);
    expect(t2.calls.some((c) => c.method === "thread/start")).toBe(false);
  });

  it("the thread config turns the shell and the other features off", async () => {
    const t = leadDriver();
    await t.driver.start();
    const params = t.calls.find((c) => c.method === "thread/start")!.params;
    expect(params.config).toEqual(LEAD_CONFIG);
    expect(params.sandbox).toBe("read-only");
    expect(params.approvalPolicy).toBe("never");
    expect(params.approvalsReviewer).toBe("user");
    expect(params.developerInstructions).toBe("LEAD");
    expect(t.calls.some((c) => c.method === "thread/inject_items")).toBe(false);
  });

  it("a rejected key refuses start", async () => {
    const t = leadDriver({ "thread/start": () => { throw new Error("unknown config key features.shell_tool"); } });
    await expect(t.driver.start()).rejects.toThrow();
    expect(t.violations[0]!.startsWith("sandbox not read-only")).toBe(true);
  });

  it("disables only configured servers", async () => {
    const t = leadDriver({
      "config/read": () => ({ config: { mcp_servers: { antgrid_lead: {} } }, layers: [LAYERS[0]] }),
    });
    await t.driver.start();
    const config = t.calls.find((c) => c.method === "thread/start")!.params.config;
    expect(Object.keys(config).some((k) => k.startsWith("mcp_servers."))).toBe(false);
  });

  it("resume carries the same params", async () => {
    const t = leadDriver();
    await t.driver.start("th-r");
    const params = t.calls.find((c) => c.method === "thread/resume")!.params;
    expect(params).toEqual({
      threadId: "th-r", sandbox: "read-only", approvalPolicy: "never", approvalsReviewer: "user",
      developerInstructions: "LEAD", config: LEAD_CONFIG,
    });
    expect(t.calls.some((c) => c.method === "thread/inject_items")).toBe(false);
  });

  it("antgrid_lead forwards exactly LEAD_MCP_ENV_VARS", async () => {
    let captured: { args: string[]; env: unknown } | undefined;
    let guidanceCalls = 0;
    const fake = fakeEndpoint();
    const ctx: DriverCtx = {
      scope: createAgentRunScope({ runId: "test", isCurrent: () => true, emit: () => {} }),
      sessionId: "s", projectId: "p", projectPath: "/checkout", approvalPolicy: "bypass",
      chatAugment: () => ({ args: ["-c", 'mcp_servers.antgrid.command="x"', "-c", "notify=[]"], env: { K: "v" } }),
      send: () => {}, onAgentSession: () => {}, emitUpdateCheck: () => {},
      memoryGuidance: async () => { guidanceCalls++; return "g"; },
      lead: {
        instructions: "LEAD",
        mcp: { command: { binary: "/bin/antgrid", preargs: ["mcp"] } as any, toolNames: ["lead_status"] },
        onReadOnlyViolation: () => {},
      },
    };
    const driver = createDriver(ctx, (opts) => {
      captured = opts as any;
      return { endpoint: fake.endpoint, failureDiagnosis: Promise.resolve(null), kill: async () => {} };
    });
    await driver.start();
    expect(captured!.args).toEqual(["app-server", ...codexLeadMcpArgs(ctx.lead!.mcp)]);
    const joined = captured!.args.join(" ");
    expect(joined).not.toContain("mcp_servers.antgrid.");
    expect(joined).not.toContain("notify=");
    expect(joined).not.toContain("experimental_use_unified_exec_tool");
    expect(joined).not.toContain("approval_policy=");
    expect(joined).not.toContain("sandbox_mode=");
    expect(captured!.env).toEqual({ K: "v" });
    expect(guidanceCalls).toBe(0);
  });

  it("turn/start omits permissions", async () => {
    const t = leadDriver();
    await t.driver.start();
    await t.driver.prompt("hi");
    const params = t.calls.find((c) => c.method === "turn/start")!.params;
    expect("permissions" in params).toBe(false);
    expect(params.approvalsReviewer).toBe("user");
    expect(t.calls.some((c) => c.method === "permissionProfile/list")).toBe(false);
    expect(t.calls.some((c) => c.method === "skills/list")).toBe(false);
  });

  it("non-readOnly echo aborts", async () => {
    const t = leadDriver({
      "thread/start": () => ({ thread: { id: "th" }, sandbox: { type: "workspaceWrite" } }),
    });
    await expect(t.driver.start()).rejects.toThrow();
    expect(t.violations[0]!.startsWith("sandbox not read-only")).toBe(true);
  });

  it("a user-configured antgrid_lead refuses start", async () => {
    const layers = [LAYERS[0], { ...LAYERS[1], config: { mcp_servers: { antgrid_lead: {}, dart: {} } } }];
    const t = leadDriver({ "config/read": () => ({ config: { mcp_servers: { antgrid_lead: {}, dart: {} } }, layers }) });
    await expect(t.driver.start()).rejects.toThrow();
    expect(t.violations[0]!.startsWith("config conflict")).toBe(true);
    expect(t.calls.some((c) => c.method === "thread/start")).toBe(false);
  });

  it("a dotted server name refuses start", async () => {
    const t = leadDriver({
      "config/read": () => ({ config: { mcp_servers: { antgrid_lead: {}, "a.b": {} } }, layers: LAYERS }),
    });
    await expect(t.driver.start()).rejects.toThrow();
    expect(t.violations[0]!.startsWith("config conflict")).toBe(true);
    expect(t.calls.some((c) => c.method === "thread/start")).toBe(false);
  });

  it("a non-Windows lead omits windows.sandbox", async () => {
    const t = leadDriver({}, "linux");
    await t.driver.start();
    const config = t.calls.find((c) => c.method === "thread/start")!.params.config;
    expect("windows.sandbox" in config).toBe(false);
  });

  it("an ignored shell key refuses start", async () => {
    const t = leadDriver({
      "thread/start": () => {
        t.fire("configWarning", { summary: "unrecognized key features.shell_tool" });
        return LEAD_ECHO;
      },
    });
    await expect(t.driver.start()).rejects.toThrow();
    expect(t.violations[0]).toMatch(/^sandbox not read-only.*shell_tool/);
  });

  it("a warning naming another key does not refuse", async () => {
    const t = leadDriver({
      "thread/start": () => {
        t.fire("configWarning", { summary: "unrecognized key features.other" });
        t.fire("warning", { message: "something else" });
        return LEAD_ECHO;
      },
    });
    await t.driver.start();
    expect(t.violations).toEqual([]);
  });

  it("network access, a looser approval policy or a broader profile refuses start", async () => {
    for (const echo of [
      { ...LEAD_ECHO, sandbox: { type: "readOnly", networkAccess: true } },
      { ...LEAD_ECHO, approvalPolicy: "on-request" },
      { ...LEAD_ECHO, activePermissionProfile: { id: ":danger-no-sandbox" } },
    ]) {
      const t = leadDriver({ "thread/start": () => echo });
      await expect(t.driver.start()).rejects.toThrow();
      expect(t.violations.length).toBe(1);
      expect(t.violations[0]!.startsWith("sandbox not read-only")).toBe(true);
    }
  });

  it("a warning naming a browser or computer-use key refuses start", async () => {
    for (const key of ["browser_use", "in_app_browser", "computer_use"]) {
      const t = leadDriver({
        "thread/start": () => { t.fire("configWarning", { summary: `unrecognized key features.${key}` }); return LEAD_ECHO; },
      });
      await expect(t.driver.start()).rejects.toThrow();
      expect(t.violations[0]).toMatch(new RegExp(`^sandbox not read-only.*${key}`));
    }
  });

  it("a legacy key that enables unified exec refuses start before the thread exists", async () => {
    for (const config of [
      { mcp_servers: { antgrid_lead: {} }, experimental_use_unified_exec_tool: true },
      { mcp_servers: { antgrid_lead: {} }, features: { experimental_use_unified_exec_tool: true } },
    ]) {
      const t = leadDriver({ "config/read": () => ({ config, layers: [LAYERS[0]] }) });
      await expect(t.driver.start()).rejects.toThrow();
      expect(t.violations[0]!.startsWith("sandbox not read-only")).toBe(true);
      expect(t.calls.some((c) => c.method === "thread/start")).toBe(false);
    }
  });

  it("a violation raised before thread/start answers is reported once", async () => {
    const t = leadDriver({
      "thread/start": () => {
        t.fire("mcpServer/startupStatus/updated", { name: "codex_apps", status: "starting" });
        throw new Error("endpoint disposed");
      },
    });
    await expect(t.driver.start()).rejects.toThrow();
    expect(t.violations).toEqual(["tools mismatch: mcp server codex_apps"]);
    expect(t.sent.filter((m) => m.type === "agent:error").length).toBe(1);
  });

  it("an unexpected MCP server startup aborts", async () => {
    const t = leadDriver();
    await t.driver.start();
    t.fire("mcpServer/startupStatus/updated", { name: "antgrid_lead", status: "starting" });
    expect(t.violations).toEqual([]);
    t.fire("mcpServer/startupStatus/updated", { name: "codex_apps", status: "starting" });
    expect(t.violations).toEqual(["tools mismatch: mcp server codex_apps"]);
    expect(t.sent.some((m) => m.type === "agent:error")).toBe(true);
    expect(t.disposed.count).toBe(1);
    t.fire("mcpServer/startupStatus/updated", { name: "cua_repl", status: "starting" });
    expect(t.violations.length).toBe(1);
  });
});

describe("codex worker and ordinary sessions", () => {
  const workerDriver = (over: Record<string, (params: any) => unknown>, mode: "default" | "auto" | "full" = "default") => {
    const fake = fakeEndpoint(over);
    const sent: any[] = [];
    const driver = new CodexDriver({
      sessionId: "s", endpoint: fake.endpoint, sendMessage: (m) => sent.push(m), cwd: "/p",
      worker: { writableRoots: [join(COMMON, "objects")], gitCommonDir: COMMON, mode }, platform: "linux",
    });
    return { driver, sent };
  };

  it("a default-mode worker whose echo is not the confined profile refuses start", async () => {
    const hooks = { ...WORKER_ECHO, sandbox: { ...WORKER_ECHO.sandbox, writableRoots: [join(COMMON, "hooks")] } };
    const common = { ...WORKER_ECHO, sandbox: { ...WORKER_ECHO.sandbox, writableRoots: [COMMON] } };
    const config = { ...WORKER_ECHO, sandbox: { ...WORKER_ECHO.sandbox, writableRoots: [join(COMMON, "config")] } };
    for (const echo of [
      { ...WORKER_ECHO, sandbox: { type: "dangerFullAccess" } },
      { ...WORKER_ECHO, approvalPolicy: "never" },
      { ...WORKER_ECHO, approvalsReviewer: "auto_review" },
      hooks, common, config,
    ]) {
      for (const method of ["thread/start", "thread/resume"] as const) {
        const t = workerDriver({ [method]: () => echo });
        await expect(t.driver.start(method === "thread/resume" ? "th-r" : undefined)).rejects.toThrow("could not start confined");
        expect(t.sent.some((m) => m.type === "agent:error")).toBe(true);
      }
    }
  });

  it("each worker mode accepts only its own echo", async () => {
    const FULL_ECHO = { thread: { id: "th" }, model: "gpt", approvalPolicy: "never", sandbox: { type: "dangerFullAccess" } };
    const cases: Array<{ mode: "default" | "auto" | "full"; echo: any; ok: boolean }> = [
      { mode: "default", echo: WORKER_ECHO, ok: true },
      { mode: "default", echo: { ...WORKER_ECHO, approvalsReviewer: "auto_review" }, ok: false },
      { mode: "default", echo: FULL_ECHO, ok: false },
      { mode: "auto", echo: { ...WORKER_ECHO, approvalsReviewer: "auto_review" }, ok: true },
      { mode: "auto", echo: WORKER_ECHO, ok: true },
      { mode: "auto", echo: { ...WORKER_ECHO, approvalPolicy: "never" }, ok: false },
      { mode: "auto", echo: { ...WORKER_ECHO, approvalsReviewer: "auto_review", sandbox: { type: "dangerFullAccess" } }, ok: false },
      { mode: "full", echo: FULL_ECHO, ok: true },
      { mode: "full", echo: { ...FULL_ECHO, approvalPolicy: "on-request" }, ok: false },
      { mode: "full", echo: WORKER_ECHO, ok: false },
    ];
    for (const c of cases) {
      const t = workerDriver({ "thread/start": () => c.echo }, c.mode);
      const started = t.driver.start();
      if (c.ok) await started; else await expect(started).rejects.toThrow("could not start confined");
    }
  });

  it("ask workers send approvalsReviewer user", async () => {
    const fake = fakeEndpoint({ "thread/start": () => WORKER_ECHO, "thread/resume": () => ({ ...WORKER_ECHO, thread: { id: "th-r", turns: [] } }) });
    const driver = new CodexDriver({
      sessionId: "s", endpoint: fake.endpoint, sendMessage: () => {}, cwd: "/p",
      worker: { writableRoots: ["/c/objects"], gitCommonDir: COMMON, mode: "default" }, platform: "win32",
    });
    const expected = {
      sandbox: "workspace-write", approvalPolicy: "on-request", approvalsReviewer: "user",
      config: { "windows.sandbox": "unelevated", "sandbox_workspace_write.writable_roots": ["/c/objects"] },
    };
    await driver.start();
    expect(fake.calls.find((c) => c.method === "thread/start")!.params).toMatchObject(expected);

    const fake2 = fakeEndpoint({ "thread/resume": () => ({ ...WORKER_ECHO, thread: { id: "th-r", turns: [] } }) });
    const resumed = new CodexDriver({
      sessionId: "s", endpoint: fake2.endpoint, sendMessage: () => {}, cwd: "/p",
      worker: { writableRoots: ["/c/objects"], gitCommonDir: COMMON, mode: "default" }, platform: "win32",
    });
    await resumed.start("th-r");
    expect(fake2.calls.find((c) => c.method === "thread/resume")!.params).toMatchObject(expected);

    await driver.prompt("hi");
    const turn = fake.calls.find((c) => c.method === "turn/start")!.params;
    expect(turn.approvalsReviewer).toBe("user");
    expect("permissions" in turn).toBe(false);
  });

  it("a full worker carries the thread config so a later switch to ask inherits it", async () => {
    const FULL_ECHO = { thread: { id: "th" }, model: "gpt", approvalPolicy: "never", sandbox: { type: "dangerFullAccess" } };
    const fake = fakeEndpoint({ "thread/start": () => FULL_ECHO });
    const driver = new CodexDriver({
      sessionId: "s", endpoint: fake.endpoint, sendMessage: () => {}, cwd: "/p",
      worker: { writableRoots: ["/c/objects"], gitCommonDir: COMMON, mode: "full" }, platform: "win32",
    });
    await driver.start();
    driver.setWorkerMode("default");
    const params = fake.calls.find((c) => c.method === "thread/start")!.params;
    expect(params.sandbox).toBe("danger-full-access");
    expect(params.config).toEqual({ "windows.sandbox": "unelevated", "sandbox_workspace_write.writable_roots": ["/c/objects"] });
  });

  it("worker thread and turn params follow the mode, and a mode change applies from the next turn", async () => {
    const ROOT = "/c/objects";
    const confined = { type: "workspaceWrite", writableRoots: [ROOT], networkAccess: false, excludeTmpdirEnvVar: false, excludeSlashTmp: false };
    const expected = {
      default: { thread: { sandbox: "workspace-write", approvalPolicy: "on-request", approvalsReviewer: "user" },
        turn: { approvalPolicy: "on-request", approvalsReviewer: "user", sandboxPolicy: confined } },
      auto: { thread: { sandbox: "workspace-write", approvalPolicy: "on-request", approvalsReviewer: "auto_review" },
        turn: { approvalPolicy: "on-request", approvalsReviewer: "auto_review", sandboxPolicy: confined } },
      full: { thread: { sandbox: "danger-full-access", approvalPolicy: "never", approvalsReviewer: "user" },
        turn: { approvalPolicy: "never", approvalsReviewer: "user", sandboxPolicy: { type: "dangerFullAccess" } } },
    } as const;
    const echoes = {
      default: WORKER_ECHO,
      auto: { ...WORKER_ECHO, approvalsReviewer: "auto_review" },
      full: { thread: { id: "th" }, model: "gpt", approvalPolicy: "never", sandbox: { type: "dangerFullAccess" } },
    } as const;
    for (const mode of ["default", "auto", "full"] as const) {
      for (const method of ["thread/start", "thread/resume"] as const) {
        const fake = fakeEndpoint({ [method]: () => ({ ...echoes[mode], thread: { id: "th-r", turns: [] } }) });
        const driver = new CodexDriver({
          sessionId: "s", endpoint: fake.endpoint, sendMessage: () => {}, cwd: "/p",
          worker: { writableRoots: [ROOT], gitCommonDir: COMMON, mode }, platform: "linux",
        });
        await driver.start(method === "thread/resume" ? "th-r" : undefined);
        const params = fake.calls.find((c) => c.method === method)!.params;
        expect(params).toMatchObject(expected[mode].thread);
        expect("permissions" in params).toBe(false);
        await driver.prompt("hi");
        const turn = fake.calls.find((c) => c.method === "turn/start")!.params;
        expect(turn).toMatchObject(expected[mode].turn);
        expect("permissions" in turn).toBe(false);
      }
    }
    const fake = fakeEndpoint({ "thread/start": () => WORKER_ECHO });
    const driver = new CodexDriver({
      sessionId: "s", endpoint: fake.endpoint, sendMessage: () => {}, cwd: "/p",
      worker: { writableRoots: [ROOT], gitCommonDir: COMMON, mode: "default" }, platform: "linux",
    });
    await driver.start();
    driver.setWorkerMode("full");
    await driver.prompt("again");
    expect(fake.calls.find((c) => c.method === "turn/start")!.params).toMatchObject(expected.full.turn);
  });

  it("a worker's mode never comes from the bypass argv", async () => {
    let args: string[] = [];
    const fake = fakeEndpoint({ "thread/start": () => WORKER_ECHO });
    const ctx: DriverCtx = {
      scope: createAgentRunScope({ runId: "test", isCurrent: () => true, emit: () => {} }),
      sessionId: "s", projectId: "p", projectPath: "/checkout", approvalPolicy: "bypass",
      chatAugment: () => ({ args: [], env: {} }), send: () => {},
      onAgentSession: () => {}, emitUpdateCheck: () => {},
      worker: {
        allowedCommands: [], routineGitBase: "main", checkoutPath: "/checkout",
        gitRoots: { common: join("/", "r", ".git"), worktreeId: "w1", branchFamily: "lead/probe-task" },
      },
    };
    const driver = createDriver(ctx, (opts) => {
      args = opts.args ?? [];
      return { endpoint: fake.endpoint, failureDiagnosis: Promise.resolve(null), kill: async () => {} };
    });
    await driver.start();
    const joined = args.join(" ");
    expect(joined).not.toContain("approval_policy=");
    expect(joined).not.toContain("sandbox_mode=");
  });

  it("worker writable roots are derived from gitRoots", () => {
    const common = join("/", "r", ".git");
    const roots = codexWorkerWritableRoots({ common, worktreeId: "w1", branchFamily: "lead/probe-task" });
    expect(roots).toEqual([
      join(common, "objects"),
      join(common, "worktrees", "w1"),
      join(common, "refs", "heads", "lead", "probe-task"),
      join(common, "logs", "refs", "heads", "lead", "probe-task"),
    ]);
    expect(roots).not.toContain(common);
  });

  it("unsafe git roots throw", () => {
    const common = join("/", "r", ".git");
    expect(() => codexWorkerWritableRoots({ common: "r/.git", worktreeId: "w", branchFamily: "a" })).toThrow("worker git roots must be absolute");
    expect(() => codexWorkerWritableRoots({ common, worktreeId: "../x", branchFamily: "a" })).toThrow("unsafe worker git roots");
    expect(() => codexWorkerWritableRoots({ common, worktreeId: "", branchFamily: "a" })).toThrow("unsafe worker git roots");
    expect(() => codexWorkerWritableRoots({ common, worktreeId: "w", branchFamily: "lead/../x" })).toThrow("unsafe worker git roots");
  });

  it("ordinary sessions send no approvalsReviewer and keep their mode", async () => {
    const ordinary = { ...LEAD_ECHO, activePermissionProfile: { id: ":workspace" } };
    const over = { "thread/start": () => ordinary, "thread/resume": () => ({ ...ordinary, thread: { id: "th-r", turns: [] } }) };
    const fake = fakeEndpoint(over);
    const driver = new CodexDriver({
      sessionId: "s", endpoint: fake.endpoint, sendMessage: () => {}, cwd: "/p", platform: "win32",
    });
    await driver.start();
    await driver.prompt("hi");
    const fake2 = fakeEndpoint(over);
    const resumed = new CodexDriver({
      sessionId: "s", endpoint: fake2.endpoint, sendMessage: () => {}, cwd: "/p", platform: "win32",
    });
    await resumed.start("th-r");
    for (const c of [...fake.calls, ...fake2.calls]) {
      expect(JSON.stringify(c.params ?? null)).not.toContain("approvalsReviewer");
      expect(JSON.stringify(c.params ?? null)).not.toContain("windows.sandbox");
    }
    const turn = fake.calls.find((c) => c.method === "turn/start")!.params;
    expect(turn.permissions).toBe(":workspace");
  });
});
