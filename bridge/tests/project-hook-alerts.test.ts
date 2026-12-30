// The alert hooks the project installer writes, run the way Claude Code runs
// them: the installed command string, handed to bash.
import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildAgentCore } from "../src/agent-core";
import { alertChannelEnv, HookAlertTwins } from "../src/agents/project-hook-alerts";
import { MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage } from "../src/protocol";

const WINDOWS = process.platform === "win32";
// A bare `bash` on Windows can be the WSL launcher, which cannot run a script
// named by a Windows path. Claude Code uses Git's.
const BASH = WINDOWS
  ? ["C:/Program Files/Git/bin/bash.exe", Bun.which("bash") ?? ""].find((p) => existsSync(p) && !/system32|windowsapps/i.test(p))
  : Bun.which("bash") ?? undefined;

let root: string;
let commands: { stop: string; notification: string };
let server: ReturnType<typeof Bun.serve>;
const received: unknown[] = [];

beforeAll(() => {
  root = mkdtempSync(join(tmpdir(), "antgrid project hooks "));
  const project = join(root, "project");
  mkdirSync(join(root, ".claude"));
  mkdirSync(project);
  const setup = Bun.spawnSync([process.execPath, join(import.meta.dir, "../integrations/setup.ts"), "install", project], {
    env: { ...process.env, HOME: root, USERPROFILE: root, ANTGRID_DIR: join(root, "state") },
  });
  if (setup.exitCode !== 0) throw new Error(setup.stderr.toString());
  const { hooks } = JSON.parse(readFileSync(join(project, ".claude", "settings.json"), "utf8"));
  commands = { stop: hooks.Stop[0].hooks[0].command, notification: hooks.Notification[0].hooks[0].command };
  server = Bun.serve({
    hostname: "127.0.0.1", port: 0,
    async fetch(req) { received.push(await req.json()); return Response.json({ ok: true }); },
  });
});
afterAll(() => {
  server.stop(true);
  rmSync(root, { recursive: true, force: true });
});

async function run(command: string, env: Record<string, string> = {}, stdin = "{}") {
  received.length = 0;
  const child = Bun.spawn([BASH!, "-c", command], {
    env: { PATH: process.env.PATH ?? "", HOME: root, ANTGRID_API_PORT: String(server.port), ...env },
    stdin: new Blob([stdin]), stdout: "ignore", stderr: "pipe",
  });
  const stderr = await new Response(child.stderr).text();
  return { exitCode: await child.exited, stderr, received: [...received] };
}

const reports = (type: string) => ({ exitCode: 0, stderr: "", received: [{ type }] });
const SILENT = { exitCode: 0, stderr: "", received: [] };

describe.skipIf(!BASH)("installed project hooks", () => {
  test("both report with the path the installer wrote", async () => {
    expect(await run(commands.stop)).toEqual(reports("task_complete"));
    expect(await run(commands.notification, {}, '{"notification_type":"permission_prompt"}')).toEqual(reports("permission_request"));
  });

  test.skipIf(!WINDOWS)("both report through the backslash path an older installer wrote", async () => {
    const old = (command: string) => command.replaceAll("/", "\\");
    expect(old(commands.stop)).toContain("\\hooks\\on-stop");
    expect(await run(old(commands.stop))).toEqual(reports("task_complete"));
    expect(await run(old(commands.notification), {}, '{"notification_type":"idle_prompt"}')).toEqual(reports("idle"));
  });

  test("both stay silent in a session that raises its own alerts", async () => {
    const env = { ANTGRID_TERMINAL_ID: "s1", ...alertChannelEnv("s1", { notifications: true }) };
    expect(await run(commands.stop, env)).toEqual(SILENT);
    expect(await run(commands.notification, env, '{"notification_type":"permission_prompt"}')).toEqual(SILENT);
  });

  test("they are the only alert elsewhere, so they report", async () => {
    const noChannel = { ANTGRID_TERMINAL_ID: "s1", ...alertChannelEnv("s1", { notifications: false }) };
    const inherited = { ANTGRID_TERMINAL_ID: "plain", ...alertChannelEnv("s1", { notifications: true }) };
    for (const env of [noChannel, inherited]) expect(await run(commands.stop, env)).toEqual(reports("task_complete"));
  });
});

