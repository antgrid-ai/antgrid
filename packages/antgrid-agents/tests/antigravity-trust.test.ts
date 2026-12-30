import { afterEach, describe, expect, test } from "bun:test";
import { chmodSync, mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, dirname, join, sep } from "node:path";

import { offersSessionSettings, prepareAntigravityTerminal, runHelp } from "../src/agents/antigravity/terminal";
import type { TerminalLaunchRequest } from "../src/agents/terminal-launch";
import { createAgentRunScope } from "../src/run-scope";
import { withAgentHost, type AgentHostServices, type AgentLogger } from "../src/host";

// Rows of the real usage text: 1.6.1 has the option, 1.4.3 does not.
const HELP_WITH = [
  "Usage of agy.exe:",
  "  --server                        Attach to a running shared CLI server (fail if none is running)",
  "  --settings                      Settings for this session only, never saved: a JSON object of settings.json keys, inline or as a file path",
].join("\n");
const HELP_WITHOUT = "Usage of agy.exe:\n  --sandbox                       Run in a sandbox with terminal restrictions enabled";

const log: AgentLogger = { child: () => log, debug() {}, info() {}, warn() {}, error() {} };
const host: AgentHostServices = {
  logger: log, stateDirectory: () => "unused", hookCommand: () => ({ binary: "unused", preargs: [] }),
  stripInheritedCertOverrides: (env) => env, killChildTree: async (child) => { child.kill(); },
};

