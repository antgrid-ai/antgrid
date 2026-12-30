import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { agentSpec } from "../src/agents/registry";
import { resolveKiloDbPath } from "../src/agents/kilo/db-path";
import { resolveKiloNamingModel } from "../src/agents/kilo/naming-model";
import { prepareKiloTerminal } from "../src/agents/kilo/terminal";
import {
  installedKiloLine, kiloLineOf, parseKiloVersion, requireKiloV2, setKiloVersionProbe,
} from "../src/agents/kilo/version";
import type { HeadlessCommand, NamingModelProbe } from "../src/agents/types";
import type { TerminalLaunchRequest } from "../src/agents/terminal-launch";
import { createAgentRunScope } from "../src/run-scope";
import { withAgentHost, type AgentHostServices, type AgentLogger } from "../src/host";
import { BUILTIN_PLUGIN, commandLine, fakeServeProcess, locatedIn } from "./fixtures/opencode-serve";

afterEach(() => setKiloVersionProbe());

const V2_OUTPUT = "kilo2 v0.0.0-v2-393\n";

describe("Kilo line gate", () => {
  test("reads the version out of every spelling the binary prints", () => {
    expect(parseKiloVersion(V2_OUTPUT)).toBe("0.0.0-v2-393");
    expect(parseKiloVersion("7.8.27\r\n")).toBe("7.8.27");
    expect(parseKiloVersion("banner\nkilo 7.8.27")).toBe("7.8.27");
    expect(parseKiloVersion("not a version")).toBeUndefined();
  });

  test("the v2 prerelease tag and a stable 2.x are v2; Kilo 7.x and unreadable installs are v1", () => {
    expect(kiloLineOf("0.0.0-v2-393")).toBe("v2");
    expect(kiloLineOf("2.1.0")).toBe("v2");
    expect(kiloLineOf("7.8.27")).toBe("v1");
    expect(kiloLineOf("7.8.44-rc.1")).toBe("v1");
    expect(kiloLineOf(undefined)).toBe("v1");
    expect(() => requireKiloV2("7.8.27")).toThrow("found 7.8.27");
    expect(() => requireKiloV2("0.0.0-v2-393")).not.toThrow();
  });

  test("the installed line is probed once per command until the cache is reset", () => {
    let probes = 0;
    setKiloVersionProbe(() => { probes++; return V2_OUTPUT; });
    expect(installedKiloLine()).toBe("v2");
    expect(installedKiloLine()).toBe("v2");
    expect(probes).toBe(1);
  });
});

test("Kilo 2 resolves its store through KILO2_DB, then OPENCODE_DB, under kilo2/", () => {
  const data = join("scratch", "xdg");
  expect(resolveKiloDbPath({ XDG_DATA_HOME: data }, "v2")).toBe(join(data, "kilo2", "kilo2-v2.db"));
  expect(resolveKiloDbPath({ XDG_DATA_HOME: data, OPENCODE_DB: "other.db", KILO_DB: "ignored.db" }, "v2"))
    .toBe(join(data, "kilo2", "other.db"));
  expect(resolveKiloDbPath({ XDG_DATA_HOME: data, OPENCODE_DB: ":memory:" }, "v2")).toBeUndefined();
  expect(resolveKiloDbPath({ XDG_DATA_HOME: data, KILO2_DB: "own.db", OPENCODE_DB: "other.db" }, "v2"))
    .toBe(join(data, "kilo2", "own.db"));
  expect(resolveKiloDbPath({ XDG_DATA_HOME: data, KILO2_DB: ":memory:", OPENCODE_DB: "other.db" }, "v2")).toBeUndefined();
  expect(resolveKiloDbPath({ XDG_DATA_HOME: data, KILO_DB: "x.db", OPENCODE_DB: "ignored.db" })).toBe(join(data, "kilo", "x.db"));
  expect(resolveKiloDbPath({ XDG_DATA_HOME: data })).toBe(join(data, "kilo", "kilo.db"));
});

describe("headless naming spawn", () => {
  const transcript = () => agentSpec("kilo")!.headless!.transcript! as HeadlessCommand;

  test("Kilo 2 runs --standalone and keeps every store variable in memory", () => {
    setKiloVersionProbe(() => V2_OUTPUT);
    expect(transcript().cmd("p", "m/x")).toEqual(["kilo", "run", "--standalone", "--agent", "plan", "--model", "m/x", "p"]);
    expect(transcript().env).toMatchObject({ KILO_DB: ":memory:", KILO2_DB: ":memory:", OPENCODE_DB: ":memory:" });
  });

  test("Kilo 7.x never receives the flag it rejects, and skips a running daemon through the environment", () => {
    setKiloVersionProbe(() => "7.8.27\n");
    expect(transcript().cmd("p")).toEqual(["kilo", "run", "--agent", "plan", "p"]);
    expect(transcript().env).toMatchObject({ KILO_NO_DAEMON: "1", KILO_DB: ":memory:" });
  });
});

