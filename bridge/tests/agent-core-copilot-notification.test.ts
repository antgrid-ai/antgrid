// Copilot reports a prompt twice when its own terminal notifications are on:
// through our plugin's hook and as an escape sequence. Only a real core shows
// which of the two reaches the app.
import { test, expect, beforeEach, afterEach, spyOn, mock } from "bun:test";
import { chmodSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { delimiter, join } from "node:path";
import { buildAgentCore, type AgentCore } from "../src/agent-core";
import { MessageBus } from "../src/message-bus";
import { createMessage, type AbMessage } from "../src/protocol";
import { SessionManager } from "../src/session-manager";

const realAbDir = process.env.ANTGRID_DIR;
const realPath = process.env.PATH;
const dirs: string[] = [];
let core: AgentCore | null = null;

function scratch(): string {
  const dir = mkdtempSync(join(tmpdir(), "antgrid-copilot-notify-"));
  dirs.push(dir);
  return dir;
}

beforeEach(() => {
  process.env.ANTGRID_DIR = scratch();
  const bin = scratch();
  const script = join(bin, "alerts.js");
  const alert = (body: string) => `\\x1b]777;notify;GitHub Copilot;${body}\\x07`;
  writeFileSync(script, `process.stdout.write("${alert("Needs permission: Run a shell command")}${alert("Needs information: Red or blue?")}${alert("Agent finished: done")}");\nsetTimeout(() => {}, 20_000);\n`);
  const windows = process.platform === "win32";
  const file = join(bin, windows ? "copilot.cmd" : "copilot");
  writeFileSync(file, windows ? `@"${process.execPath}" "${script}"\r\n` : `#!/bin/sh\nexec "${process.execPath}" "${script}"\n`);
  chmodSync(file, 0o755);
  process.env.PATH = `${bin}${delimiter}${realPath}`;
});

afterEach(async () => {
  mock.restore();
  try { await core?.shutdown(); } catch { /* teardown only */ }
  core = null;
  process.env.PATH = realPath;
  if (realAbDir === undefined) delete process.env.ANTGRID_DIR; else process.env.ANTGRID_DIR = realAbDir;
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true, maxRetries: 20, retryDelay: 25 });
});

async function terminalAlerts(): Promise<(string | undefined)[]> {
  const folder = scratch();
  writeFileSync(join(folder, "antgrid.yaml"), "name: copilot-notify\nagent:\n  tool: github-copilot\n");
  core = await buildAgentCore({
    folder, mode: "local",
    identity: { deviceId: "agent-dev", deviceName: "agent-dev", createdAt: new Date().toISOString() },
  });
  const bus = new MessageBus();
  const sent: AbMessage[] = [];
  bus.subscribe({ deliver: (m) => sent.push(m) });
  core.attachTransport(bus);
  core.onHandshakeComplete();
  const waitFor = async (what: string, pred: () => boolean) => {
    const deadline = Date.now() + 15_000;
    while (!pred()) {
      if (Date.now() > deadline) throw new Error(`timed out waiting for ${what}`);
      await Bun.sleep(15);
    }
  };
  const bodies = () => sent.flatMap((m) => m.type === "terminal:notification" ? [m.body] : []);
  const result = (requestId: string) => sent.find((m) => m.type === "session:result" && m.requestId === requestId);
  await waitFor("the core", () => sent.some((m) => m.type === "agent:status"));
  bus.dispatchInbound(createMessage("session:create", { requestId: "c", name: "s", tool: "github-copilot" }), "control", "loopback");
  await waitFor("the session", () => result("c") !== undefined);
  const created = result("c");
  if (created?.type !== "session:result" || !created.session) throw new Error("session not created");
  bus.dispatchInbound(createMessage("session:start", { requestId: "s", sessionId: created.session.id }), "control", "loopback");
  // Written last, so everything before it has been handled.
  await waitFor("the last alert", () => bodies().some((body) => body?.startsWith("Agent finished")));
  return bodies();
}

test("Copilot's own prompt alerts are dropped while our plugin reports prompts", async () => {
  expect(await terminalAlerts()).toEqual(["Agent finished: done"]);
}, 30_000);

test("Copilot's own prompt alerts pass when our plugin could not be loaded", async () => {
  spyOn(SessionManager.prototype, "terminalObservation").mockReturnValue(undefined);
  expect(await terminalAlerts()).toEqual([
    "Needs permission: Run a shell command", "Needs information: Red or blue?", "Agent finished: done",
  ]);
}, 30_000);