const realPlatform = Object.getOwnPropertyDescriptor(process, "platform")!;
const realPath = process.env.PATH;
const dirs: string[] = [];
afterEach(() => {
  Object.defineProperty(process, "platform", realPlatform);
  process.env.PATH = realPath;
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

/** Real-path base, so an expected folder list is one entry on every OS. */
function scratch(): string {
  const dir = realpathSync.native(mkdtempSync(join(tmpdir(), "agy-trust-")));
  dirs.push(dir);
  return dir;
}

type Overrides = Partial<Omit<TerminalLaunchRequest, "scope" | "signal">>;

/** agy's own folder, with the workspaces the user trusts in it. */
function cliHome(...trusted: unknown[]): string {
  const dir = scratch();
  writeFileSync(join(dir, "settings.json"), JSON.stringify({ trustedWorkspaces: trusted }));
  return dir;
}

/** A copy of a project the user trusts in agy, unless `home` says otherwise. */
function copyOf(copy: string, project = scratch()) {
  return { managedCopy: { path: copy, projectPath: project }, home: cliHome(project) };
}

function launch(cwd: string, { home, ...overrides }: Overrides & { home?: string }, readHelp?: () => Promise<string>) {
  const scope = createAgentRunScope({ runId: "t", isCurrent: () => true, emit() {} });
  return withAgentHost(host, () => prepareAntigravityTerminal({
    tool: "antigravity", configured: { name: "antigravity", command: "agy" }, cwd, storeDir: cwd,
    approvalPolicy: "default", conversation: { kind: "fresh" }, ...overrides, scope, signal: scope.signal,
  }, readHelp, home ?? cliHome()));
}

/** A wrapper script named agy whose child holds the output pipes open. */
function stalledWrapper(): string {
  const bin = scratch();
  const child = join(bin, "stall.js");
  writeFileSync(child, "setTimeout(() => {}, 20_000);\n");
  const file = join(bin, process.platform === "win32" ? "agy.cmd" : "agy");
  writeFileSync(file, process.platform === "win32"
    ? `@"${process.execPath}" "${child}"\r\n`
    : `#!/bin/sh\n"${process.execPath}" "${child}"\necho done\n`);
  chmodSync(file, 0o755);
  return file;
}

/** Ends the child too, so no stalled process outlives the test. */
const treeHost: AgentHostServices = {
  ...host,
  killChildTree: async (child) => {
    if (process.platform === "win32") Bun.spawnSync(["taskkill", "/T", "/F", "/PID", String(child.pid)], { stdout: "ignore", stderr: "ignore" });
    else try { process.kill(-child.pid!, "SIGKILL"); } catch { /* already gone */ }
  },
};

function probe(timeoutMs?: number) {
  const command = stalledWrapper();
  const scope = createAgentRunScope({ runId: "t", isCurrent: () => true, emit() {} });
  const cwd = scratch();
  const settled = withAgentHost(treeHost, () => runHelp(command, {
    tool: "antigravity", configured: { name: "antigravity", command }, cwd, storeDir: cwd,
    approvalPolicy: "default", conversation: { kind: "fresh" }, scope, signal: scope.signal,
  }, timeoutMs)).then(() => "read", () => "stopped");
  return { scope, settled };
}

const trust = (...folders: string[]) => ["--settings", JSON.stringify({ trustedWorkspaces: folders })];

describe("agy workspace trust", () => {
  test("a managed copy is trusted for the session, ahead of every other argument", async () => {
    const copy = scratch();
    const prepared = await launch(copy, {
      ...copyOf(copy), conversation: { kind: "resume", sessionId: "c1" }, initialPrompt: "fix it",
    }, async () => HELP_WITH);
    expect(prepared.args).toEqual([...trust(copy), "--conversation", "c1", "--prompt-interactive", "fix it"]);
    expect(prepared.promptArgCount).toBe(2);
  });

  test("the user's own folder is left alone and agy is not even probed", () => {
    let probes = 0;
    const prepared = launch(scratch(), {}, async () => { probes++; return HELP_WITH; });
    expect(prepared).not.toBeInstanceOf(Promise);
    expect((prepared as { args: string[] }).args).toEqual([]);
    expect(probes).toBe(0);
  });

  test("a copy of a project the user has not trusted in agy keeps the prompt", async () => {
    const copy = scratch();
    const project = scratch();
    const { managedCopy } = copyOf(copy, project);
    let probes = 0;
    const start = (home: string) => launch(copy, { managedCopy, home }, async () => { probes++; return HELP_WITH; });
    const text = (settings: string) => { const dir = scratch(); writeFileSync(join(dir, "settings.json"), settings); return dir; };
    const untrusted: [string, string][] = [
      ["no settings file", scratch()], ["no entries", cliHome()], ["another folder", cliHome(scratch())],
      ["a parent", cliHome(dirname(project))], ["a longer name", cliHome(`${project}-2`)],
      ["odd entries", cliHome(null, 1, "", ".")], ["another type", text('{"trustedWorkspaces":true}')],
      ["broken", text("{ broken")], ["not an object", text("null")],
      ["text after the settings", text(`${JSON.stringify({ trustedWorkspaces: [project] })} x`)],
    ];
    for (const [what, home] of untrusted) expect([what, (await start(home)).args]).toEqual([what, []]);
    expect(probes).toBe(0);
    expect((await start(cliHome(project))).args).toEqual(trust(copy));
  });

  test("the project is recognised by another spelling of its folder", async () => {
    const copy = scratch();
    const project = scratch();
    const link = join(scratch(), "link");
    symlinkSync(project, link, "junction");
    const args = async (projectPath: string, entry: string) =>
      (await launch(copy, { managedCopy: { path: copy, projectPath }, home: cliHome(entry) }, async () => HELP_WITH)).args;
    expect(await args(link, project)).toEqual(trust(copy));
    expect(await args(project, project + sep)).toEqual(trust(copy));
    const upper = project.toUpperCase();
    expect(await args(project, upper)).toEqual(process.platform === "win32" ? trust(copy) : []);
  });

  test("an agy without the option, or one that cannot be read, launches as before", async () => {
    const copy = scratch();
    expect(offersSessionSettings(HELP_WITHOUT)).toBe(false);
    expect((await launch(copy, copyOf(copy), async () => HELP_WITHOUT)).args).toEqual([]);
    expect((await launch(copy, copyOf(copy), async () => { throw new Error("ENOENT"); })).args).toEqual([]);
  });

  test("trusts the folder agy starts in, not the root above it", async () => {
    const copy = scratch();
    const project = scratch();
    const cwd = join(copy, "app");
    mkdirSync(cwd);
    mkdirSync(join(project, "app"));
    const { managedCopy } = copyOf(copy, project);
    const start = (home: string) => launch(cwd, { managedCopy, home }, async () => HELP_WITH);
    expect((await start(cliHome(join(project, "app")))).args).toEqual(trust(cwd));
    // agy would ask in the project's own `app` folder too.
    expect((await start(cliHome(project))).args).toEqual([]);
  });

  test("a working directory linked out of the copy is not trusted", async () => {
    const copy = scratch();
    const outside = scratch();
    const cwd = join(copy, "app");
    symlinkSync(outside, cwd, "junction");
    expect((await launch(cwd, copyOf(copy), async () => HELP_WITH)).args).toEqual([]);
  });

  test("a copy reached through a link is trusted under both spellings", async () => {
    const real = scratch();
    const link = join(scratch(), "link");
    symlinkSync(real, link, "junction");
    expect((await launch(link, copyOf(link), async () => HELP_WITH)).args).toEqual(trust(link, real));
  });

  test("a user's own --settings comes last, where agy reads it", async () => {
    const copy = scratch();
    const configured = await launch(copy, {
      tool: undefined, ...copyOf(copy), configured: { name: "antigravity", command: "agy", args: ["--settings", "mine.json"] },
    }, async () => HELP_WITH);
    expect(configured.args).toEqual([...trust(copy), "--settings", "mine.json"]);

    Object.defineProperty(process, "platform", { ...realPlatform, value: "win32" });
    const raw = await launch(copy, { ...copyOf(copy), rawArgs: "--settings mine.json" }, async () => HELP_WITH);
    expect(raw.args).toEqual([...trust(copy), "--settings", "mine.json"]);
  });

  test("the POSIX shell line carries the JSON as one quoted word", async () => {
    const copy = scratch();
    Object.defineProperty(process, "platform", { ...realPlatform, value: "linux" });
    const prepared = await launch(copy, { ...copyOf(copy), rawArgs: "--model x" }, async () => HELP_WITH);
    expect(prepared.command).toBe(`agy --settings '${trust(copy)[1]}' --model x`);
  });

  test("stopping the session ends the probe while a wrapper script's child still runs", async () => {
    const { scope, settled } = probe();
    await Bun.sleep(500);
    const at = Date.now();
    scope.cancel();
    expect(await settled).toBe("stopped");
    expect(Date.now() - at).toBeLessThan(2_000);
    await scope.dispose();
  });

  test("a wrapper script that never answers is given up on after the time limit", async () => {
    const at = Date.now();
    const { scope, settled } = probe(500);
    expect(await settled).toBe("stopped");
    expect(Date.now() - at).toBeLessThan(5_000);
    await scope.dispose();
  });

  test("a stop during the probe cancels the launch instead of starting without trust", async () => {
    const copy = scratch();
    const scope = createAgentRunScope({ runId: "t", isCurrent: () => true, emit() {} });
    const trusted = copyOf(copy);
    const pending = withAgentHost(host, () => prepareAntigravityTerminal({
      tool: "antigravity", configured: { name: "antigravity", command: "agy" }, cwd: copy, storeDir: copy, managedCopy: trusted.managedCopy,
      approvalPolicy: "default", conversation: { kind: "fresh" }, scope, signal: scope.signal,
    }, async () => { scope.cancel(); throw new Error("stopped"); }, trusted.home));
    expect(await Promise.resolve(pending).then(() => "launched", () => "cancelled")).toBe("cancelled");
  });

  test.skipIf(process.platform === "win32")("asks a version manager's link by the name agy", async () => {
    const copy = scratch();
    const bin = scratch();
    const manager = join(bin, "manager");
    writeFileSync(manager, "#!/bin/sh\n[ \"$(basename \"$0\")\" = agy ] && echo '  --settings   Settings for this session only' >&2\n");
    chmodSync(manager, 0o755);
    symlinkSync(manager, join(bin, "agy"));
    process.env.PATH = `${bin}${delimiter}${realPath}`;
    expect((await launch(copy, copyOf(copy))).args).toEqual(trust(copy));
  });

  test("reads the option from the usage text the installed agy prints on stderr", async () => {
    const copy = scratch();
    const bin = scratch();
    const windows = process.platform === "win32";
    const file = join(bin, windows ? "agy.cmd" : "agy");
    writeFileSync(file, windows
      ? "@echo   --settings   Settings for this session only 1>&2\r\n"
      : "#!/bin/sh\necho '  --settings   Settings for this session only' >&2\n");
    chmodSync(file, 0o755);
    process.env.PATH = `${bin}${delimiter}${realPath}`;
    expect((await launch(copy, copyOf(copy))).args).toEqual(trust(copy));
  });
});
