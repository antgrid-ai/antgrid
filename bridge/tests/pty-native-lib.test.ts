import { afterEach, expect, test } from "bun:test";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { stripParentClaudeSession } from "antgrid-agents/terminal-platform";
import { resolveConptyDir, spawnPty, type ConptyDirInputs } from "../src/pty-native-lib";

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

const base = (over: Partial<ConptyDirInputs> & { present?: string[] }): ConptyDirInputs => {
  const present = new Set((over.present ?? []).map((p) => join(p)));
  return {
    platform: "win32",
    arch: "x64",
    execDir: join("C:", "app"),
    compiled: false,
    moduleDir: join("C:", "repo", "bridge", "src"),
    exists: (p) => present.has(join(p)),
    env: {},
    ...over,
  };
};
const both = (dir: string) => [join(dir, "conpty.dll"), join(dir, "OpenConsole.exe")];

test("conpty dir: beside the executable wins, compiled or not", () => {
  const execDir = join("C:", "app");
  for (const compiled of [true, false]) {
    expect(resolveConptyDir(base({ compiled, present: both(execDir) }))).toEqual({ kind: "dir", dir: execDir, origin: "beside-executable" });
  }
});

test("conpty dir: a lone dll beside the executable is not enough", () => {
  const execDir = join("C:", "app");
  expect(resolveConptyDir(base({ compiled: true, present: [join(execDir, "conpty.dll")] }))).toEqual({ kind: "builtin", reason: "not-found" });
});

test("conpty dir: non-compiled runs fall back to the dev checkout", () => {
  const dev = join("C:", "repo", "bridge", "src", "..", ".native", "conpty", "win32-x64");
  expect(resolveConptyDir(base({ present: both(dev) }))).toEqual({ kind: "dir", dir: dev, origin: "dev-checkout" });
});

test("conpty dir: a compiled run never looks in the dev checkout", () => {
  const dev = join("C:", "repo", "bridge", "src", "..", ".native", "conpty", "win32-x64");
  expect(resolveConptyDir(base({ compiled: true, present: both(dev) }))).toEqual({ kind: "builtin", reason: "not-found" });
});

test("conpty dir: ANTGRID_CONPTY=builtin skips even when the files exist", () => {
  const execDir = join("C:", "app");
  expect(resolveConptyDir(base({ env: { ANTGRID_CONPTY: "builtin" }, present: both(execDir) }))).toEqual({ kind: "builtin", reason: "env-override" });
});

test("conpty dir: other platforms and architectures are untouched", () => {
  const execDir = join("C:", "app");
  expect(resolveConptyDir(base({ platform: "linux", present: both(execDir) }))).toEqual({ kind: "builtin", reason: "not-windows" });
  expect(resolveConptyDir(base({ arch: "arm64", present: both(execDir) }))).toEqual({ kind: "builtin", reason: "unsupported-arch" });
});
