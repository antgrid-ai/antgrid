import { afterEach, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { stripParentClaudeSession } from "antgrid-agents/terminal-platform";
import { loadBunPty, resolveConptyDir, spawnPty, type ConptyDirInputs } from "../src/pty-native-lib";

// What a bridge started from inside a Claude Code session inherits.
const PARENT = { CLAUDECODE: "1", CLAUDE_CODE_SESSION_ID: "parent-session", CLAUDE_CODE_MESSAGING_TOKEN: "parent-token" };

const saved = Object.fromEntries(Object.keys(PARENT).map((key) => [key, process.env[key]]));
const dirs: string[] = [];
afterEach(() => {
  for (const [key, value] of Object.entries(saved)) {
    if (value === undefined) delete process.env[key];
    else process.env[key] = value;
  }
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

/** Runs a PTY child that writes its own environment to a file, and reads it. */
async function childEnv(env: Record<string, string>): Promise<Record<string, string>> {
  const dir = mkdtempSync(join(tmpdir(), "antgrid-pty-env-"));
  dirs.push(dir);
  const out = join(dir, "env.json");
  const script = `require("fs").writeFileSync(${JSON.stringify(out)}, JSON.stringify(process.env))`;
  const pty = spawnPty(process.execPath, ["-e", script], { name: "xterm-256color", cols: 80, rows: 24, cwd: dir, env });
  await new Promise<void>((resolve) => pty.onExit(() => resolve()));
  const deadline = Date.now() + 5_000;
  while (!existsSync(out) && Date.now() < deadline) await Bun.sleep(25);
  return JSON.parse(readFileSync(out, "utf8"));
}

// bun-pty layers the env it is given over the bridge's own, so a variable the
// caller stripped would still reach the child with the bridge's value.
test("a PTY child sees only the env it was given, not keys stripped from it", async () => {
  Object.assign(process.env, PARENT);
  const env = { ...stripParentClaudeSession(process.env), ANTGRID_PTY_PROBE: "given" } as Record<string, string>;

  const child = await childEnv(env);

  for (const key of Object.keys(PARENT)) expect(child[key]).toBeUndefined();
  expect(child.ANTGRID_PTY_PROBE).toBe("given");
  expect(child.PATH ?? child.Path).toBeDefined();
  // The bridge's own environment is untouched.
  for (const [key, value] of Object.entries(PARENT)) expect(process.env[key]).toBe(value);
});

// The read loop drains whatever is ready the moment it starts and nothing
// replays it, so it has to start after `spawnPty` returns. The pause stands in
// for a loaded machine: the child has printed and exited before the first read.
test("a PTY child that finishes before the first read still reports its output and exit", async () => {
  const proto = loadBunPty().Terminal.prototype as unknown as { _startReadLoop: () => Promise<void> };
  const startReadLoop = proto._startReadLoop;
  let paused = 0;
  proto._startReadLoop = function () {
    paused++;
    Bun.sleepSync(400);
    return startReadLoop.call(this);
  };
  try {
    const [file, args] = process.platform === "win32" ? ["cmd.exe", ["/c", "echo first-output"]] : ["/bin/sh", ["-c", "echo first-output"]];
    const pty = spawnPty(file as string, args as string[], {
      name: "xterm-256color",
      cols: 80,
      rows: 24,
      cwd: tmpdir(),
      env: process.env as Record<string, string>,
    });
    let output = "";
    let exited = false;
    pty.onData((data) => { output += data; });
    pty.onExit(() => { exited = true; });
    const deadline = Date.now() + 3_000;
    while (!exited && Date.now() < deadline) await Bun.sleep(10);

    // Zero means bun-pty renamed the method and this test proves nothing.
    expect(paused).toBe(1);
    expect(output).toContain("first-output");
    expect(exited).toBe(true);
  } finally {
    proto._startReadLoop = startReadLoop;
  }
});

const EXEC_DIR = join("C:", "app");
const DEV_DIR = join("C:", "repo", "bridge", ".native", "conpty", "win32-x64");
const both = (dir: string) => [join(dir, "conpty.dll"), join(dir, "OpenConsole.exe")];

const base = (over: Partial<ConptyDirInputs> & { present?: string[] }): ConptyDirInputs => {
  const present = new Set(over.present ?? []);
  return {
    platform: "win32",
    arch: "x64",
    execDir: EXEC_DIR,
    compiled: false,
    moduleDir: join("C:", "repo", "bridge", "src"),
    exists: (p) => present.has(p),
    env: {},
    ...over,
  };
};

test("conpty dir: beside the executable wins, compiled or not", () => {
  for (const compiled of [true, false]) {
    expect(resolveConptyDir(base({ compiled, present: both(EXEC_DIR) }))).toEqual({ kind: "dir", dir: EXEC_DIR, origin: "beside-executable" });
  }
});

test("conpty dir: a lone dll beside the executable is not enough", () => {
  expect(resolveConptyDir(base({ compiled: true, present: [join(EXEC_DIR, "conpty.dll")] }))).toEqual({ kind: "builtin", reason: "not-found" });
});

test("conpty dir: non-compiled runs fall back to the dev checkout", () => {
  expect(resolveConptyDir(base({ present: both(DEV_DIR) }))).toEqual({ kind: "dir", dir: DEV_DIR, origin: "dev-checkout" });
});

test("conpty dir: a compiled run never looks in the dev checkout", () => {
  expect(resolveConptyDir(base({ compiled: true, present: both(DEV_DIR) }))).toEqual({ kind: "builtin", reason: "not-found" });
});

test("conpty dir: ANTGRID_CONPTY=builtin skips even when the files exist", () => {
  expect(resolveConptyDir(base({ env: { ANTGRID_CONPTY: "builtin" }, present: both(EXEC_DIR) }))).toEqual({ kind: "builtin", reason: "env-override" });
});

test("conpty dir: other platforms and architectures are untouched", () => {
  expect(resolveConptyDir(base({ platform: "linux", present: both(EXEC_DIR) }))).toEqual({ kind: "builtin", reason: "not-windows" });
  expect(resolveConptyDir(base({ arch: "arm64", present: both(EXEC_DIR) }))).toEqual({ kind: "builtin", reason: "unsupported-arch" });
});