describe("HookAlertTwins", () => {
  const permission = { title: "Claude Code", body: "Claude needs your permission" };
  const waiting = { title: "Claude Code", body: "Claude is waiting for your input" };

  test("a hook alert absorbs one repeat of itself, shortly after", () => {
    let now = 0;
    const twins = new HookAlertTwins(() => now);
    expect(twins.claim(permission)).toBe(false);
    twins.reported("permission_request");
    now = 1_000;
    expect(twins.claim(waiting)).toBe(false);
    expect(twins.claim({ title: "make", body: permission.body })).toBe(false);
    expect(twins.claim(permission)).toBe(true);
    expect(twins.claim(permission)).toBe(false);
    twins.reported("idle");
    now = 60_000;
    expect(twins.claim(waiting)).toBe(false);
  });
});

async function alertsOf(where: "plain terminal" | "session") {
  const previous = process.env.ANTGRID_DIR;
  process.env.ANTGRID_DIR = join(root, `${where} state`);
  const folder = join(root, `${where} project`);
  mkdirSync(folder);
  writeFileSync(join(folder, "antgrid.yaml"), "name: plain-terminal\n");
  const script = join(root, "claude.js");
  writeFileSync(script, `
    const osc = (body) => process.stdout.write("\\x1b]777;notify;Claude Code;" + body + "\\x07");
    await fetch("http://127.0.0.1:" + process.env.ANTGRID_API_PORT + "/notify", { method: "POST", body: '{"type":"permission_request"}' });
    osc("Claude needs your permission");
    osc("Claude is waiting for your input");
    setTimeout(() => {}, 20_000);
  `);
  const core = await buildAgentCore({
    folder, mode: "local", identity: { deviceId: "agent", deviceName: "agent", createdAt: new Date().toISOString() },
  });
  try {
    const bus = new MessageBus();
    const sent: AbMessage[] = [];
    bus.subscribe({ deliver: (m) => sent.push(m) });
    core.attachTransport(bus);
    core.onHandshakeComplete();
    const alerts = () => sent.flatMap((m) => m.type === "notification:push" ? [m.notificationType]
      : m.type === "terminal:notification" ? [m.body] : []);
    const deadline = Date.now() + 15_000;
    while (!sent.some((m) => m.type === "agent:status") && Date.now() < deadline) await Bun.sleep(15);
    if (where === "plain terminal") {
      bus.dispatchInbound(createMessage("terminal:start", { terminalId: "shell", command: process.execPath, args: [script] }), "control", "loopback");
    } else {
      bus.dispatchInbound(createMessage("session:create", { requestId: "c", name: "s", command: process.execPath, args: `"${script}"` }), "control", "loopback");
      const created = () => sent.flatMap((m) => m.type === "session:result" && m.requestId === "c" ? [m.session] : [])[0];
      while (!created() && Date.now() < deadline) await Bun.sleep(15);
      bus.dispatchInbound(createMessage("session:start", { requestId: "s", sessionId: created()!.id }), "control", "loopback");
    }
    while (!alerts().includes("Claude is waiting for your input") && Date.now() < deadline) await Bun.sleep(15);
    return alerts();
  } finally {
    await core.shutdown();
    if (previous === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = previous;
  }
}

test("a Claude in a plain terminal alerts once per prompt, and still alerts without the hooks", async () => {
  expect(await alertsOf("plain terminal")).toEqual(["permission_request", "Claude is waiting for your input"]);
}, 30_000);

// A custom command gets no alert channel of its own, so the project's hook reports there too.
test("a session keeps the notice that names it when the project's hook reports the same prompt", async () => {
  expect(await alertsOf("session")).toEqual(["permission_request", "Claude needs your permission", "Claude is waiting for your input"]);
}, 30_000);
