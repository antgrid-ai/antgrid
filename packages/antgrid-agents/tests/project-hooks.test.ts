import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { bundledPluginPath } from "../src/plugin-root";

// A bare `bash` on Windows can be the WSL launcher, which cannot run a script
// named by a Windows path.
const BASH = process.platform === "win32"
  ? ["C:/Program Files/Git/bin/bash.exe", Bun.which("bash") ?? ""].find((p) => existsSync(p) && !/system32|windowsapps/i.test(p))
  : Bun.which("bash") ?? undefined;

const received: unknown[] = [];
let server: ReturnType<typeof Bun.serve>;
let dir: string;
beforeAll(() => {
  dir = mkdtempSync(join(tmpdir(), "antgrid-project-hooks-"));
  server = Bun.serve({
    hostname: "127.0.0.1",
    port: 0,
    async fetch(req) {
      received.push({ path: new URL(req.url).pathname, body: await req.json() });
      return Response.json({ ok: true });
    },
  });
});
afterAll(() => {
  server.stop(true);
  rmSync(dir, { recursive: true, force: true });
});

async function runHook(script: string, env: Record<string, string>, stdin: string) {
  received.length = 0;
  const child = Bun.spawn([BASH!, bundledPluginPath(dir, "hooks", script).replaceAll("\\", "/")], {
    env: { PATH: process.env.PATH ?? "", ANTGRID_DIR: dir, ANTGRID_API_PORT: String(server.port), ...env },
    stdin: new Blob([stdin]),
    stdout: "pipe",
    stderr: "pipe",
  });
  const stderr = await new Response(child.stderr).text();
  return { exitCode: await child.exited, stderr, received: [...received] };
}

// Which variables each host sets was read from real hook runs: Copilot CLI
// 1.0.101, 1.0.121 and 1.0.129, and Claude Code 2.1.358.
const CLAUDE = { CLAUDECODE: "1", CLAUDE_CODE_ENTRYPOINT: "cli", CLAUDE_PROJECT_DIR: "/work/app" };
const COPILOT = { COPILOT_CLI: "1", COPILOT_PROJECT_DIR: "/work/app", CLAUDE_PROJECT_DIR: "/work/app" };

const CASES = [
  { script: "on-stop", stdin: '{"hook_event_name":"Stop"}', body: { type: "task_complete" } },
  { script: "on-notification", stdin: '{"hook_event_name":"Notification","notification_type":"permission_prompt"}', body: { type: "permission_request" } },
  { script: "on-notification", stdin: '{"hook_event_name":"Notification","notification_type":"idle_prompt"}', body: { type: "idle" } },
];

describe.skipIf(!BASH)("project-tier hook scripts", () => {
  test.each(CASES)("$script reports $body.type under Claude Code", async ({ script, stdin, body }) => {
    expect(await runHook(script, CLAUDE, stdin)).toEqual({ exitCode: 0, stderr: "", received: [{ path: "/notify", body }] });
  });

  test.each(CASES)("$script stays silent for $body.type when Copilot runs it", async ({ script, stdin }) => {
    expect(await runHook(script, COPILOT, stdin)).toEqual({ exitCode: 0, stderr: "", received: [] });
  });

  test.each(CASES)("$script reports $body.type for a Claude Code started inside a Copilot session", async ({ script, stdin, body }) => {
    expect(await runHook(script, { ...CLAUDE, COPILOT_CLI: "1" }, stdin)).toEqual({ exitCode: 0, stderr: "", received: [{ path: "/notify", body }] });
  });
});