describe("terminal launch", () => {
  const log: AgentLogger = { child: () => log, debug() {}, info() {}, warn() {}, error() {} };
  const host: AgentHostServices = {
    logger: log, stateDirectory: () => "unused", hookCommand: () => ({ binary: "unused", preargs: [] }),
    stripInheritedCertOverrides: (env) => env, killChildTree: async (child) => { child.kill(); },
  };
  async function launch(version: string, request: Partial<TerminalLaunchRequest> = {}) {
    setKiloVersionProbe(() => version);
    const directory = mkdtempSync(join(tmpdir(), "kilo-v2-terminal-"));
    const scope = createAgentRunScope({ runId: "t", isCurrent: () => true, emit() {} });
    try {
      return withAgentHost(host, () => prepareKiloTerminal({
        tool: "kilo", configured: { name: "kilo", command: "kilo" }, cwd: directory, storeDir: directory,
        approvalPolicy: "default", conversation: { kind: "fresh" }, scope, signal: scope.signal, ...request,
      }));
    } finally { await scope.dispose(); rmSync(directory, { recursive: true, force: true }); }
  }

  test("Kilo 2 starts standalone, ahead of every other argument", async () => {
    const prepared = await launch(V2_OUTPUT);
    expect(prepared.command).toBe("kilo");
    expect(prepared.args[0]).toBe("--standalone");
  });

  test("Kilo 7.x starts exactly as before", async () => {
    expect((await launch("7.8.27")).args).not.toContain("--standalone");
  });

  // Kilo 7.x would otherwise attach to the user's daemon, which has neither the
  // identity plugin nor the MCP servers.
  test("every Kilo launch skips a running daemon and keeps its injected config", async () => {
    const launches: Array<Partial<TerminalLaunchRequest>> = [
      {},
      { tool: undefined },
      { conversation: { kind: "resume", sessionId: "ses_a" } },
      { conversation: { kind: "fork", sourceSessionId: "ses_a" } },
      { rawArgs: "--auto" },
    ];
    for (const request of launches) {
      const { env } = await launch("7.8.27", request);
      expect(env.KILO_NO_DAEMON).toBe("1");
      expect(env.KILO_CONFIG).toBeDefined();
    }
  });
});

describe("naming probe", () => {
  const LOCATION = join("scratch", "naming");
  const model = (id: string, family?: string) => ({
    id, modelID: id, providerID: "smoke", type: "chat", name: id, ...(family ? { family } : {}),
    package: "p", settings: {}, capabilities: { tools: true, input: ["text"], output: ["text"] },
    variants: [], time: { released: 0 }, cost: [], status: "active", enabled: true, limit: { context: 1, output: 1 },
  });
  const models = [model("big"), model("flash", "gemini-flash")];

  function kilo2Probe(version: string) {
    const located = locatedIn(LOCATION);
    let polls = 0;
    const fetch = (request: Request) => {
      const path = new URL(request.url).pathname;
      if (path === "/api/info") return Response.json({ version });
      if (path === "/api/plugin") return located(++polls > 1 ? [BUILTIN_PLUGIN] : []);
      if (path === "/api/agent") return located([{ id: "title", name: "title", mode: "primary", hidden: true, permissions: [], request: {} }]);
      if (path === "/api/model/default") return located(models[0]);
      if (path === "/api/model") return located(models);
      return new Response(null, { status: 404 });
    };
    const spawned: Array<{ cmd: string[]; env: Record<string, string> }> = [];
    const runs: string[][] = [];
    const spawn = ((cmd: string[], options: { env: Record<string, string> }) => {
      spawned.push({ cmd, env: options.env });
      return fakeServeProcess(fetch);
    }) as unknown as typeof Bun.spawn;
    const probe: NamingModelProbe = {
      async run(args) { runs.push(args); return args[0] === "--version" ? V2_OUTPUT.replace("0.0.0-v2-393", version) : undefined; },
      async readText() { return undefined; },
      launch: { command: "kilo", cwd: LOCATION, env: { OPENCODE_DB: ":memory:" }, spawn },
    };
    return { probe, spawned, runs };
  }

  test("Kilo 2 names through a private serve, never a one-shot or the shared service", async () => {
    const fake = kilo2Probe("0.0.0-v2-393");
    expect(await withAgentHost(host2, () => resolveKiloNamingModel(fake.probe))).toBe("smoke/flash");
    expect(fake.runs).toEqual([["--version"]]);
    expect(fake.spawned).toHaveLength(1);
    expect(commandLine(fake.spawned[0]!.cmd, fake.spawned[0]!.env)).toMatch(/\bserve\W+--hostname\W+127\.0\.0\.1\b/);
    expect(fake.spawned[0]!.env.OPENCODE_DB).toBe(":memory:");
  });

  test("Kilo 7.x keeps the one-shot probe commands", async () => {
    const runs: string[][] = [];
    const probe: NamingModelProbe = {
      async run(args) { runs.push(args); return args[0] === "--version" ? "7.8.27\n" : undefined; },
      async readText() { return undefined; },
      launch: { command: "kilo", cwd: LOCATION },
    };
    expect(await resolveKiloNamingModel(probe)).toBeUndefined();
    expect(runs.map((args) => args.join(" "))).toEqual(["--version", "debug config", "debug paths", "models --verbose"]);
  });
});

const log2: AgentLogger = { child: () => log2, debug() {}, info() {}, warn() {}, error() {} };
const host2: AgentHostServices = {
  logger: log2, stateDirectory: () => "unused", hookCommand: () => ({ binary: "unused", preargs: [] }),
  stripInheritedCertOverrides: (env) => env, killChildTree: async (child) => { child.kill(); },
};
